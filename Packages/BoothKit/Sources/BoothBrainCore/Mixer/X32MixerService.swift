// LANE B. X32/M32 mixer adapter: channel sync, /xremote echoes, meters at 10 Hz, mute/fader with read-back.
// The talkback strip is never exposed here; it belongs to the talkback gate.
import Foundation

public final class X32MixerService: MixerService, @unchecked Sendable {
    public let gate: TalkbackConsoleGate
    public var isOnline: Bool { client.isOnline }

    private struct Strip {
        var name: String?
        var on: Bool?
        var fader: Double?
        var role: String?
    }

    private let client: X32Client
    private let host: String
    private let simulated: Bool
    private let stripChannel: Int?
    private let order: [Int]
    private let log = Log("X32Mixer")
    private let q = DispatchQueue(label: "booth.x32.mixer")

    // q-confined state.
    private weak var hub: BrainHub?
    private var strips: [Int: Strip] = [:]
    private var synced: Set<String> = []
    private var lastPublished: MixerState?
    private var publishPending = false
    private var latestMeters: [Double]?
    private var lastMeterMono: Int64 = 0
    private var meterTimer: DispatchSourceTimer?
    private var resyncTimer: DispatchSourceTimer?
    private var syncGeneration = 0
    private var started = false

    public init(host: String, port: UInt16, config: BrainConfig, simulated: Bool) {
        self.host = host
        self.simulated = simulated
        let prefix = config.talkback.stripPrefix
        var stripCh: Int?
        if prefix.hasPrefix("/ch/") { stripCh = Int(prefix.dropFirst(4)) }
        stripChannel = stripCh
        var seen = Set<Int>()
        var chans: [Int] = []
        var initial: [Int: Strip] = [:]
        for c in config.mixer.channels where (1...32).contains(c.ch) && c.ch != stripCh && seen.insert(c.ch).inserted {
            chans.append(c.ch)
            initial[c.ch] = Strip(role: c.role)
        }
        order = chans
        strips = initial
        let cl = X32Client(host: host, port: port)
        client = cl
        gate = X32TalkbackGate(stripPrefix: prefix, client: cl)
    }

    // MARK: MixerService

