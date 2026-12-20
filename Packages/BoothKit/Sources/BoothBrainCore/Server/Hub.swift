// Central state + fan-out. Every mutation and every send runs on one serial queue ("booth.hub").
// Publishers must never be called back synchronously from here: TalkbackGuard calls publish(ptt:) from its own
// queue and uses q.sync elsewhere, so the hub only ever pushes bytes into sessions (non-blocking) and hands values to
// in-process observers (which must hop to their own queue).
import Foundation

/// An in-process peer (the Host window). Receives every ServerMessage a WebSocket client would, including meters.
public final class HubObserver: @unchecked Sendable {
    public let peer: Peer
    let deliver: (ServerMessage) -> Void
    init(peer: Peer, deliver: @escaping (ServerMessage) -> Void) { self.peer = peer; self.deliver = deliver }
}

public final class Hub: BrainHub, @unchecked Sendable {
    public let brainName: String
    public let simMode: Bool
    public let clientConfig: ClientConfig
    public let hostId: String
    private let flight: FlightService
    private let deviceModes: [String: DeviceMode]
    private let permissionsFor: (String) -> [String]
    private let q = DispatchQueue(label: "booth.hub")
    private var state: BoothSnapshot
    private var sessions: [String: ClientSession] = [:]
    private var observers: [String: HubObserver] = [:]
    private var levelSubscribers: Set<String> = []
    /// Device ids whose status a service publishes itself (link-derived status is then ignored).
    private var explicitDevices: Set<String> = []
    private let log = Log("Hub")

    public static let capabilities = ["router", "strips", "levels", "devices", "ptt.kill", "pco.control", "atem.control",
                                      "pp.slides", "pp.timers", "lighting.previous", "mixer.solo", "mixer.names", "mixer.dcas",
                                      "mixer.liveStrips", "lighting.pins",
                                      "mixer.armMain", "mixer.focus", "mixer.auxLevels", "talkback.optIn",
                                      "mixer.processing", "pp.thumbnail"]

    public init(brainName: String, simMode: Bool, clientConfig: ClientConfig, flight: FlightService,
                hostId: String = UUID().uuidString, deviceModes: [String: DeviceMode] = [:],
                permissionsFor: @escaping (String) -> [String] = { _ in [] }) {
        self.brainName = brainName; self.simMode = simMode; self.clientConfig = clientConfig; self.flight = flight
        self.hostId = hostId; self.deviceModes = deviceModes; self.permissionsFor = permissionsFor
        self.state = BoothSnapshot(ptt: PTTState(maxDurationSec: clientConfig.pttMaxSec), devices: [], strips: [])
    }

    public func snapshot() -> BoothSnapshot { q.sync { state } }
    /// WebSocket clients only (in-process observers are not counted).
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
    public func publish(processing: [MixerProcessing]) {
        update(\.processing, Optional(processing)) { .mixerProcessing(MixerProcessingList(strips: $0 ?? [])) }
    }
    public func publish(ppThumbnail: PPThumbnail?) {
        update(\.ppThumbnail, ppThumbnail) { .ppThumbnail($0 ?? PPThumbnail(presentationUUID: nil, slideIndex: nil, jpeg: nil)) }
    }
    public func publish(strips: [MixerStrip]) { update(\.strips, Optional(strips)) { .mixerStrips(MixerStrips(strips: $0 ?? [])) } }

    public func publish(link: LinkStatus) {
        q.async {
            if let i = self.state.links.firstIndex(where: { $0.id == link.id }) {
                guard self.state.links[i] != link else { return }
                self.state.links[i] = link
            } else {
                self.state.links.append(link)
            }
            self.fanOut(.links(Links(links: self.state.links)))
            let id = link.id.rawValue
            if !self.explicitDevices.contains(id) { self.storeDevice(self.derivedDevice(link)) }
        }
    }

    public func publish(device: DeviceStatus) {
        q.async {
            self.explicitDevices.insert(device.id)
            self.storeDevice(device)
        }
    }

    /// Must run on `q`.
    private func storeDevice(_ d: DeviceStatus) {
        var list = state.devices ?? []
        if let i = list.firstIndex(where: { $0.id == d.id }) {
            guard list[i] != d else { return }
            list[i] = d
        } else {
            list.append(d)
        }
        state.devices = list
        fanOut(.devicesState(DevicesState(devices: list)))
    }

