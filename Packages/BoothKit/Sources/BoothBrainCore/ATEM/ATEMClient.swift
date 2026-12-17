// LANE E. Read-only ATEM UDP client: hello handshake, ACK of every reliable packet, silence watchdog.
// Sends ONLY the hello and ACK packets. No state-changing command is ever built or sent.
//
// Handshake/ACK logic ported from Sofie atem-connection (MIT), see THIRD_PARTY_NOTICES.md.
// UNVERIFIED: whether a real switcher also needs periodic client traffic besides ACKs to keep a session
// alive. Upstream relies on ACKs and a 5 s receive timeout, which is what this does. Out-of-order packets are
// not buffered (upstream buffers up to 256); we re-ACK the last in-order id and let the switcher retransmit.
import Foundation

final class ATEMClient: @unchecked Sendable {
    enum Link: Equatable { case connecting, established, lost }

    static let port: UInt16 = 9910
    static let silenceTimeout: TimeInterval = 5      // upstream CONNECTION_TIMEOUT
    static let helloRetry: TimeInterval = 1          // upstream CONNECTION_RETRY_INTERVAL

    private let queue: DispatchQueue
    private let udp: UDPClient
    private let log = Log("ATEMClient")
    private var timer: DispatchSourceTimer?
    private var sessionId: UInt16 = 0
    private var lastRemoteId: UInt16 = 0
    private var established = false
    private var lastReceive: TimeInterval = 0
    private var lastHello: TimeInterval = 0
    private var attemptStart: TimeInterval = 0
    private var reportedLost = false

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
            t.schedule(deadline: .now() + 0.5, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            established = false
        }
        udp.stop()
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func beginHandshake() {
        established = false
        sessionId = 0
        lastRemoteId = 0
        attemptStart = now()
        lastReceive = attemptStart
        sendHello()
        onLink?(.connecting)
    }

    private func sendHello() {
        lastHello = now()
        udp.send(Data(ATEMPacket.hello))
    }

    private func tick() {
        let t = now()
        if established {
            if t - lastReceive > ATEMClient.silenceTimeout {
                log.warn("atem silence timeout host=\(udp.host) action=reconnect")
                beginHandshake()          // resets state, emits .connecting
                reportedLost = true
                onLink?(.lost)            // then show offline until the hello is answered
            }
        } else {
            if t - lastHello >= ATEMClient.helloRetry { sendHello() }
            if t - attemptStart > ATEMClient.silenceTimeout, !reportedLost {
                log.warn("atem hello unanswered host=\(udp.host) seconds=\(Int(t - attemptStart))")
                reportedLost = true
                onLink?(.lost)
            }
        }
    }

    private func handle(_ b: [UInt8]) {
        guard let h = ATEMPacket.parse(b) else {
            log.debug("atem packet dropped reason=bad_header size=\(b.count)")
            return
        }
        lastReceive = now()
        if h.has(ATEMPacket.flagNewSession) {
            // Hello reply: adopt the session id the switcher assigned, ACK its packet id.
            sessionId = h.sessionId
            lastRemoteId = h.remoteId
            established = true
            reportedLost = false
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: h.remoteId)))
            onLink?(.established)
            return
        }
        guard established else { return }
        guard h.has(ATEMPacket.flagAckRequest) else { return }   // we send nothing reliable, so ignore other flags
        let expected = ATEMPacket.next(lastRemoteId)
        if h.remoteId == expected {
            lastRemoteId = h.remoteId
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: lastRemoteId)))
            let body = Array(b[ATEMPacket.headerSize...])
            let events = ATEMCommand.split(body).compactMap(ATEMEvent.decode)
            if !events.isEmpty { onEvents?(events) }
        } else {
            // Duplicate/retransmit or a gap: re-ACK what we have; the switcher retransmits what is missing.
            log.debug("atem out_of_order got=\(h.remoteId) expected=\(expected)")
            udp.send(Data(ATEMPacket.ack(session: sessionId, ackedId: lastRemoteId)))
        }
    }
}