    public func start(hub: BrainHub) {
        client.addHandler { [weak self] msg in self?.q.async { self?.apply(msg) } }
        client.addOnlineHandler { [weak self] online in self?.q.async { self?.onlineChanged(online) } }
        q.async { [self] in
            guard !started else { return }
            started = true
            self.hub = hub
            publishLink(online: false)
            if client.isOnline { onlineChanged(true) }

            let mt = DispatchSource.makeTimerSource(queue: q)
            mt.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
            mt.setEventHandler { [weak self] in self?.publishMeters() }
            meterTimer = mt
            mt.resume()

            let rt = DispatchSource.makeTimerSource(queue: q)
            rt.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(1))
            rt.setEventHandler { [weak self] in
                guard let self, self.client.isOnline else { return }
                self.beginSync()
            }
            resyncTimer = rt
            rt.resume()
        }
        client.start()
    }

    public func stop() {
        q.async { [self] in
            started = false
            meterTimer?.cancel(); meterTimer = nil
            resyncTimer?.cancel(); resyncTimer = nil
            syncGeneration += 1
        }
        client.stop()
    }

    public func setMute(channel: Int, muted: Bool) async throws {
        let addr = try mixAddress(channel, "on")
        client.set(addr, .int(muted ? 0 : 1))
        guard let v = await client.query(addr), let d = v.doubleValue, (d >= 0.5) == !muted else {
            log.warn("mute not confirmed ch=\(channel)")
            throw ServiceError("Console did not confirm the mute change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    public func setFader(channel: Int, value: Double) async throws {
        let addr = try mixAddress(channel, "fader")
        let target = min(1, max(0, value))
        client.set(addr, .float(Float(target)))
        guard let v = await client.query(addr), let d = v.doubleValue, abs(d - target) < 0.02 else {
            log.warn("fader not confirmed ch=\(channel)")
            throw ServiceError("Console did not confirm the fader change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    // MARK: Validation

    private func mixAddress(_ channel: Int, _ leaf: String) throws -> String {
        if let s = stripChannel, channel == s { throw ServiceError("Talkback strip is controlled by Booth Brain") }
        guard order.contains(channel) else { throw ServiceError("Unknown channel \(channel)") }
        return String(format: "/ch/%02d/mix/%@", channel, leaf)
    }

    // MARK: Link + sync (q)

    private func publishLink(online: Bool) {
        let status: LinkStatus
        if online { status = simulated ? LinkStatus(id: .mixer, status: .sim, detail: "X32 simulator")
                                       : LinkStatus(id: .mixer, status: .connected, detail: host) }
        else { status = LinkStatus(id: .mixer, status: .offline, detail: simulated ? "X32 simulator not responding" : "No response from \(host)") }
        hub?.publish(link: status)
    }

    private func onlineChanged(_ online: Bool) {
        guard started else { return }
        publishLink(online: online)
        if online { beginSync() }
    }

    private func beginSync() {
        synced.removeAll()
        syncGeneration += 1
        syncRound(generation: syncGeneration, attempt: 0)
    }

    private func syncRound(generation: Int, attempt: Int) {
        guard started, generation == syncGeneration else { return }
        var missing = 0
        for ch in order {
            for leaf in ["config/name", "mix/on", "mix/fader"] {
                let a = String(format: "/ch/%02d/%@", ch, leaf)
                if !synced.contains(a) { client.sendQuery(a); missing += 1 }
            }
        }
        if missing == 0 { return }
        if attempt >= 6 { log.warn("sync incomplete missing=\(missing)"); return }
        q.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.syncRound(generation: generation, attempt: attempt + 1)
        }
    }

    // MARK: Incoming (q)

    private func apply(_ msg: OSCMessage) {
        if msg.address == "/meters/1" {
            if case .blob(let d)? = msg.arguments.first, let m = X32MixerService.parseMeters(d) {
                latestMeters = m
                lastMeterMono = MonotonicClock.nowMs()
            }
            return
        }
        let p = msg.address.split(separator: "/", omittingEmptySubsequences: true)
        guard p.count >= 4, p[0] == "ch", let ch = Int(p[1]), var s = strips[ch], let arg = msg.arguments.first else { return }
        switch (p[2], p[3]) {
        case ("config", "name"):
            guard let n = arg.stringValue else { return }
            s.name = n
        case ("mix", "on"):
            guard let d = arg.doubleValue else { return }
            s.on = d >= 0.5
        case ("mix", "fader"):
            guard let d = arg.doubleValue else { return }
            s.fader = min(1, max(0, d))
        default:
            return
        }
        strips[ch] = s
        synced.insert(msg.address)
        schedulePublish()
    }

    private func schedulePublish() {
        guard !publishPending else { return }
        publishPending = true
        q.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
            guard let self else { return }
            self.publishPending = false
            let state = MixerState(channels: self.order.map { ch in
                let s = self.strips[ch] ?? Strip()
                let name = (s.name?.isEmpty == false) ? s.name! : String(format: "Ch %02d", ch)
                return MixerChannel(id: ch, name: name, role: s.role, muted: !(s.on ?? false), fader: s.fader ?? 0)
            })
            guard state != self.lastPublished else { return }
            self.lastPublished = state
            self.hub?.publish(mixer: state)
        }
    }

    private func publishMeters() {
        guard let m = latestMeters, MonotonicClock.nowMs() - lastMeterMono < 1000, client.isOnline else { return }
        hub?.publish(meters: order.map { $0 - 1 < m.count ? m[$0 - 1] : 0 })
    }

    /// /meters/1 blob (length prefix already stripped by OSCMessage.decode): int32 LE count, float32 LE values.
    /// Returns the first 32 values normalised with clamp((20*log10(v)+60)/60, 0, 1).
    static func parseMeters(_ blob: Data) -> [Double]? {
        let b = [UInt8](blob)
        guard b.count >= 4 else { return nil }
        func u32(_ i: Int) -> UInt32 {
            UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
        let count = min(Int(u32(0)), (b.count - 4) / 4, 32)
        guard count > 0 else { return nil }
        return (0..<count).map { i in
            let v = Double(Float(bitPattern: u32(4 + i * 4)))
            guard v.isFinite, v > 0 else { return 0 }
            return min(1, max(0, (20 * log10(v) + 60) / 60))
        }
    }
}
