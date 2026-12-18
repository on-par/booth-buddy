// LANE B. UDP OSC client to the X32/M32 (or the simulator). One socket, shared by the mixer service and the
// talkback gate. All internal state lives on `queue`; public helpers are safe to call from any thread.
import Foundation

public final class X32Client: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    /// Serial queue for the socket and all client state. Handlers run on it: never block it.
    let queue = DispatchQueue(label: "booth.x32.client")
    private let udp: UDPClient
    private let log = Log("X32Client")

    // Queue-confined state.
    private var handlers: [(OSCMessage) -> Void] = []
    private var onlineHandlers: [(Bool) -> Void] = []
    private var waiters: [String: [Int: CheckedContinuation<OSCArgument?, Never>]] = [:]
    private var nextWaiterId = 0
    private var timer: DispatchSourceTimer?
    private var online = false
    private var started = false
    private var lastInfoMono: Int64 = 0
    private var lastRemoteMono: Int64 = 0
    private var lastRecycleMono: Int64 = 0

    // Thread-safe state.
    private let lock = NSLock()
    private var lastPacketMono: Int64?

    public init(host: String, port: UInt16) {
        self.host = host; self.port = port
        udp = UDPClient(host: host, port: port, queue: queue)
    }

    // MARK: Lifecycle

    public func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            udp.onReceive = { [weak self] data in self?.handle(data) }
            udp.start()
            let now = MonotonicClock.nowMs()
            lastRecycleMono = now
            sendSubscriptions(now)
            sendInfo(now)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    public func stop() {
        queue.async { [self] in
            guard started else { return }
            started = false
            timer?.cancel(); timer = nil
            udp.onReceive = nil
            udp.stop()
            let all = waiters
            waiters.removeAll()
            for (_, ws) in all { for (_, c) in ws { c.resume(returning: nil) } }
            if online { online = false; for h in onlineHandlers { h(false) } }
        }
    }

    // MARK: Public API

    /// Registers a handler for every received message (replies and unsolicited echoes). Called on the client queue.
    public func addHandler(_ h: @escaping (OSCMessage) -> Void) { queue.async { self.handlers.append(h) } }

    /// Registers a handler for online/offline transitions. Called on the client queue.
    public func addOnlineHandler(_ h: @escaping (Bool) -> Void) { queue.async { self.onlineHandlers.append(h) } }

    /// Online = any packet within the last 3 s.
    public var isOnline: Bool { msSinceLastPacket < 3000 }

    /// Milliseconds since any packet arrived; Int64.max if none ever did.
    public var msSinceLastPacket: Int64 {
        lock.lock(); defer { lock.unlock() }
        guard let l = lastPacketMono else { return Int64.max }
        return max(0, MonotonicClock.nowMs() - l)
    }

    /// Fire-and-forget set. The console does not echo your own sets: read back where it matters.
    public func set(_ address: String, _ arg: OSCArgument) {
        udp.send(OSCMessage(address, [arg]).encoded())
    }

    /// Fire-and-forget query; the reply arrives through the handlers.
    public func sendQuery(_ address: String) {
        udp.send(OSCMessage(address).encoded())
    }

    /// Query with a timeout. Replies are matched by address; any number of waiters per address.
    public func query(_ address: String, timeoutMs: Int = 250) async -> OSCArgument? {
        await withCheckedContinuation { (cont: CheckedContinuation<OSCArgument?, Never>) in
            queue.async { [self] in
                nextWaiterId += 1
                let id = nextWaiterId
                waiters[address, default: [:]][id] = cont
                udp.send(OSCMessage(address).encoded())
                queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { [weak self] in
                    guard let self, let c = self.waiters[address]?.removeValue(forKey: id) else { return }
                    if self.waiters[address]?.isEmpty == true { self.waiters[address] = nil }
                    c.resume(returning: nil)
                }
            }
        }
    }

    // MARK: Internals (queue)

    private func sendSubscriptions(_ now: Int64) {
        lastRemoteMono = now
        udp.send(OSCMessage("/xremote").encoded())
        udp.send(OSCMessage("/meters", [.string("/meters/1")]).encoded())
        // Bus / matrix / main levels. UNVERIFIED on a console: block number and layout (see X32MixerService.parseLevels).
        udp.send(OSCMessage("/meters", [.string("/meters/2")]).encoded())
    }

    private func sendInfo(_ now: Int64) {
        lastInfoMono = now
        udp.send(OSCMessage("/info").encoded())
    }

    private func tick() {
        let now = MonotonicClock.nowMs()
        if now - lastInfoMono >= 1000 { sendInfo(now) }
        if now - lastRemoteMono >= 8000 { sendSubscriptions(now) }
        let nowOnline = isOnline
        if nowOnline != online { setOnline(nowOnline, now) }
        // The socket can die silently after an ICMP error; recycle it while offline.
        if !nowOnline, now - lastRecycleMono >= 5000 {
            lastRecycleMono = now
            log.debug("recycling socket host=\(host):\(port) reason=offline")
            udp.stop()
            udp.start()
        }
    }

    private func setOnline(_ v: Bool, _ now: Int64) {
        guard v != online else { return }
        online = v
        log.info("link \(v ? "online" : "offline") host=\(host):\(port)")
        if v { sendSubscriptions(now); sendInfo(now) } // console forgets /xremote while unreachable
        for h in onlineHandlers { h(v) }
    }

    private func handle(_ data: Data) {
        let now = MonotonicClock.nowMs()
        lock.lock(); lastPacketMono = now; lock.unlock()
        if !online { setOnline(true, now) }
        guard let msg = OSCMessage.decode(data) else {
            log.debug("undecodable packet bytes=\(data.count)")
            return
        }
        for h in handlers { h(msg) }
        if let arg = msg.arguments.first, let ws = waiters.removeValue(forKey: msg.address) {
            for (_, c) in ws { c.resume(returning: arg) }
        }
    }
}
