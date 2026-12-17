// LANE C owns the body. Frozen surface: init(host:port:simulated:), PresentationService. STUB.
import Foundation

public final class ProPresenterService: PresentationService, @unchecked Sendable {
    public init(host: String, port: Int, simulated: Bool) {}
    public func start(hub: BrainHub) { hub.publish(pp: SampleData.pp) }
    public func stop() {}
    public func trigger(_ action: SlideAction) async throws {}
    public func setStageMessage(_ text: String, from: String?) async throws {}
    public func clearStageMessage() async throws {}
}
