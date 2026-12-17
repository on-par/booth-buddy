// LANE B owns the body. Frozen surface: init(host:port:config:simulated:), MixerService. STUB.
import Foundation

public final class X32MixerService: MixerService, @unchecked Sendable {
    public let gate: TalkbackConsoleGate
    public var isOnline: Bool { true }
    public init(host: String, port: UInt16, config: BrainConfig, simulated: Bool) {
        gate = X32TalkbackGate(stripPrefix: config.talkback.stripPrefix)
    }
    public func start(hub: BrainHub) { hub.publish(mixer: SampleData.mixer) }
    public func stop() {}
    public func setMute(channel: Int, muted: Bool) async throws {}
    public func setFader(channel: Int, value: Double) async throws {}
}
