// LANE I owns the body. Frozen surface: init(directory:), ChatService. STUB.
import Foundation

public final class ChatStore: ChatService, @unchecked Sendable {
    public init(directory: URL) {}
    public func send(from: Peer, channelId: String, text: String, clientMsgId: String?) -> ChatMessage {
        ChatMessage(id: UUID().uuidString, channelId: channelId, fromClientId: from.clientId, fromName: from.name,
                    text: text, ts: nowMs(), clientMsgId: clientMsgId)
    }
    public func history(channelId: String) -> [ChatMessage] { [] }
}
