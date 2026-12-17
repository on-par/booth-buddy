// LANE E owns the body. Frozen surface: init(), SwitcherService. STUB.
import Foundation

public final class SimSwitcherService: SwitcherService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) { hub.publish(atem: SampleData.atem()) }
    public func stop() {}
}
