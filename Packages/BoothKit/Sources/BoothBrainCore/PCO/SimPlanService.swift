// LANE D owns the body. Frozen surface: init(), PlanService. STUB.
import Foundation

public final class SimPlanService: PlanService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) { hub.publish(pco: SampleData.pco()); hub.publish(team: SampleData.team) }
    public func stop() {}
    public func advance(_ direction: Direction) async throws {}
    public func takeControl() async throws {}
}