    private func derivedDevice(_ link: LinkStatus) -> DeviceStatus {
        let id = link.id.rawValue
        let sendOnly = link.id == .lighting
        let mode = deviceModes[id] ?? (link.status == .sim ? .sim : .live)
        let health: DeviceHealth
        switch link.status {
        case .connected, .sim: health = sendOnly ? .unconfirmed : .ok
        case .connecting: health = .degraded
        case .offline: health = .offline
        case .disabled: health = .disabled
        }
        let previous = state.devices?.first { $0.id == id }
        let lastOk = health == .ok ? nowMs() : previous?.lastOkMs
        return DeviceStatus(id: id, mode: mode, state: health, detail: link.detail, lastOkMs: lastOk,
                            sendOnly: sendOnly ? true : nil)
    }

    public func publish(meters: [Double]) {
        q.async {
            guard !self.sessions.isEmpty || !self.observers.isEmpty else { return }
            let message = ServerMessage.mixerMeters(Meters(l: meters))
            if !self.sessions.isEmpty {
                let data = MessageCodec.encode(message)
                for s in self.sessions.values { s.sendText(data, droppable: true) }
            }
            for o in self.observers.values { o.deliver(message) }
        }
    }

    public func publish(levels: MixerLevels) {
        q.async {
            guard !self.levelSubscribers.isEmpty else { return }
            let message = ServerMessage.mixerLevels(levels)
            let data = MessageCodec.encode(message)
            for id in self.levelSubscribers {
                if let s = self.sessions[id] { s.sendText(data, droppable: true) } else { self.observers[id]?.deliver(message) }
            }
        }
    }

    /// mixer.subscribe {levels}. Cleared when the client goes away.
    public func setLevelsSubscription(clientId: String, on: Bool) {
        q.async { if on { self.levelSubscribers.insert(clientId) } else { self.levelSubscribers.remove(clientId) } }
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
            if let s = self.sessions[clientId] {
                s.sendText(MessageCodec.encode(message))
            } else if let o = self.observers[clientId] {
                o.deliver(message)
            } else {
                self.log.debug("send dropped type=\(message.type) client=\(clientId.prefix(8)) reason=no_session")
            }
        }
    }

    public func sendBinary(_ data: Data, to clientId: String) {
        q.async { self.sessions[clientId]?.sendBinary(data) }
    }

    public func broadcast(_ message: ServerMessage) { q.async { self.fanOut(message) } }

    /// Must run on `q`.
    private func fanOut(_ message: ServerMessage) {
        if !sessions.isEmpty {
            let data = MessageCodec.encode(message)
            for s in sessions.values { s.sendText(data) }
        }
        for o in observers.values { o.deliver(message) }
    }

    private func makeWelcome(sessionId: String, role: String) -> Welcome {
        Welcome(brainName: brainName, sessionId: sessionId, serverTimeMs: nowMs(), simMode: simMode, snapshot: state,
                config: clientConfig, capabilities: Hub.capabilities, hostId: hostId, permissions: permissionsFor(role))
    }

    private func markPresent(_ peer: Peer) {
        if let i = state.presence.firstIndex(where: { $0.clientId == peer.clientId }) {
            state.presence[i] = peer
        } else {
            state.presence.append(peer)
        }
    }

    private func markAbsent(_ clientId: String) {
        levelSubscribers.remove(clientId)
        if let i = state.presence.firstIndex(where: { $0.clientId == clientId }) { state.presence[i].online = false }
        fanOut(.presence(Presence(peers: state.presence)))
    }

    // MARK: Session registry (used by ClientSession)

    /// Registers an authenticated session, sends it `welcome`, and broadcasts presence.
    /// Returns the session it replaced (same clientId), which the caller must supersede.
    func admit(_ session: ClientSession, peer: Peer) -> ClientSession? {
        q.sync {
            let old = sessions[peer.clientId]
            sessions[peer.clientId] = session
            markPresent(peer)
            session.sendText(MessageCodec.encode(.welcome(makeWelcome(sessionId: session.sessionId, role: peer.role))))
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
            self.markAbsent(clientId)
        }
    }

    // MARK: Local observers (Host window)

    /// Registers an in-process peer and delivers its welcome first. `deliver` is called on the hub queue.
    public func addObserver(peer: Peer, deliver: @escaping (ServerMessage) -> Void) -> HubObserver {
        let o = HubObserver(peer: peer, deliver: deliver)
        q.async {
            self.observers[peer.clientId] = o
            self.markPresent(peer)
            o.deliver(.welcome(self.makeWelcome(sessionId: "local-" + peer.clientId, role: peer.role)))
            self.fanOut(.presence(Presence(peers: self.state.presence)))
        }
        return o
    }

    public func removeObserver(_ o: HubObserver) {
        q.async {
            guard self.observers[o.peer.clientId] === o else { return }
            self.observers[o.peer.clientId] = nil
            self.markAbsent(o.peer.clientId)
        }
    }
}
