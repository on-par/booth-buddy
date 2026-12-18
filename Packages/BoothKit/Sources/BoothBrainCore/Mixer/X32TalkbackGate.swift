// LANE B. Console side of the talkback double gate for strip prefix S (e.g. "/ch/32" or "/auxin/07").
// SAFETY-CRITICAL. Only TalkbackGuard calls open/close/forceMute/preflight. Fails closed everywhere.
import Foundation

public final class X32TalkbackGate: TalkbackConsoleGate, @unchecked Sendable {
    public let stripPrefix: String
    private let client: X32Client
    private let log = Log("X32Gate")
    private let onAddress: String

    private let lock = NSLock()
    private var stripOn: Bool?
    private var unsafeHandler: (() -> Void)?
    private var watching = false
    private var unsafeFired = false
    private var watched: Set<String> = []
    private var watchedBuses: [Int] = []
    private var pollTimer: DispatchSourceTimer? // client.queue only

    /// Standalone gate with its own (unstarted) client: always offline. The mixer service uses the shared-client init.
    public convenience init(stripPrefix: String) {
        self.init(stripPrefix: stripPrefix, client: X32Client(host: "127.0.0.1", port: BrainConfig.simX32Port))
    }

    public init(stripPrefix: String, client: X32Client) {
        self.stripPrefix = stripPrefix
        self.client = client
        onAddress = stripPrefix + "/mix/on"
        client.addHandler { [weak self] msg in self?.observe(msg) }
        client.addOnlineHandler { [weak self] online in
            guard !online, let self else { return }
            self.lock.lock(); self.stripOn = nil; self.lock.unlock()
        }
    }

    // MARK: TalkbackConsoleGate

    public var onUnsafeChange: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return unsafeHandler }
        set { lock.lock(); unsafeHandler = newValue; lock.unlock() }
    }

    public var isStripOpenCached: Bool? {
        lock.lock(); defer { lock.unlock() }
        return stripOn
    }

    public func forceMute() async -> Bool {
        disarm()
        for attempt in 0..<2 {
            sendMuteAll()
            if await confirmStrip(0) { return true }
            log.warn("force-mute not confirmed strip=\(stripPrefix) attempt=\(attempt + 1)")
        }
        return false
    }

    public func preflight(buses: [Int]) async throws {
        guard client.isOnline else { throw TalkbackGateError.consoleOffline }
        var addrs = [stripPrefix + "/mix/st", stripPrefix + "/mix/mono"]
        for b in Set(buses).sorted() {
            addrs.append(String(format: "/bus/%02d/mix/st", b))
            addrs.append(String(format: "/bus/%02d/mix/mono", b))
        }
        let client = self.client
        let results: [OSCArgument?] = await withTaskGroup(of: (Int, OSCArgument?).self) { group in
            for (i, a) in addrs.enumerated() { group.addTask { (i, await client.query(a)) } }
            var out = [OSCArgument?](repeating: nil, count: addrs.count)
            for await (i, v) in group { out[i] = v }
            return out
        }
        // A routed (value 1) or unreadable answer always wins.
        for (i, v) in results.enumerated() {
            guard let v else { continue }
            guard let d = v.doubleValue else { throw TalkbackGateError.mainsRouted("unreadable \(addrs[i])") }
            if d >= 0.5 { throw TalkbackGateError.mainsRouted(addrs[i]) }
        }
        if let firstMissing = results.firstIndex(where: { $0 == nil }) {
            let allMissing = !results.contains(where: { $0 != nil })
            if allMissing || client.msSinceLastPacket > 1500 { throw TalkbackGateError.consoleOffline }
            throw TalkbackGateError.mainsRouted("timeout \(addrs[firstMissing])")
        }
    }

    public func open(buses: [Int]) async throws {
        let targets = Set(buses.filter { (1...16).contains($0) })
        guard !targets.isEmpty else { throw TalkbackGateError.readbackFailed }
        arm(buses: targets.sorted())
        for b in 1...16 { client.set(String(format: "%@/mix/%02d/on", stripPrefix, b), .int(targets.contains(b) ? 1 : 0)) }
        client.set(onAddress, .int(1))
        if await confirmStrip(1) { return }
        log.warn("open read-back failed strip=\(stripPrefix); closing")
        _ = await close()
        throw TalkbackGateError.readbackFailed
    }

    public func close() async -> Bool {
        disarm()
        for attempt in 0..<4 { // initial try + up to 3 retries at 100 ms
            if attempt > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
            client.set(onAddress, .int(0))
            for b in 1...16 { client.set(String(format: "%@/mix/%02d/on", stripPrefix, b), .int(0)) }
            client.set(onAddress, .int(0))
            if await confirmStrip(0) { return true }
            log.warn("close not confirmed strip=\(stripPrefix) attempt=\(attempt + 1)")
        }
        return false
    }

    // MARK: Helpers

    /// Query S/mix/on and return true only if it equals `expected` within 250 ms.
    private func confirmStrip(_ expected: Int) async -> Bool {
        guard let v = await client.query(onAddress), let d = v.doubleValue else { return false }
        let ok = Int(d.rounded()) == expected
        if ok { setCache(expected == 1) }
        return ok
    }

    private func setCache(_ v: Bool?) { lock.lock(); stripOn = v; lock.unlock() }

    private func sendMuteAll() {
        client.set(onAddress, .int(0))
        for b in 1...16 { client.set(String(format: "%@/mix/%02d/on", stripPrefix, b), .int(0)) }
        client.set(stripPrefix + "/mix/st", .int(0))
        client.set(stripPrefix + "/mix/mono", .int(0))
        client.set(onAddress, .int(0))
    }

    /// Every message (reply or /xremote echo) passes through here.
    private func observe(_ msg: OSCMessage) {
        guard let d = msg.arguments.first?.doubleValue else { return }
        var fire: (() -> Void)?
        lock.lock()
        if msg.address == onAddress { stripOn = d >= 0.5 }
        if watching, d >= 0.5, !unsafeFired, watched.contains(msg.address) {
            unsafeFired = true
            fire = unsafeHandler
            log.warn("unsafe routing seen while open address=\(msg.address)")
        }
        lock.unlock()
        fire?()
    }

    /// Start watching routing (echoes + 250 ms poll backstop). One onUnsafeChange per arm.
    private func arm(buses: [Int]) {
        var set: Set<String> = [stripPrefix + "/mix/st", stripPrefix + "/mix/mono"]
        for b in buses { set.insert(String(format: "/bus/%02d/mix/st", b)); set.insert(String(format: "/bus/%02d/mix/mono", b)) }
        lock.lock()
        watching = true; unsafeFired = false; watched = set; watchedBuses = buses
        lock.unlock()
        client.queue.async { [self] in
            pollTimer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: client.queue)
            t.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.lock(); let addrs = self.watching ? Array(self.watched) : []; self.lock.unlock()
                for a in addrs { self.client.sendQuery(a) }
            }
            pollTimer = t
            t.resume()
        }
    }

    private func disarm() {
        lock.lock(); watching = false; watched = []; watchedBuses = []; lock.unlock()
        client.queue.async { [self] in
            pollTimer?.cancel(); pollTimer = nil
        }
    }
}
