// LANE G owns the body. Frozen surface: init(config:simulated:), ListenInService. STUB.
import Foundation

public final class ListenInEngine: ListenInService, @unchecked Sendable {
    public init(config: BrainConfig.Listen, simulated: Bool) {}
    public func start(hub: BrainHub) {}
    public func stop() {}
    public func setListener(clientId: String, mixId: String?) -> ListenState { ListenState(active: false, mixId: nil) }
    public func removeClient(_ clientId: String) {}
    public var currentFormat: ListenState { ListenState() }
}
