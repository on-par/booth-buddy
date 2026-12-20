// LANE B. X32 simulator on 127.0.0.1 UDP. Behaves like a console: answers queries, applies sets, echoes to OTHER
// /xremote subscribers, streams /meters/1 and /meters/2 blobs, answers /info. The talkback strip is seeded
// DELIBERATELY UNMUTED and routed to LR so Brain boot must fix it.
import Foundation

public final class SimX32Server: SimConsoleDebug, DebugRouteProvider, @unchecked Sendable {
    private struct Sub { let peer: UDPServer.Peer; var lastMono: Int64 }

    private let port: UInt16
    private let strip: String
    private let queue = DispatchQueue(label: "booth.x32.sim")
    private let server: UDPServer
    private let log = Log("SimX32")

    // queue-confined
    private var params: [String: OSCArgument] = [:]
    private var xremote: [String: Sub] = [:]
    /// Key "peerId|block", block = "/meters/1" or "/meters/2".
    private var meterSubs: [String: Sub] = [:]
    /// Arrival times of sets per address since the last reset (debug: write pacing).
    private var setLog: [String: [Int64]] = [:]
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
            params[base + "/grp/dca"] = .int(0)
            params[base + "/grp/mute"] = .int(0)
        }
        for a in 1...8 {
            let base = String(format: "/auxin/%02d", a)
            params[base + "/config/name"] = .string(a == 1 ? "Playback L/R" : String(format: "Aux %02d", a))
            params[base + "/mix/on"] = .int(a == 1 ? 1 : 0)
            params[base + "/mix/fader"] = .float(0.6)
            params[base + "/mix/st"] = .int(1)
            params[base + "/mix/mono"] = .int(0)
            params[base + "/grp/dca"] = .int(0)
            params[base + "/grp/mute"] = .int(0)
        }
        let busNames = [1: "Drums IEM", 2: "Bass IEM", 3: "Keys IEM", 4: "Gtr IEM", 5: "Vox 1 IEM", 6: "Vox 2 IEM",
                        7: "Pastor IEM", 8: "Booth"]
        for b in 1...16 {
            let base = String(format: "/bus/%02d", b)
            params[base + "/config/name"] = .string(busNames[b] ?? String(format: "Bus %02d", b))
            params[base + "/mix/st"] = .int(0)
            params[base + "/mix/mono"] = .int(0)
            params[base + "/mix/on"] = .int(1)
            params[base + "/mix/fader"] = .float(0.75)
        }
        let dcaNames = [1: "Band", 2: "Vocals", 3: "Speech"]
        for d in 1...8 {
            params["/dca/\(d)/config/name"] = .string(dcaNames[d] ?? "DCA \(d)")
            params["/dca/\(d)/on"] = .int(1)
            params["/dca/\(d)/fader"] = .float(0.75)
        }
        // Processing: digital trim, low cut and 4-band EQ (normalized 0...1 floats, int enums), a few channels shaped.
        func seedProcessing(_ base: String, lowCut: Bool, n: Int) {
            let shaped = n % 2 == 1
            params[base + "/preamp/trim"] = .float(Float(X32Processing.trim.normalized(shaped ? Double(n % 5) - 2 : 0)))
            if lowCut {
                params[base + "/preamp/hpon"] = .int(shaped ? 1 : 0)
                params[base + "/preamp/hpf"] = .float(Float(X32Processing.hpf.normalized(shaped ? 100 : 80)))
            }
            params[base + "/eq/on"] = .int(shaped ? 1 : 0)
            for (i, b) in EQBand.defaults.enumerated() {
                let e = base + "/eq/\(i + 1)"
                let gain = shaped ? [-2.0, -3.5, 2.5, 1.5][i] : 0
                params[e + "/type"] = .int(Int32(b.type.rawValue))
                params[e + "/f"] = .float(Float(X32Processing.eqFreq.normalized(shaped && i == 1 ? 350 : b.freq)))
                params[e + "/g"] = .float(Float(X32Processing.eqGain.normalized(gain)))
                params[e + "/q"] = .float(Float(X32Processing.eqQ.normalized(b.q)))
            }
        }
        for ch in 1...32 { seedProcessing(String(format: "/ch/%02d", ch), lowCut: true, n: ch) }
        for a in 1...8 { seedProcessing(String(format: "/auxin/%02d", a), lowCut: false, n: a + 1) }
        for g in 1...6 { params["/config/mute/\(g)"] = .int(0) }
        // Solo switches 01-80 and the clear-all trigger (a set to it turns every switch off).
        for i in X32Solo.range { if let a = X32Solo.address(i) { params[a] = .int(0) } }
        params[X32Solo.clearAddress] = .int(0)
        params["/main/st/config/name"] = .string("Main LR")
        params["/main/st/mix/on"] = .int(1)
        params["/main/st/mix/fader"] = .float(0.75)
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
            if let block = m.arguments.first?.stringValue, block == "/meters/1" || block == "/meters/2" {
                meterSubs[peer.id + "|" + block] = Sub(peer: peer, lastMono: now)
            }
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
        if m.address == X32Solo.clearAddress {
            // Like the console's Clear Solo: every switch that is on turns off and every subscriber hears it.
            for i in X32Solo.range {
                guard let a = X32Solo.address(i), params[a]?.doubleValue == 1 else { continue }
                params[a] = .int(0)
                echo(a, .int(0), except: nil)
            }
            return
        }
        params[m.address] = value
        var times = setLog[m.address] ?? []
        if times.count < 1000 { times.append(MonotonicClock.nowMs()) }
        setLog[m.address] = times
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
        func on(_ a: String) -> Bool { params[a]?.doubleValue == 1 }
        func wave(_ i: Int) -> Double { abs(sin(t * (0.7 + Double(i) * 0.13) + Double(i))) * Double.random(in: 0.9...1.1) }
        var ch = [Float](repeating: 0, count: 32)
        for i in 0..<32 {
            let base = String(format: "/ch/%02d", i + 1)
            if on(base + "/mix/on") {
                ch[i] = Float((params[base + "/mix/fader"]?.doubleValue ?? 0.7) * (0.02 + 0.3 * wave(i)))
            }
        }
        var aux = [Float](repeating: 0, count: 8)
        for i in 0..<8 {
            let base = String(format: "/auxin/%02d", i + 1)
            if on(base + "/mix/on") {
                aux[i] = Float((params[base + "/mix/fader"]?.doubleValue ?? 0.6) * (0.02 + 0.3 * wave(32 + i)))
            }
        }
        // /meters/1: 96 values, the 32 input channels first, then aux in 1-8 (the rest stays 0 here).
        let m1 = OSCMessage("/meters/1", [.blob(Self.blob(ch + aux + [Float](repeating: 0, count: 56)))]).encoded()
        // /meters/2: 49 values: bus 1-16, matrix 1-6, main L, main R, mono, then gain reduction (0 here).
        var m2 = [Float](repeating: 0, count: 49)
        let mix = ch.max() ?? 0
        for b in 0..<16 where on(String(format: "/bus/%02d/mix/on", b + 1)) {
            m2[b] = Float(Double(mix) * (params[String(format: "/bus/%02d/mix/fader", b + 1)]?.doubleValue ?? 0.75))
        }
        if on("/main/st/mix/on") {
            let f = params["/main/st/mix/fader"]?.doubleValue ?? 0.75
            m2[22] = Float(Double(mix) * f * Double.random(in: 0.9...1.1))
            m2[23] = Float(Double(mix) * f * Double.random(in: 0.9...1.1))
        }
        let m2Data = OSCMessage("/meters/2", [.blob(Self.blob(m2))]).encoded()
        for (key, s) in meterSubs { s.peer.send(key.hasSuffix("|/meters/2") ? m2Data : m1) }
    }

    /// int32 LE count followed by float32 LE values.
    private static func blob(_ values: [Float]) -> Data {
        var d = Data()
        withUnsafeBytes(of: Int32(values.count).littleEndian) { d.append(contentsOf: $0) }
        for v in values { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    // MARK: Debug routes (sim only)

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        // Runs addresses (comma separated) through X32WritePolicy. Optional strip=auxin/07 and allowMain=1 build the
        // policy for another configuration, so every spelling of the strip can be checked here.
        server.route("GET", "/debug/x32/policy") { [weak self] req in
            guard let self else { return .notFound }
            let strip = req.query["strip"].map { "/" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) } ?? self.strip
            let policy = X32WritePolicy(talkbackStrip: strip, allowMain: DebugRoutes.flag(req.query["allowMain"]))
            var results: [String: String] = [:]
            for a in (req.query["a"] ?? "").split(separator: ",").map(String.init) where !a.isEmpty {
                switch policy.check(a) {
                case .allow: results[a] = "allow"
                case .talkback: results[a] = "deny:talkback"
                case .deny(let why): results[a] = "deny:" + why
                }
            }
            return DebugRoutes.jsonObject(["strip": strip, "results": results])
        }
        // Set arrival times for one address since the last reset.
        server.route("GET", "/debug/x32/setlog") { [weak self] req in
            guard let self, let a = req.query["address"] else { return .text("missing address", status: 400) }
            let times = self.queue.sync { self.setLog[a] ?? [] }
            let gaps = zip(times.dropFirst(), times).map { Int($0 - $1) }
            return DebugRoutes.jsonObject(["address": a, "count": times.count, "gaps": gaps])
        }
        server.route("POST", "/debug/x32/setlog/reset") { [weak self] _ in
            guard let self else { return .notFound }
            self.queue.sync { self.setLog.removeAll() }
            return DebugRoutes.jsonObject(["ok": true])
        }
    }
}
