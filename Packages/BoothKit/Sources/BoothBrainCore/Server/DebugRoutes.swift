// LANE A owns the body. Frozen surface: init(port:hub:services:simMode:), start() throws, stop(). STUB.
import Foundation

public final class DebugRoutes: @unchecked Sendable {
    public init(port: UInt16, hub: Hub, services: BrainServices, simMode: Bool) {}
    public func start() throws {}
    public func stop() {}
}
