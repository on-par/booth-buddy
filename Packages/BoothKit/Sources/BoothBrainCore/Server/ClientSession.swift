// One session per WebSocket connection. Before a successful hello everything except hello is ignored.
// Cleanup order on disconnect is safety-relevant: talkback.clientDisconnected FIRST, then listen, then presence.
import Foundation
import Network

public final class ClientSession: @unchecked Sendable {
    public let sessionId = UUID().uuidString
    /// Set once, during hello, before the session is registered with the hub.
    private(set) var peer: Peer?
    var clientId: String? { peer?.clientId }

    private static let idleLimitMs: Int64 = 5_000

    private let conn: NWConnection
    private let q: DispatchQueue
    private let hub: Hub
    private let services: BrainServices
    private let pairing: Pairing
    private let onClosed: (ClientSession) -> Void
    private let log = Log("Session")
    private let tag: String

    // q-confined
    private var authed = false
    private var badAttempts = 0
    private var lastRxMs = MonotonicClock.nowMs()
    private var idleTimer: DispatchSourceTimer?

    // lock-protected
    private let lock = NSLock()
    private var tornDown = false
    private var pending = 0

    init(connection: NWConnection, hub: Hub, services: BrainServices, pairing: Pairing,
         onClosed: @escaping (ClientSession) -> Void) {
        self.conn = connection; self.hub = hub; self.services = services; self.pairing = pairing; self.onClosed = onClosed
        self.tag = String(sessionId.prefix(8))
        self.q = DispatchQueue(label: "booth.session.\(tag)")
    }

