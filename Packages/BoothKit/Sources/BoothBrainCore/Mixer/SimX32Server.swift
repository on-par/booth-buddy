// LANE B. X32 simulator on 127.0.0.1 UDP. Behaves like a console: answers queries, applies sets, echoes to OTHER
// /xremote subscribers, streams /meters/1 blobs, answers /info. The talkback strip is seeded DELIBERATELY
// UNMUTED and routed to LR so Brain boot must fix it.
import Foundation

public final class SimX32Server: SimConsoleDebug, @unchecked Sendable {
    private struct Sub { let peer: UDPServer.Peer; var lastMono: Int64 }

    private let port: UInt16
    private let strip: String
    private let queue = DispatchQueue(label: "booth.x32.sim")
    private let server: UDPServer
    private let log = Log("SimX32")

    // queue-confined
    private var params: [String: OSCArgument] = [:]
    private var xremote: [String: Sub] = [:]
    private var meterSubs: [String: Sub] = [:]
    private var meterTimer: DispatchSourceTimer?
    private let startMono = MonotonicClock.nowMs()

    private let flagLock = NSLock()
    private var _offline = false
    private var _stuck = false

    public var debugOffline: Bool {
        get { flagLock.lock(); defer { flagLock.unlock() }; return _offline }
        set { flagLock.lock(); _offline = newValue; flagLock.unlock(); log.info("debug offline=\(newValue)") }
    }
    public var debugStuck: Bool {
        get { flagLock.lock(); defer { flagLock.unlock() }; return _stuck }
        set { flagLock.lock(); _stuck = newValue; flagLock.unlock(); log.info("debug stuck=\(newValue)") }
    }

    public init(port: UInt16, talkbackStrip: String) {
        self.port = port
        self.strip = talkbackStrip.hasPrefix("/") ? talkbackStrip : "/" + talkbackStrip
        server = UDPServer(port: port, loopbackOnly: true, queue: queue)
        seed()
    }

