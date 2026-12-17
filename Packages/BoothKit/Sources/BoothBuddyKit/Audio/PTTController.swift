// LANE K owns the body. Frozen surface below. STUB.
import Foundation
import BoothProtocol

public final class PTTController {
    /// Called on the main queue.
    public var onUIState: ((PTTUIState) -> Void)?
    /// Called on the main queue for local critical alerts (e.g. still open 1.5 s after release).
    public var onLocalAlert: ((String) -> Void)?
    public init(send: @escaping (ClientMessage) -> Void, sendBinary: @escaping (Data) -> Void, capture: TalkbackCapture) {}
    public var myClientId: String = ""
    public func press(targetId: String) {}
    public func release() {}
    public func handle(state: PTTState) {}
    public func handleDenied(pressId: String, reason: PTTDenyReason) {}
    public func connectionLost() {}
}
