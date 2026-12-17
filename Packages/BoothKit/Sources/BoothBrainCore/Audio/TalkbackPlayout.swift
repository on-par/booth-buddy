// LANE G owns the body. Frozen surface: init(deviceUID:outputChannel:), TalkbackAudioSink. STUB.
import Foundation

public final class TalkbackPlayout: TalkbackAudioSink, @unchecked Sendable {
    public init(deviceUID: String?, outputChannel: Int) {}
    public func start(hub: BrainHub) {}
    public func stop() {}
    public func setGate(open: Bool) {}
    public func push(frame: AudioFrame) {}
    public var isAvailable: Bool { true }
}
