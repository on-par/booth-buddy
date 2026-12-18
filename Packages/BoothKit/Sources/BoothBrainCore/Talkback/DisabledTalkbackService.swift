// Talkback turned off (opt-in: talkback.enabled false, or no talkback.strip). Stands in for TalkbackGuard so nothing
// ever reaches the console: no boot, reconnect or shutdown mute, no strip lock, no OSC write of any kind.
// Every press is refused with reason `disabled` and detail `talkback_disabled` (the router also acks
// code talkback_disabled). When talkback is on, TalkbackGuard runs exactly as before.
import Foundation
import BoothProtocol
import BoothSupport

public final class DisabledTalkbackService: TalkbackService, @unchecked Sendable {
    public static let reasonCode = AckCode.talkbackDisabled.rawValue

    private weak var hub: BrainHub?
    private let maxSeconds: Int
    private let lock = NSLock()
    private var denied = 0
    private let log = Log("TalkbackOff")

    public init(hub: BrainHub, maxSeconds: Int) {
        self.hub = hub
        self.maxSeconds = max(1, maxSeconds)
    }

    public var currentState: PTTState { PTTState(state: .idle, maxDurationSec: maxSeconds) }

    public func debugStats() -> TalkbackDebugStats {
        lock.lock(); defer { lock.unlock() }
        return TalkbackDebugStats(state: .idle, framesAccepted: 0, framesDropped: denied)
    }

    /// Nothing to mute: talkback is off, so no strip belongs to the Brain.
    public func bootForceMute() async {
        log.info("talkback off: no boot mute sent")
        hub?.publish(ptt: currentState)
    }

    public func begin(clientId: String, name: String, pressId: String, targetId: String) {
        lock.lock(); denied += 1; lock.unlock()
        log.info("deny press=\(pressId.prefix(8)) reason=\(Self.reasonCode)")
        hub?.send(.pttDenied(PTTDenied(pressId: pressId, reason: .disabled, detail: Self.reasonCode)), to: clientId)
    }

    public func heartbeat(clientId: String, pressId: String, seq: Int) {}
    public func end(clientId: String, pressId: String) {}
    public func clientDisconnected(_ clientId: String) {}
    public func operatorKill(by: String) {}

    public func audio(clientId: String, frame: AudioFrame) {
        lock.lock(); denied += 1; lock.unlock()
    }

    /// Nothing to mute at shutdown either.
    public func shutdown() async {
        log.info("talkback off: no shutdown mute sent")
    }
}
