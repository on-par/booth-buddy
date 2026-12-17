// LANE A owns the body. Frozen surface: init(port:brainName:hub:services:pairing:), start() throws, stop(). STUB.
import Foundation
import Network
import BoothTransport

public final class BrainServer: @unchecked Sendable {
    public init(port: UInt16, brainName: String, hub: Hub, services: BrainServices, pairing: Pairing) {}
    public func start() throws {}
    public func stop() {}
}
