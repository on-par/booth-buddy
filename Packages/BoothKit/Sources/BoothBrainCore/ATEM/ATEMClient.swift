// ATEM UDP client: hello handshake, ACK of every reliable packet with an in-order receive buffer, silence
// watchdog, and a reliable-send layer (own packet ids, ACK tracking, bounded retransmit).
//
// Ported from Sofie atem-connection atemSocketChild.ts (MIT), see THIRD_PARTY_NOTICES.md. Constants match upstream.
// Differences: received packets are ACKed at once (upstream batches for 5 ms); the 20 ms tick replaces upstream's
// 10 ms retransmit timer. UNVERIFIED on hardware: the whole send path (no real switcher has received our packets yet),
// and whether a session needs client traffic besides ACKs to stay alive (upstream relies on ACKs, as we do).
import Foundation

final class ATEMClient: @unchecked Sendable {
    enum Link: Equatable { case connecting, established, lost }

    static let port: UInt16 = 9910
    static let silenceTimeout: TimeInterval = 5      // upstream CONNECTION_TIMEOUT
    static let helloRetry: TimeInterval = 1          // upstream CONNECTION_RETRY_INTERVAL
    static let inFlightTimeout: TimeInterval = 0.06  // upstream IN_FLIGHT_TIMEOUT
    static let maxRetries = 10                       // upstream MAX_PACKET_RETRIES
    static let maxOutOfOrder = 256                   // upstream MAX_OUT_OF_ORDER_PACKETS

    private struct Sent {
        let id: UInt16
        let bytes: [UInt8]
        var lastSent: TimeInterval
        var resent: Int
        let done: (Bool) -> Void
    }

    private let queue: DispatchQueue
    private let udp: UDPClient
    private let log = Log("ATEMClient")
    private var timer: DispatchSourceTimer?
    private var sessionId: UInt16 = 0
    private var lastRemoteId: UInt16 = 0
    private var established = false
    private var lastReceive: TimeInterval = 0
    private var lastProgress: TimeInterval = 0
    private var lastHello: TimeInterval = 0
    private var attemptStart: TimeInterval = 0
    private var reportedLost = false
    private var nextSendId: UInt16 = 1
    private var inFlight: [Sent] = []
    private var outOfOrder: [UInt16: [UInt8]] = [:]

    /// Invoked on `queue`.
    var onEvents: (([ATEMEvent]) -> Void)?
    var onLink: ((Link) -> Void)?

    init(host: String, queue: DispatchQueue) {
        self.queue = queue
        self.udp = UDPClient(host: host, port: ATEMClient.port, queue: queue)
        udp.onReceive = { [weak self] data in self?.handle(Array(data)) }
    }

