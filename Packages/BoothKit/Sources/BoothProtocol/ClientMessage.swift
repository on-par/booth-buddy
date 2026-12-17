// Phone -> Brain messages. FROZEN at contracts-v1.
import Foundation

public struct Empty: Codable, Equatable, Sendable { public init() {} }

public struct Hello: Codable, Equatable, Sendable {
    public var clientId: String
    public var name: String
    public var role: String
    public var code: String
    public var protocolVersion: Int
    public init(clientId: String, name: String, role: String, code: String, protocolVersion: Int = 1) {
        self.clientId = clientId; self.name = name; self.role = role; self.code = code; self.protocolVersion = protocolVersion
    }
}

public struct Ping: Codable, Equatable, Sendable {
    public var n: Int
    public init(n: Int) { self.n = n }
}

public struct SetMute: Codable, Equatable, Sendable {
    public var channel: Int
    public var muted: Bool
    public init(channel: Int, muted: Bool) { self.channel = channel; self.muted = muted }
}

public struct SetFader: Codable, Equatable, Sendable {
    public var channel: Int
    public var fader: Double
    public init(channel: Int, fader: Double) { self.channel = channel; self.fader = fader }
}

public enum SlideAction: String, Codable, Equatable, Sendable { case next, previous }
public enum Direction: String, Codable, Equatable, Sendable { case next, previous }

public struct PPTrigger: Codable, Equatable, Sendable {
    public var action: SlideAction
    public init(action: SlideAction) { self.action = action }
}

public struct StageMessage: Codable, Equatable, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

public struct PCOAdvance: Codable, Equatable, Sendable {
    public var direction: Direction
    public init(direction: Direction) { self.direction = direction }
}

public struct LightingTrigger: Codable, Equatable, Sendable {
    public var cueId: String
    public init(cueId: String) { self.cueId = cueId }
}

public struct ListenStart: Codable, Equatable, Sendable {
    public var mixId: String
    public init(mixId: String) { self.mixId = mixId }
}

public struct PTTBegin: Codable, Equatable, Sendable {
    public var pressId: String
    public var targetId: String
    public init(pressId: String, targetId: String) { self.pressId = pressId; self.targetId = targetId }
}

public struct PTTHeartbeat: Codable, Equatable, Sendable {
    public var pressId: String
    public var seq: Int
    public init(pressId: String, seq: Int) { self.pressId = pressId; self.seq = seq }
}

public struct PTTEnd: Codable, Equatable, Sendable {
    public var pressId: String
    public init(pressId: String) { self.pressId = pressId }
}

public struct ChatSend: Codable, Equatable, Sendable {
    public var channelId: String
    public var text: String
    public var clientMsgId: String
    public init(channelId: String, text: String, clientMsgId: String) {
        self.channelId = channelId; self.text = text; self.clientMsgId = clientMsgId
    }
}

public struct ChatHistoryRequest: Codable, Equatable, Sendable {
    public var channelId: String
    public init(channelId: String) { self.channelId = channelId }
}

public enum FlightLogKind: String, Codable, Equatable, Sendable { case moment, issue }

public struct FlightLog: Codable, Equatable, Sendable {
    public var kind: FlightLogKind
    public var text: String
    public init(kind: FlightLogKind, text: String) { self.kind = kind; self.text = text }
}

public struct FlightExport: Codable, Equatable, Sendable {
    public var format: String
    public init(format: String = "csv") { self.format = format }
}

public enum ClientMessage: Equatable, Sendable {
    case hello(Hello)
    case ping(Ping)
    case mixerSetMute(SetMute)
    case mixerSetFader(SetFader)
    case ppTrigger(PPTrigger)
    case ppStageMessage(StageMessage)
    case ppClearStageMessage
    case pcoAdvance(PCOAdvance)
    case pcoTakeControl
    case lightingTrigger(LightingTrigger)
    case lightingNext
    case listenStart(ListenStart)
    case listenStop
    case pttBegin(PTTBegin)
    case pttHeartbeat(PTTHeartbeat)
    case pttEnd(PTTEnd)
    case chatSend(ChatSend)
    case chatHistory(ChatHistoryRequest)
    case flightLog(FlightLog)
    case flightList
    case flightExport(FlightExport)
    /// Unknown `t`. Receivers ignore it.
    case unknown(String)

    /// The wire `t` value.
    public var type: String {
        switch self {
        case .hello: return "hello"
        case .ping: return "ping"
        case .mixerSetMute: return "mixer.setMute"
        case .mixerSetFader: return "mixer.setFader"
        case .ppTrigger: return "pp.trigger"
        case .ppStageMessage: return "pp.stageMessage"
        case .ppClearStageMessage: return "pp.clearStageMessage"
        case .pcoAdvance: return "pco.advance"
        case .pcoTakeControl: return "pco.takeControl"
        case .lightingTrigger: return "lighting.trigger"
        case .lightingNext: return "lighting.next"
        case .listenStart: return "listen.start"
        case .listenStop: return "listen.stop"
        case .pttBegin: return "ptt.begin"
        case .pttHeartbeat: return "ptt.hb"
        case .pttEnd: return "ptt.end"
        case .chatSend: return "chat.send"
        case .chatHistory: return "chat.history"
        case .flightLog: return "flight.log"
        case .flightList: return "flight.list"
        case .flightExport: return "flight.export"
        case .unknown(let t): return t
        }
    }
}

/// A decoded phone message plus its optional command id (the Brain replies `ack` when `id` is set).
public struct ClientEnvelope: Equatable, Sendable {
    public var id: String?
    public var message: ClientMessage
    public init(id: String? = nil, message: ClientMessage) { self.id = id; self.message = message }
}
