// Chat history: in-memory per channel plus a chat-YYYY-MM-DD.jsonl file. Routing to clients is the server's job.
import Foundation

public final class ChatStore: ChatService, @unchecked Sendable {
    private let lock = NSLock()
    private var file: JSONLFile
    private var day: String
    private var byChannel: [String: [ChatMessage]] = [:]
    private static let historyLimit = 50

    public init(directory: URL) {
        file = JSONLFile(directory: directory, prefix: "chat", category: "ChatStore")
        day = JSONLFile.dayKey()
        for m in file.load(ChatMessage.self, day: day) { byChannel[m.channelId, default: []].append(m) }
    }

    /// Channel id for a direct message between two clients (ids sorted so both sides agree).
    public static func dmChannelId(_ a: String, _ b: String) -> String {
        let (x, y) = a <= b ? (a, b) : (b, a)
        return "dm:\(x):\(y)"
    }

    public func send(from: Peer, channelId: String, text: String, clientMsgId: String?) -> ChatMessage {
        let msg = ChatMessage(id: UUID().uuidString, channelId: channelId, fromClientId: from.clientId, fromName: from.name,
                              text: text, ts: nowMs(), clientMsgId: clientMsgId)
        lock.lock(); defer { lock.unlock() }
        let today = JSONLFile.dayKey()
        if today != day { day = today; byChannel.removeAll() }
        byChannel[channelId, default: []].append(msg)
        file.append(msg, day: day)
        return msg
    }

    public func history(channelId: String) -> [ChatMessage] {
        lock.lock(); defer { lock.unlock() }
        return Array((byChannel[channelId] ?? []).suffix(Self.historyLimit))
    }
}
