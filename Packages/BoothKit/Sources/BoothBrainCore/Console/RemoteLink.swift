// Remote Console link: a WebSocket client of a Host (BoothTransport.BrainConnection), role "console".
// BrainConnection reconnects with backoff; this adds a silence watchdog so a vanished Host is reported within
// a few seconds, and replays the current state when start() is called again (hand-over from the chooser).
// Never queues: sends while not live are dropped.
import Foundation
import Network
import BoothTransport

public final class RemoteLink: ConsoleLink {
    public enum State: Equatable {
        case idle
        case connecting
        case live
        case disconnected(String)
        case rejected(HelloRejectReason)
    }

    public var onEvent: ((ConsoleLinkEvent) -> Void)?
    public let isLocalHost = false
    public var clockOffsetMs: Int64 { connection.clockOffsetMs }
    public private(set) var state: State = .idle
    public private(set) var welcome: Welcome?
    public let endpoint: NWEndpoint
    public let clientId: String

    /// No frame (pongs included, pinged every 2 s) for this long while live = the Host is gone.
    static let silenceLimitMs: Int64 = 6000

    private let connection: BrainConnection
    private var watchdog: Timer?
    private let log = Log("RemoteLink")

    /// `endpoint` is a ws:// URL endpoint or a Bonjour service endpoint.
    public init(endpoint: NWEndpoint, hello: Hello) {
        self.endpoint = endpoint
        self.clientId = hello.clientId
        self.connection = BrainConnection(hello: hello)
    }

    public convenience init(host: String, port: UInt16, hello: Hello) {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.contains(":") && !h.hasPrefix("[") { h = "[\(h)]" }
        let url = URL(string: "ws://\(h):\(port)/") ?? URL(fileURLWithPath: "/")
        self.init(endpoint: .url(url), hello: hello)
    }

    /// Main queue. A second call while running only replays the current state to the current onEvent.
    public func start() {
        guard state == .idle else { return replay() }
        connection.onEvent = { [weak self] e in self?.handle(e) }
        state = .connecting
        connection.connect(endpoint: endpoint)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkSilence() }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    deinit {
        watchdog?.invalidate()
        connection.disconnect()
    }

    public func stop() {
        watchdog?.invalidate(); watchdog = nil
        connection.disconnect()
        let was = state
        state = .idle
        welcome = nil
        if was == .live || was == .connecting { onEvent?(.disconnected(reason: "stopped")) }
    }

    public func send(_ message: ClientMessage, id: String?) {
        guard state == .live else {
            log.debug("send dropped type=\(message.type) reason=not_live")
            return
        }
        connection.send(message, id: id)
    }

    // MARK: Private

    private func replay() {
        switch state {
        case .idle: break
        case .connecting: onEvent?(.connecting)
        case .live: if let welcome { onEvent?(.welcome(welcome)) }
        case .disconnected(let r): onEvent?(.disconnected(reason: r))
        case .rejected(let r): onEvent?(.rejected(r))
        }
    }

    private func handle(_ e: BrainConnection.Event) {
        switch e {
        case .connecting:
            state = .connecting
            onEvent?(.connecting)
        case .welcome(let w):
            welcome = w
            state = .live
            log.info("welcome host=\((w.hostId ?? "-").prefix(8)) sim=\(w.simMode) permissions=\(w.permissions?.count ?? 0)")
            onEvent?(.welcome(w))
        case .message(let m):
            onEvent?(.message(m))
        case .binary:
            break
        case .rejected(let r):
            // BrainConnection does not retry after a rejection.
            state = .rejected(r)
            welcome = nil
            onEvent?(.rejected(r))
        case .disconnected(let reason):
            if state == .live { log.info("disconnected reason=\(reason)") } else { log.debug("attempt failed reason=\(reason)") }
            state = .disconnected(reason)
            onEvent?(.disconnected(reason: reason))
        }
    }

    private func checkSilence() {
        guard state == .live else { return }
        let silent = MonotonicClock.nowMs() - connection.lastReceiveMs
        guard silent > Self.silenceLimitMs else { return }
        log.warn("host silent ms=\(silent); reconnecting")
        state = .disconnected("no_reply")
        onEvent?(.disconnected(reason: "no_reply"))
        connection.connect(endpoint: endpoint)
    }
}
