// How a console window talks to a Host: in-process (LoopbackLink) or over WebSocket (RemoteLink).
// Both deliver exactly the ServerMessages a phone would get, and both send through CommandRouter.
import Foundation

public enum ConsoleLinkEvent {
    case connecting
    case welcome(Welcome)
    case message(ServerMessage)
    case disconnected(reason: String)
    case rejected(HelloRejectReason)
}

public protocol ConsoleLink: AnyObject {
    /// Called on the main queue.
    var onEvent: ((ConsoleLinkEvent) -> Void)? { get set }
    /// true for the Host's own window.
    var isLocalHost: Bool { get }
    /// This console's own peer id (to address and label direct messages).
    var clientId: String { get }
    /// Brain clock minus local clock, ms.
    var clockOffsetMs: Int64 { get }
    func start()
    func stop()
    /// Never queues: a send while disconnected is dropped (the store fails the command in the UI first).
    func send(_ message: ClientMessage, id: String?)
}
