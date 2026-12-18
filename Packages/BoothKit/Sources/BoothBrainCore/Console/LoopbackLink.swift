// The Host window as an in-process peer {clientId: "host-console", role: "console"}. It registers a Hub observer and
// sends every command through the same CommandRouter as phones. Re-attaches after a restart/Apply (new Hub).
import Foundation

public final class LoopbackLink: ConsoleLink {
    public static let clientId = "host-console"
    public var onEvent: ((ConsoleLinkEvent) -> Void)?
    public let isLocalHost = true
    public var clientId: String { LoopbackLink.clientId }
    public let clockOffsetMs: Int64 = 0

    private let runtime: BrainRuntime
    private let peer: Peer
    private var hub: Hub?
    private var observer: HubObserver?
    private var timer: Timer?
    private let log = Log("LoopbackLink")

    public init(runtime: BrainRuntime = .shared, name: String = "Host") {
        self.runtime = runtime
        self.peer = Peer(clientId: LoopbackLink.clientId, name: name, role: "console", online: true)
    }

    public func start() {
        onEvent?(.connecting)
        attachIfNeeded()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.attachIfNeeded() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        timer?.invalidate(); timer = nil
        detach(reason: "stopped")
    }

    public func send(_ message: ClientMessage, id: String?) {
        guard let router = runtime.router, runtime.hub === hub, observer != nil else {
            log.debug("send dropped type=\(message.type) reason=host_not_running")
            return
        }
        router.route(ClientEnvelope(id: id, message: message), from: peer)
    }

    /// Main queue. Follows runtime.hub: attaches when the Host is up, re-attaches after a restart.
    private func attachIfNeeded() {
        let current = runtime.isServing ? runtime.hub : nil
        guard current !== hub else { return }
        detach(reason: current == nil ? "host_stopped" : "host_restarted")
        guard let current else { return }
        hub = current
        observer = current.addObserver(peer: peer) { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.hub === current else { return }
                if case .welcome(let w) = message { self.onEvent?(.welcome(w)) } else { self.onEvent?(.message(message)) }
            }
        }
    }

    private func detach(reason: String) {
        if let o = observer, let h = hub { h.removeObserver(o) }
        let had = hub != nil
        observer = nil; hub = nil
        if had { onEvent?(.disconnected(reason: reason)) }
    }
}
