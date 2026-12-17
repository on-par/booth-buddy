// LANE E owns the body. Frozen surface: init(host:mode:), SwitcherService. STUB (offline tile).
import Foundation

public final class ATEMSwitcherService: SwitcherService, @unchecked Sendable {
    public init(host: String, mode: BrainConfig.ATEMMode) {}
    public func start(hub: BrainHub) { hub.publish(link: LinkStatus(id: .atem, status: .offline, detail: "ATEM offline")) }
    public func stop() {}
}
