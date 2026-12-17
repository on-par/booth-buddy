// LANE C owns the body. Frozen surface: init(config:host:port:simulated:), LightingService. STUB.
import Foundation

public final class OSCLightingService: LightingService, @unchecked Sendable {
    public init(config: BrainConfig.Lighting, host: String, port: UInt16, simulated: Bool) {}
    public func start(hub: BrainHub) { hub.publish(lighting: SampleData.lighting) }
    public func stop() {}
    public func trigger(cueId: String) async throws {}
    public func next() async throws {}
}
