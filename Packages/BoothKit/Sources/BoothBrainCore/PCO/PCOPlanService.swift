// LANE D owns the body. Frozen surface: init(config:secrets:), PlanService. STUB.
import Foundation

public final class PCOPlanService: PlanService, @unchecked Sendable {
    public init(config: BrainConfig.PCO, secrets: SecretStore) {}
    public func start(hub: BrainHub) {}
    public func stop() {}
    public func advance(_ direction: Direction) async throws { throw ServiceError("PCO not configured") }
    public func takeControl() async throws { throw ServiceError("PCO not configured") }
}