    func start() {
        conn.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            self.log.debug("connection state session=\(self.tag) state=\(String(describing: st))")
            switch st {
            case .ready:
                self.receive()
            case .failed(let e):
                self.teardown("failed \(errorCode(e))")
            case .waiting(let e):
                self.teardown("waiting \(errorCode(e))")
            case .cancelled:
                self.teardown("cancelled")
            default: break
            }
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if MonotonicClock.nowMs() - self.lastRxMs > ClientSession.idleLimitMs { self.teardown("idle_timeout") }
        }
        idleTimer = t
        t.resume()
        conn.start(queue: q)
    }

    // MARK: Teardown

    /// Called by a newer session with the same clientId.
    func supersede() { teardown("superseded") }

    func close(reason: String) { teardown(reason) }

    private func teardown(_ reason: String) {
        lock.lock()
        if tornDown { lock.unlock(); return }
        tornDown = true
        lock.unlock()
        idleTimer?.cancel()
        conn.stateUpdateHandler = nil
        conn.cancel()
        if let peer {
            log.info("session closed session=\(tag) client=\(peer.clientId.prefix(8)) reason=\(reason)")
            services.talkback.clientDisconnected(peer.clientId)   // safety first
            services.listen.removeClient(peer.clientId)
            hub.unregister(self)
        } else {
            log.debug("unauthenticated session closed session=\(tag) reason=\(reason)")
        }
        onClosed(self)
    }

    // MARK: Sending (any thread)

    func sendText(_ data: Data, droppable: Bool = false, thenClose: Bool = false) {
        send(data, opcode: .text, droppable: droppable, thenClose: thenClose)
    }

    func sendBinary(_ data: Data) { send(data, opcode: .binary, droppable: true, thenClose: false) }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode, droppable: Bool, thenClose: Bool) {
        lock.lock()
        if tornDown || (droppable && pending > 100) { lock.unlock(); return }
        pending += 1
        lock.unlock()
        q.async { [self] in
            let meta = NWProtocolWebSocket.Metadata(opcode: opcode)
            let ctx = NWConnection.ContentContext(identifier: "ws", metadata: [meta])
            conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] err in
                guard let self else { return }
                self.lock.lock(); self.pending -= 1; self.lock.unlock()
                if let err { self.log.debug("send error session=\(self.tag) error=\(errorCode(err))") }
                if thenClose { self.teardown("closed_by_brain") }
            })
        }
    }

    private func send(_ message: ServerMessage) { sendText(MessageCodec.encode(message)) }

    private func ack(_ id: String?, _ error: Error? = nil, code: String? = nil) {
        guard let id else { return }
        let msg = error.map { ($0 as? ServiceError)?.message ?? errorCode($0) } ?? code
        send(.ack(Ack(id: id, ok: msg == nil, error: msg)))
    }

    // MARK: Receiving

    private func receive() {
        conn.receiveMessage { [weak self] data, ctx, _, error in
            guard let self else { return }
            if let error {
                self.teardown("receive_error \(errorCode(error))")
                return
            }
            self.lastRxMs = MonotonicClock.nowMs()
            if let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch meta.opcode {
                case .text: if let data { self.handleText(data) }
                case .binary: if let data { self.handleBinary(data) }
                case .close:
                    self.teardown("closed_by_peer")
                    return
                default: break
                }
            }
            self.receive()
        }
    }

    private func handleBinary(_ data: Data) {
        guard authed, let peer else { return }
        guard let frame = AudioFrame.decode(data) else {
            log.debug("bad audio frame session=\(tag) bytes=\(data.count)")
            return
        }
        if frame.kind == .talkback { services.talkback.audio(clientId: peer.clientId, frame: frame) }
    }

    private func handleText(_ data: Data) {
        let env: ClientEnvelope
        do { env = try MessageCodec.decodeClient(data) } catch {
            log.debug("bad message session=\(tag) error=\(errorCode(error))")
            return
        }
        if !authed {
            if case .hello(let h) = env.message { handleHello(h) } else {
                log.debug("ignored pre-hello message session=\(tag) type=\(env.message.type)")
            }
            return
        }
        guard let peer else { return }
        route(env, peer: peer)
    }

    private func handleHello(_ h: Hello) {
        guard h.protocolVersion == boothProtocolVersion else {
            log.info("hello rejected session=\(tag) reason=bad_version v=\(h.protocolVersion)")
            send(.helloRejected(HelloRejected(reason: .badVersion)))
            return
        }
        guard !h.clientId.isEmpty, pairing.verify(h.code) else {
            badAttempts += 1
            log.info("hello rejected session=\(tag) reason=bad_code attempts=\(badAttempts)")
            sendText(MessageCodec.encode(.helloRejected(HelloRejected(reason: .badCode))),
                     thenClose: badAttempts >= Pairing.maxAttemptsPerConnection)
            return
        }
        let name = h.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Peer(clientId: h.clientId, name: name.isEmpty ? "Guest" : name, role: h.role, online: true)
        peer = p
        authed = true
        let old = hub.admit(self, peer: p)
        old?.supersede()
        log.info("paired session=\(tag) client=\(p.clientId.prefix(8)) role=\(p.role)")
    }

    // MARK: Routing

    /// Runs a service call off the session queue and acks the command when it has an id.
    private func run(_ id: String?, _ label: String, _ op: @escaping () async throws -> Void) {
        Task { [weak self] in
            do {
                try await op()
                self?.ack(id)
            } catch {
                self?.log.warn("command failed op=\(label) error=\(errorCode(error))")
                self?.ack(id, error)
            }
        }
    }

    private func route(_ env: ClientEnvelope, peer: Peer) {
        let id = env.id
        switch env.message {
        case .hello:
            break
        case .ping(let p):
            send(.pong(Pong(n: p.n, serverTimeMs: nowMs())))
        case .mixerSetMute(let m):
            run(id, "mixer.setMute") { try await self.services.mixer.setMute(channel: m.channel, muted: m.muted) }
        case .mixerSetFader(let m):
            run(id, "mixer.setFader") { try await self.services.mixer.setFader(channel: m.channel, value: m.fader) }
        case .ppTrigger(let m):
            run(id, "pp.trigger") { try await self.services.presentation.trigger(m.action) }
        case .ppStageMessage(let m):
            run(id, "pp.stageMessage") { try await self.services.presentation.setStageMessage(m.text, from: peer.name) }
        case .ppClearStageMessage:
            run(id, "pp.clearStageMessage") { try await self.services.presentation.clearStageMessage() }
        case .pcoAdvance(let m):
            run(id, "pco.advance") { try await self.services.plan.advance(m.direction) }
        case .pcoTakeControl:
            run(id, "pco.takeControl") { try await self.services.plan.takeControl() }
        case .lightingTrigger(let m):
            run(id, "lighting.trigger") { try await self.services.lighting.trigger(cueId: m.cueId) }
        case .lightingNext:
            run(id, "lighting.next") { try await self.services.lighting.next() }
        case .listenStart(let m):
            send(.listenState(services.listen.setListener(clientId: peer.clientId, mixId: m.mixId)))
            ack(id)
        case .listenStop:
            send(.listenState(services.listen.setListener(clientId: peer.clientId, mixId: nil)))
            ack(id)
        case .pttBegin(let m):
            services.talkback.begin(clientId: peer.clientId, name: peer.name, pressId: m.pressId, targetId: m.targetId)
            ack(id)
        case .pttHeartbeat(let m):
            services.talkback.heartbeat(clientId: peer.clientId, pressId: m.pressId, seq: m.seq)
            ack(id)
        case .pttEnd(let m):
            services.talkback.end(clientId: peer.clientId, pressId: m.pressId)
            ack(id)
        case .chatSend(let m):
            let msg = services.chat.send(from: peer, channelId: m.channelId, text: m.text, clientMsgId: m.clientMsgId)
            deliverChat(msg)
            ack(id)
        case .chatHistory(let m):
            let messages = canRead(channel: m.channelId, clientId: peer.clientId) ? services.chat.history(channelId: m.channelId) : []
            send(.chatHistory(ChatHistory(channelId: m.channelId, messages: messages)))
            ack(id)
        case .flightLog(let m):
            let kind: FlightKind = m.kind == .issue ? .issue : .moment
            hub.record(FlightDraft(kind: kind, source: .producer, text: m.text, author: peer.name))
            ack(id)
        case .flightList:
            send(.flightList(FlightList(entries: services.flight.today())))
            ack(id)
        case .flightExport:
            let day = ClientSession.dayFormatter.string(from: Date())
            send(.flightExportData(FlightExportData(format: "csv", filename: "flight-\(day).csv", text: services.flight.exportCSV())))
            ack(id)
        case .unknown(let t):
            log.debug("unknown message session=\(tag) type=\(t)")
            ack(id, code: "unknown_type")
        }
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "dm:<clientA>:<clientB>" is private to those two clients.
    private static func dmParticipants(_ channelId: String) -> [String]? {
        guard channelId.hasPrefix("dm:") else { return nil }
        let parts = channelId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return [] }
        return [parts[1], parts[2]]
    }

    private func canRead(channel: String, clientId: String) -> Bool {
        guard let who = ClientSession.dmParticipants(channel) else { return true }
        return who.contains(clientId)
    }

    private func deliverChat(_ msg: ChatMessage) {
        if let who = ClientSession.dmParticipants(msg.channelId) {
            for c in Set(who) { hub.send(.chatMessage(msg), to: c) }
        } else {
            hub.broadcast(.chatMessage(msg))
        }
    }
}