    func start() {
        udp.start()
        queue.async { [self] in
            beginHandshake()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.02, repeating: 0.02)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            established = false
            failInFlight("stopped")
        }
        udp.stop()
    }

    /// Sends `commands` in one reliable packet. `done(true)` once the switcher ACKs it, `done(false)` if the link
    /// is down or the packet is never ACKed (the connection then restarts). Call on `queue`.
    func send(_ commands: [ATEMCommand], done: @escaping (Bool) -> Void) {
        guard established else {
            log.warn("atem send refused host=\(udp.host) reason=not_established")
            done(false)
            return
        }
        let id = nextSendId
        nextSendId = ATEMPacket.next(nextSendId)
        let bytes = ATEMPacket.reliable(session: sessionId, packetId: id, body: commands.flatMap(\.serialized))
        inFlight.append(Sent(id: id, bytes: bytes, lastSent: now(), resent: 0, done: done))
        udp.send(Data(bytes))
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func beginHandshake() {
        established = false
        sessionId = 0
        lastRemoteId = 0
        // A new session numbers its reliable packets from 1 again; a stale id would never be ACKed.
        nextSendId = 1
        outOfOrder = [:]
        failInFlight("handshake")
        attemptStart = now()
        lastReceive = attemptStart
        sendHello()
        onLink?(.connecting)
    }

    private func sendHello() {
        lastHello = now()
        udp.send(Data(ATEMPacket.hello))
    }

    private func failInFlight(_ reason: String) {
        guard !inFlight.isEmpty else { return }
        log.warn("atem in_flight dropped host=\(udp.host) count=\(inFlight.count) reason=\(reason)")
        let dropped = inFlight
        inFlight = []
        for s in dropped { s.done(false) }
    }

    private func restart(_ reason: String) {
        log.warn("atem restart host=\(udp.host) reason=\(reason)")
        beginHandshake()          // resets state, emits .connecting
        reportedLost = true
        onLink?(.lost)            // then show offline until the hello is answered
    }

    private func tick() {
        let t = now()
        if established {
            if t - lastReceive > ATEMClient.silenceTimeout { return restart("silence") }
            if !outOfOrder.isEmpty, t - lastProgress > ATEMClient.silenceTimeout { return restart("receive_gap") }
            checkRetransmit(t)
        } else {
            if t - lastHello >= ATEMClient.helloRetry { sendHello() }
            if t - attemptStart > ATEMClient.silenceTimeout, !reportedLost {
                log.warn("atem hello unanswered host=\(udp.host) seconds=\(Int(t - attemptStart))")
                reportedLost = true
                onLink?(.lost)
            }
        }
    }

    /// Upstream _checkForRetransmit: the oldest timed-out packet is resent with everything after it, at most
    /// maxRetries times; after that the connection restarts.
    private func checkRetransmit(_ t: TimeInterval) {
        guard let i = inFlight.firstIndex(where: { $0.lastSent + ATEMClient.inFlightTimeout < t }) else { return }
        guard inFlight[i].resent <= ATEMClient.maxRetries else {
            log.warn("atem packet timed out host=\(udp.host) id=\(inFlight[i].id)")
            return restart("ack_timeout")
        }
        resend(from: i, at: t)
    }

    private func resend(from i: Int, at t: TimeInterval) {
        for j in i..<inFlight.count {
            inFlight[j].resent += 1
            inFlight[j].lastSent = t
            udp.send(Data(inFlight[j].bytes))
        }
    }

    private func handle(_ b: [UInt8]) {
        guard let h = ATEMPacket.parse(b) else {
            log.debug("atem packet dropped reason=bad_header size=\(b.count)")
            return
        }
        lastReceive = now()
        if h.has(ATEMPacket.flagNewSession) {
            // Hello reply: adopt the session id, ACK its packet id.
            sessionId = h.sessionId
            lastRemoteId = h.remoteId
            outOfOrder = [:]
            established = true
            reportedLost = false
            lastProgress = lastReceive
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: h.remoteId)))
            onLink?(.established)
            return
        }
        guard established else { return }
        sessionId = h.sessionId   // upstream adopts the session id of every packet after the hello
        if h.has(ATEMPacket.flagAckReply) { acked(h.ackedId) }
        if h.has(ATEMPacket.flagRetransmitRequest) { retransmitRequested(h.retransmitFrom) }
        if h.has(ATEMPacket.flagAckRequest) { received(h.remoteId, body: Array(b[ATEMPacket.headerSize...])) }
    }

    private func acked(_ ackId: UInt16) {
        let done = inFlight.filter { ATEMPacket.covered($0.id, byAck: ackId) }
        guard !done.isEmpty else { return }
        inFlight.removeAll { ATEMPacket.covered($0.id, byAck: ackId) }
        for s in done { s.done(true) }
    }

    private func retransmitRequested(_ raw: UInt16) {
        let from = UInt16(Int(raw) % ATEMPacket.maxPacketId)
        guard let i = inFlight.firstIndex(where: { $0.id == from }) else {
            log.warn("atem retransmit unavailable host=\(udp.host) id=\(from)")
            return restart("retransmit_unavailable")
        }
        resend(from: i, at: now())
    }

    /// In-order delivery: the next id is delivered with any buffered successors; ids up to 256 ahead are buffered
    /// unACKed; duplicates are re-ACKed so the switcher stops resending.
    private func received(_ id: UInt16, body: [UInt8]) {
        let d = ATEMPacket.distance(from: lastRemoteId, to: id)
        if d == 1 {
            var bodies = [body]
            lastRemoteId = id
            while let nextBody = outOfOrder.removeValue(forKey: ATEMPacket.next(lastRemoteId)) {
                lastRemoteId = ATEMPacket.next(lastRemoteId)
                bodies.append(nextBody)
            }
            lastProgress = now()
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: lastRemoteId)))
            let events = bodies.flatMap { ATEMCommand.split($0).compactMap(ATEMEvent.decode) }
            if !events.isEmpty { onEvents?(events) }
        } else if d > 1 && d <= ATEMClient.maxOutOfOrder {
            log.debug("atem out_of_order buffered got=\(id) last=\(lastRemoteId)")
            outOfOrder[id] = body
        } else if ATEMPacket.covered(id, byAck: lastRemoteId) {
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: lastRemoteId)))
        } else {
            log.debug("atem packet ignored got=\(id) last=\(lastRemoteId)")
        }
    }
}
