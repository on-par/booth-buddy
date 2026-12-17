// Central state + fan-out. Every mutation and every send runs on one serial queue ("booth.hub").
// Publishers must never be called back synchronously from here: TalkbackGuard calls publish(ptt:) from its own
// queue and uses q.sync elsewhere, so the hub only ever pushes bytes into sessions (non-blocking).
import Foundation

public final class Hub: BrainHub, @unchecked Sendable {
    public let brainName: String
    public let simMode: Bool
    public let clientConfig: ClientConfig
    private let flight: FlightService
    private let q = DispatchQueue(label: "booth.hub")
    private var state: BoothSnapshot
    private var sessions: [String: ClientSession] = [:]
    private let log = Log("Hub")

    public init(brainName: String, simMode: Bool, clientConfig: ClientConfig, flight: FlightService) {
        self.brainName = brainName; self.simMode = simMode; self.clientConfig = clientConfig; self.flight = flight
        self.state = BoothSnapshot(ptt: PTTState(maxDurationSec: clientConfig.pttMaxSec))
    }

    public func snapshot() -> BoothSnapshot { q.sync { state } }
    public var clientCount: Int { q.sync { sessions.count } }

    // MARK: Publishing (broadcast only on change)

    private func update<T: Equatable>(_ keyPath: WritableKeyPath<BoothSnapshot, T>, _ value: T,
                                      _ make: @escaping (T) -> ServerMessage) {
        q.async {
            guard self.state[keyPath: keyPath] != value else { return }
            self.state[keyPath: keyPath] = value
            self.fanOut(make(value))
        }
    }

    public func publish(mixer: MixerState) { update(\.mixer, mixer) { .mixerState($0) } }
    public func publish(pp: PPState) { update(\.pp, pp) { .ppState($0) } }
    public func publish(pco: PCOState) { update(\.pco, pco) { .pcoState($0) } }
    public func publish(team: TeamState) { update(\.team, team) { .teamState($0) } }
    public func publish(atem: ATEMState) { update(\.atem, atem) { .atemState($0) } }
    public func publish(lighting: LightingState) { update(\.lighting, lighting) { .lightingState($0) } }
    public func publish(ptt: PTTState) { update(\.ptt, ptt) { .pttState($0) } }

    public func publish(link: LinkStatus) {
        q.async {
            if let i = self.state.links.firstIndex(where: { $0.id == link.id }) {
                guard self.state.links[i] != link else { return }
                self.state.links[i] = link
            } else {
                self.state.links.append(link)
            }
            self.fanOut(.links(Links(links: self.state.links)))
        }
    }

    public func publish(meters: [Double]) {
        q.async {
            guard !self.sessions.isEmpty else { return }
            let data = MessageCodec.encode(.mixerMeters(Meters(l: meters)))
            for s in self.sessions.values { s.sendText(data, droppable: true) }
        }
    }

    public func record(_ draft: FlightDraft) {
        q.async {
            let entry = self.flight.append(draft)
            if draft.kind == .moment || draft.kind == .issue { self.fanOut(.flightEntry(entry)) }
        }
    }

    public func alert(_ level: AlertLevel, _ text: String) {
        log.info("alert level=\(level.rawValue)")
        q.async { self.fanOut(.alert(Alert(level: level, text: text))) }
    }

    // MARK: Delivery

    public func send(_ message: ServerMessage, to clientId: String) {
        q.async {
            guard let s = self.sessions[clientId] else {
                self.log.debug("send dropped type=\(message.type) reason=no_session")
                return
            }
            s.sendText(MessageCodec.encode(message))
        }
    }

    public func sendBinary(_ data: Data, to clientId: String) {
        q.async { self.sessions[clientId]?.sendBinary(data) }
    }

    public func broadcast(_ message: ServerMessage) { q.async { self.fanOut(message) } }

    /// Must run on `q`.
    private func fanOut(_ message: ServerMessage) {
        guard !sessions.isEmpty else { return }
        let data = MessageCodec.encode(message)
        for s in sessions.values { s.sendText(data) }
    }

    // MARK: Session registry (used by ClientSession)

    /// Registers an authenticated session, sends it `welcome`, and broadcasts presence.
    /// Returns the session it replaced (same clientId), which the caller must supersede.
    func admit(_ session: ClientSession, peer: Peer) -> ClientSession? {
        q.sync {
            let old = sessions[peer.clientId]
            sessions[peer.clientId] = session
            if let i = state.presence.firstIndex(where: { $0.clientId == peer.clientId }) {
                state.presence[i] = peer
            } else {
                state.presence.append(peer)
            }
            let welcome = Welcome(brainName: brainName, sessionId: session.sessionId, serverTimeMs: nowMs(),
                                  simMode: simMode, snapshot: state, config: clientConfig)
            session.sendText(MessageCodec.encode(.welcome(welcome)))
            fanOut(.presence(Presence(peers: state.presence)))
            return old
        }
    }

    /// Marks the peer offline and broadcasts presence, unless a newer session already replaced this one.
    func unregister(_ session: ClientSession) {
        guard let clientId = session.clientId else { return }
        q.async {
            guard self.sessions[clientId] === session else { return }
            self.sessions[clientId] = nil
            if let i = self.state.presence.firstIndex(where: { $0.clientId == clientId }) {
                self.state.presence[i].online = false
            }
            self.fanOut(.presence(Presence(peers: self.state.presence)))
        }
    }
}
