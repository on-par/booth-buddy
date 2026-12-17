// Lane K. Push-to-talk state machine. Audio is sent only after the Brain confirms this press is open.
import Foundation
import BoothProtocol
import BoothSupport

public final class PTTController {
    /// Called on the main queue.
    public var onUIState: ((PTTUIState) -> Void)?
    /// Called on the main queue for local critical alerts (e.g. still open 1.5 s after release).
    public var onLocalAlert: ((String) -> Void)?
    public var myClientId: String = ""

    private let send: (ClientMessage) -> Void
    private let sendBinary: (Data) -> Void
    private let capture: TalkbackCapture
    private let log = Log("PTT")

    // All state below is main-queue confined.
    private var pressId: String?
    private var holding = false
    private var confirmedOpen = false
    private var heartbeatSeq = 0
    private var audioSeq: UInt32 = 0
    private var timer: DispatchSourceTimer?
    private var uiState: PTTUIState = .idle
    private var releasedPressId: String?
    private var brainStillOpenForRelease = false
    private var deniedToken = 0

    public init(send: @escaping (ClientMessage) -> Void, sendBinary: @escaping (Data) -> Void, capture: TalkbackCapture) {
        self.send = send
        self.sendBinary = sendBinary
        self.capture = capture
    }

    public func press(targetId: String) {
        onMain { [self] in
            guard !holding else { return }
            Haptics.light()
            let id = UUID().uuidString
            pressId = id
            releasedPressId = nil
            brainStillOpenForRelease = false
            holding = true
            confirmedOpen = false
            heartbeatSeq = 0
            audioSeq = 0
            deniedToken += 1
            set(.opening)
            send(.pttBegin(PTTBegin(pressId: id, targetId: targetId)))
            startHeartbeat(pressId: id)
            do {
                try capture.start { [weak self] payload in
                    DispatchQueue.main.async { self?.captured(payload, pressId: id) }
                }
            } catch {
                log.warn("capture start failed error=\(errorCode(error))")
                onLocalAlert?("Microphone unavailable for talkback")
                endLocal(sendEnd: true, ui: .closing)
            }
        }
    }

    public func release() {
        onMain { [self] in
            guard holding, let id = pressId else { return }
            // Assume the Brain is still open if it last confirmed open; a closing/idle state clears this.
            let wasOpen = confirmedOpen
            endLocal(sendEnd: true, ui: .closing)
            releasedPressId = id
            brainStillOpenForRelease = wasOpen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.releasedPressId == id, self.brainStillOpenForRelease else { return }
                self.log.warn("brain still open 1.5s after release")
                self.onLocalAlert?("Talkback may still be open — check the console")
            }
        }
    }

    public func handle(state: PTTState) {
        onMain { [self] in
            let mine = pressId != nil && state.pressId == pressId
            if holding {
                if mine && state.state == .open && state.confirmed && state.holderClientId == myClientId {
                    if !confirmedOpen {
                        confirmedOpen = true
                        Haptics.heavy()
                        set(.onAir)
                    }
                    return
                }
                let closedByBrain = (mine && [.idle, .closing, .fault].contains(state.state))
                    || (state.state == .idle && state.pressId == nil && confirmedOpen)
                if closedByBrain {
                    log.info("brain closed press reason=\(state.lastCloseReason?.rawValue ?? "none")")
                    endLocal(sendEnd: false, ui: .idle)
                    pressId = nil
                }
                return
            }
            // Not holding (released, denied or idle).
            if let rel = releasedPressId {
                if state.pressId == rel && state.state == .open {
                    brainStillOpenForRelease = true
                } else if state.state == .idle || state.pressId != rel {
                    brainStillOpenForRelease = false
                    releasedPressId = nil
                    if uiState == .closing { set(.idle) }
                }
            } else if uiState == .closing {
                set(.idle)
            }
        }
    }

    public func handleDenied(pressId deniedId: String, reason: PTTDenyReason) {
        onMain { [self] in
            guard deniedId == pressId else { return }
            Haptics.error()
            endLocal(sendEnd: false, ui: .denied(reason))
            pressId = nil
            releasedPressId = nil
            deniedToken += 1
            let token = deniedToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, self.deniedToken == token, case .denied = self.uiState else { return }
                self.set(.idle)
            }
        }
    }

    public func connectionLost() {
        onMain { [self] in
            endLocal(sendEnd: false, ui: .idle)
            pressId = nil
            releasedPressId = nil
            brainStillOpenForRelease = false
            deniedToken += 1
        }
    }

    // MARK: Internals (main queue)

    private func captured(_ payload: Data, pressId id: String) {
        guard holding, confirmedOpen, pressId == id else { return }
        let frame = AudioFrame(kind: .talkback, channels: 1, seq: audioSeq, sampleRate: AudioFrame.talkbackSampleRate, pcm: payload)
        audioSeq &+= 1
        sendBinary(frame.encoded())
    }

    private func startHeartbeat(pressId id: String) {
        stopTimer()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        t.setEventHandler { [weak self] in
            guard let self, self.holding, self.pressId == id else { return }
            self.heartbeatSeq += 1
            self.send(.pttHeartbeat(PTTHeartbeat(pressId: id, seq: self.heartbeatSeq)))
        }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// Stops heartbeat and capture. Optionally tells the Brain the press ended.
    private func endLocal(sendEnd: Bool, ui: PTTUIState) {
        let id = pressId
        holding = false
        confirmedOpen = false
        stopTimer()
        capture.stop()
        if sendEnd, let id { send(.pttEnd(PTTEnd(pressId: id))) }
        set(ui)
    }

    private func set(_ s: PTTUIState) {
        guard s != uiState else { return }
        uiState = s
        onUIState?(s)
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
