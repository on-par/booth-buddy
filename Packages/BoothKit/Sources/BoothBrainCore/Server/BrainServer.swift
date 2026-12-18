// WebSocket listener + Bonjour advertisement. One ClientSession per connection.
import Foundation
import Network
import BoothTransport

public final class BrainServer: @unchecked Sendable {
    private let port: UInt16
    private let brainName: String
    private let hub: Hub
    private let services: BrainServices
    private let router: CommandRouter
    private let pairing: Pairing
    private let txt: [String: String]
    private let queue = DispatchQueue(label: "booth.server")
    private let lock = SimpleLock()
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: ClientSession] = [:]
    private let log = Log("BrainServer")

    /// `txt` is the Bonjour TXT record, e.g. {v, id, role, sim}. Never secrets.
    public init(port: UInt16, brainName: String, hub: Hub, services: BrainServices, router: CommandRouter,
                pairing: Pairing, txt: [String: String]) {
        self.port = port; self.brainName = brainName; self.hub = hub; self.services = services; self.router = router
        self.pairing = pairing; self.txt = txt
    }

    /// Binds the port (throws if it cannot) and starts advertising `_boothbuddy._tcp`.
    public func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ServiceError("bad_port") }
        let params = WSParameters.make()
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: nwPort)
        l.service = NWListener.Service(name: brainName, type: WSParameters.bonjourType, domain: nil,
                                       txtRecord: NWTXTRecord(txt))
        l.serviceRegistrationUpdateHandler = { [weak self] change in
            self?.log.debug("bonjour registration change=\(String(describing: change))")
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }

        final class Gate: @unchecked Sendable { var error: String?; var done = false }
        let gate = Gate()
        let sem = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready:
                if !gate.done { gate.done = true; sem.signal() }
            case .failed(let e):
                self?.log.error("listener failed port=\(self?.port ?? 0) error=\(errorCode(e))")
                if !gate.done { gate.error = errorCode(e); gate.done = true; sem.signal() }
            default: break
            }
        }
        listener = l
        l.start(queue: queue)
        if sem.wait(timeout: .now() + 3) == .timedOut { log.warn("listener not ready after 3s port=\(port)") }
        if let e = gate.error {
            l.cancel(); listener = nil
            throw ServiceError("listen_failed \(e)")
        }
        log.info("listening ws port=\(port) bonjour=\(WSParameters.bonjourType)")
    }

    /// Cancels the listener and waits (up to 2 s) until it is fully torn down, so the port can be re-bound.
    public func stop() async {
        lock.lock(); let all = Array(sessions.values); sessions = [:]; lock.unlock()
        for s in all { s.close(reason: "server_stop") }
        guard let l = listener else { return }
        listener = nil
        await awaitCancelled(l, queue: queue, log: log, what: "ws port=\(port)")
    }

    private func accept(_ c: NWConnection) {
        let session = ClientSession(connection: c, hub: hub, services: services, router: router, pairing: pairing) { [weak self] s in
            guard let self else { return }
            self.lock.lock(); self.sessions[ObjectIdentifier(s)] = nil; self.lock.unlock()
        }
        lock.lock(); sessions[ObjectIdentifier(session)] = session; lock.unlock()
        session.start()
    }
}

/// Cancels an NWListener and waits for `.cancelled` (bounded). Logs when the wait times out.
func awaitCancelled(_ l: NWListener, queue: DispatchQueue, log: Log, what: String) async {
    final class Once: @unchecked Sendable {
        let lock = NSLock(); var done = false
        func fire() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }
    let once = Once()
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        l.stateUpdateHandler = { st in
            if case .cancelled = st, once.fire() { c.resume() }
        }
        l.cancel()
        queue.asyncAfter(deadline: .now() + 2) {
            if once.fire() {
                log.warn("listener cancel not confirmed within 2 s \(what)")
                c.resume()
            }
        }
    }
}
