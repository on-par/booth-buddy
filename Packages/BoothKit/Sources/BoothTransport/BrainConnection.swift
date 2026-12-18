// BoothTransport.WSClient with hello, ping every 2 s, clock offset, reconnect backoff 0.5 s -> 5 s.
// All methods and the event callback are used on the main queue. A new WSClient is created per attempt.
// Shared by the phone (BoothBuddyKit) and the Mac Remote Console (BoothBrainCore).
import Foundation
import Network
import BoothProtocol
import BoothSupport

public final class BrainConnection {
    public enum Event {
        case connecting
        case welcome(Welcome)
        case message(ServerMessage)
        case binary(Data)
        case rejected(HelloRejectReason)
        case disconnected(reason: String)
    }
    /// Called on the main queue.
    public var onEvent: ((Event) -> Void)?
    public private(set) var clockOffsetMs: Int64 = 0
    /// MonotonicClock ms of the last text frame from the Brain (pongs included). For liveness checks.
    public private(set) var lastReceiveMs: Int64 = 0

    private var hello: Hello
    private var endpoint: NWEndpoint?
    private var client: WSClient?
    private var generation = 0
    private var explicitlyDisconnected = true
    private var welcomed = false
    private var backoff: TimeInterval = 0.5
    private var pingTimer: Timer?
    private var reconnectWork: DispatchWorkItem?
    private var pingN = 0
    private var pingSent: [Int: Int64] = [:]
    private let log = Log("BrainConnection")

    public init(hello: Hello) { self.hello = hello }

    public func connect(endpoint: NWEndpoint) {
        teardown()
        self.endpoint = endpoint
        explicitlyDisconnected = false
        backoff = 0.5
        startAttempt()
    }

    public func updateHello(_ hello: Hello) { self.hello = hello }

    public func send(_ message: ClientMessage, id: String? = nil) { client?.send(message, id: id) }
    public func sendBinary(_ data: Data) { client?.sendBinary(data) }

    public func disconnect() {
        explicitlyDisconnected = true
        teardown()
    }

    // MARK: Private

    private func teardown() {
        generation += 1
        reconnectWork?.cancel()
        reconnectWork = nil
        stopPing()
        client?.close()
        client = nil
        welcomed = false
    }

    private func startAttempt() {
        guard let endpoint, !explicitlyDisconnected else { return }
        generation += 1
        let g = generation
        let c = WSClient(endpoint: endpoint)
        client = c
        welcomed = false
        c.onEvent = { [weak self] event in
            DispatchQueue.main.async { self?.handle(event, generation: g) }
        }
        onEvent?(.connecting)
        c.connect()
    }

    private func handle(_ event: WSClient.Event, generation g: Int) {
        guard g == generation else { return }
        switch event {
        case .connected:
            client?.send(.hello(hello))
        case .text(let data):
            handleText(data)
        case .binary(let data):
            if welcomed { onEvent?(.binary(data)) }
        case .disconnected(let reason):
            generation += 1
            stopPing()
            client = nil
            welcomed = false
            onEvent?(.disconnected(reason: reason))
            scheduleReconnect()
        }
    }

    private func handleText(_ data: Data) {
        lastReceiveMs = MonotonicClock.nowMs()
        let message: ServerMessage
        do {
            message = try MessageCodec.decodeServer(data)
        } catch {
            log.warn("decode failed bytes=\(data.count) error=\(errorCode(error))")
            return
        }
        switch message {
        case .welcome(let w):
            welcomed = true
            backoff = 0.5
            clockOffsetMs = w.serverTimeMs - nowMs()
            startPing()
            onEvent?(.welcome(w))
        case .pong(let p):
            if let sent = pingSent.removeValue(forKey: p.n) {
                let now = nowMs()
                let rtt = max(0, now - sent)
                clockOffsetMs = p.serverTimeMs + rtt / 2 - now
            }
        case .helloRejected(let r):
            log.warn("hello rejected reason=\(r.reason.rawValue)")
            explicitlyDisconnected = true
            teardown()
            onEvent?(.rejected(r.reason))
        default:
            onEvent?(.message(message))
        }
    }

    private func scheduleReconnect() {
        guard !explicitlyDisconnected else { return }
        let delay = backoff
        backoff = min(backoff * 2, 5)
        let work = DispatchWorkItem { [weak self] in self?.startAttempt() }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startPing() {
        stopPing()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sendPing() }
        RunLoop.main.add(t, forMode: .common)
        pingTimer = t
        sendPing()
    }

    private func stopPing() {
        pingTimer?.invalidate()
        pingTimer = nil
        pingSent.removeAll()
    }

    private func sendPing() {
        pingN += 1
        pingSent[pingN] = nowMs()
        if pingSent.count > 8, let oldest = pingSent.keys.min() { pingSent.removeValue(forKey: oldest) }
        client?.send(.ping(Ping(n: pingN)))
    }
}