    public func start() throws {
        server.onReceive = { [weak self] data, peer in self?.handle(data, peer) }
        try server.start()
        queue.async { [self] in
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .milliseconds(5))
            t.setEventHandler { [weak self] in self?.sendMeters() }
            meterTimer = t
            t.resume()
        }
        log.info("X32 simulator listening port=\(port)")
    }

    public func stop() {
        queue.async { [self] in
            meterTimer?.cancel(); meterTimer = nil
        }
        server.stop()
    }

    // MARK: Debug hooks (thread-safe)

    public func debugGet(_ address: String) -> Double? {
        queue.sync { params[address]?.doubleValue }
    }

    public func debugSet(_ address: String, value: Double) {
        queue.sync {
            let isInt: Bool
            if case .int? = params[address] { isInt = true }
            else { isInt = address.hasSuffix("/on") || address.hasSuffix("/st") || address.hasSuffix("/mono") }
            let arg: OSCArgument = isInt ? .int(Int32(value.rounded())) : .float(Float(value))
            params[address] = arg
            log.info("debug set address=\(address) value=\(value)")
            if !debugOffline { echo(address, arg, except: nil) } // front-panel change: every subscriber hears it
        }
    }

    // MARK: Seed

    private func seed() {
        let names = [1: "Pastor Dan", 3: "Sarah", 5: "Marcus", 7: "Handheld", 9: "Acoustic", 11: "Bass", 13: "Kick", 15: "Playback"]
        let open: Set<Int> = [1, 3, 9, 11, 13]
        for ch in 1...32 {
            let base = String(format: "/ch/%02d", ch)
            params[base + "/config/name"] = .string(names[ch] ?? String(format: "Ch %02d", ch))
            params[base + "/mix/on"] = .int(open.contains(ch) ? 1 : 0)
            params[base + "/mix/fader"] = .float(0.7)
        }
        for b in 1...16 {
            let base = String(format: "/bus/%02d/mix", b)
            params[base + "/st"] = .int(0)
            params[base + "/mono"] = .int(0)
            params[base + "/on"] = .int(1)
        }
        // Talkback strip: deliberately unmuted and on LR. Brain boot must fix this.
        params[strip + "/config/name"] = .string("Talkback")
        params[strip + "/mix/on"] = .int(1)
        params[strip + "/mix/st"] = .int(1)
        params[strip + "/mix/mono"] = .int(0)
        params[strip + "/mix/fader"] = .float(0.7)
        for b in 1...16 { params[String(format: "%@/mix/%02d/on", strip, b)] = .int(0) }
    }

    // MARK: Protocol (queue)

    private func handle(_ data: Data, _ peer: UDPServer.Peer) {
        if debugOffline { return }
        guard let m = OSCMessage.decode(data) else {
            log.debug("undecodable packet bytes=\(data.count)")
            return
        }
        let now = MonotonicClock.nowMs()
        switch m.address {
        case "/xremote":
            xremote[peer.id] = Sub(peer: peer, lastMono: now)
        case "/meters":
            if m.arguments.first?.stringValue == "/meters/1" { meterSubs[peer.id] = Sub(peer: peer, lastMono: now) }
        case "/info":
            let info = OSCMessage("/info", [.string("V2.07"), .string("osc-server"), .string("X32"), .string("4.06")])
            peer.send(info.encoded())
        default:
            if m.arguments.isEmpty {
                if let v = params[m.address] { peer.send(OSCMessage(m.address, [v]).encoded()) }
            } else {
                applySet(m, from: peer)
            }
        }
    }

    private func applySet(_ m: OSCMessage, from peer: UDPServer.Peer) {
        guard let existing = params[m.address], let arg = m.arguments.first else {
            log.debug("set ignored reason=unknown_address")
            return
        }
        if debugStuck, m.address.hasPrefix(strip + "/") {
            log.debug("set ignored reason=stuck address=\(m.address)")
            return
        }
        let value: OSCArgument
        switch existing {
        case .int: guard let d = arg.doubleValue else { return }; value = .int(Int32(d.rounded()))
        case .float: guard let d = arg.doubleValue else { return }; value = .float(Float(min(1, max(0, d))))
        case .string: guard let s = arg.stringValue else { return }; value = .string(s)
        case .blob: return
        }
        params[m.address] = value
        echo(m.address, value, except: peer.id)
    }

    /// Sends the new value to every /xremote subscriber renewed within 10 s, except `except`.
    private func echo(_ address: String, _ value: OSCArgument, except: String?) {
        let now = MonotonicClock.nowMs()
        xremote = xremote.filter { now - $0.value.lastMono < 10_000 }
        let data = OSCMessage(address, [value]).encoded()
        for (id, s) in xremote where id != except { s.peer.send(data) }
    }

    private func sendMeters() {
        if debugOffline { return }
        let now = MonotonicClock.nowMs()
        meterSubs = meterSubs.filter { now - $0.value.lastMono < 10_000 }
        guard !meterSubs.isEmpty else { return }
        let t = Double(now - startMono) / 1000
        var blob = Data()
        let count: Int32 = 96
        withUnsafeBytes(of: count.littleEndian) { blob.append(contentsOf: $0) }
        for i in 0..<Int(count) {
            var level: Float = 0
            if i < 32 {
                let base = String(format: "/ch/%02d", i + 1)
                if params[base + "/mix/on"]?.doubleValue == 1 {
                    let fader = params[base + "/mix/fader"]?.doubleValue ?? 0.7
                    let wave = abs(sin(t * (0.7 + Double(i) * 0.13) + Double(i)))
                    level = Float(fader * (0.02 + 0.3 * wave) * Double.random(in: 0.9...1.1))
                }
            }
            withUnsafeBytes(of: level.bitPattern.littleEndian) { blob.append(contentsOf: $0) }
        }
        let data = OSCMessage("/meters/1", [.blob(blob)]).encoded()
        for (_, s) in meterSubs { s.peer.send(data) }
    }
}
