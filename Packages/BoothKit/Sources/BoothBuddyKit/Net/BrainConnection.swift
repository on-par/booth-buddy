// LANE J owns the body. BoothTransport.WSClient with hello, ping every 2 s, clock offset, reconnect backoff
// 0.5 s -> 5 s. Frozen surface below. STUB.
import Foundation
import Network
import BoothProtocol
import BoothTransport

public final class BrainConnection {
    public enum Event {
        case connecting
        case welcome(Welcome)
        case message(ServerMessage)
        case binary(Data)
        case rejected(HelloRejectReason)
        case disconnected(reason: String)
    }
    /// Called on the main queue.
    public var onEvent: ((Event) -> Void)?
    public private(set) var clockOffsetMs: Int64 = 0
    public init(hello: Hello) {}
    public func connect(endpoint: NWEndpoint) {}
    public func updateHello(_ hello: Hello) {}
    public func send(_ message: ClientMessage, id: String? = nil) {}
    public func sendBinary(_ data: Data) {}
    public func disconnect() {}
}
