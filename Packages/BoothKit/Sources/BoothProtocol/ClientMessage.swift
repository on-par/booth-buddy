// Client -> Brain messages. Fields added after v1 are additive and optional.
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
    /// The item the sender believes is current. A mismatch is refused with stale_state.
    public var expectItemId: String?
    /// Brain-clock send time.
    public var atMs: Int64?
    public init(direction: Direction, expectItemId: String? = nil, atMs: Int64? = nil) {
        self.direction = direction; self.expectItemId = expectItemId; self.atMs = atMs
    }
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
    // Added after v1
    case mixerSetStrip(SetStrip)
    case mixerSubscribe(MixerSubscribe)
    case ppTriggerIndex(PPTriggerIndex)
    case ppTimer(PPTimer)
    case atemSetPreview(ATEMSetPreview)
    case atemSetProgram(ATEMSetProgram)
    case atemCut(ATEMTransition)
    case atemAuto(ATEMTransition)
    case atemMacro(ATEMMacro)
    case atemStream(ATEMStream)
    case atemRecord(ATEMRecord)
    case lightingPrevious
    case pcoControl(PCOControl)
    case pttKill
    case mixerSetSolo(MixerSetSolo)
    case mixerClearSolo
    case mixerRefreshNames
    case mixerRename(MixerRename)
    case mixerSetLiveStrips(MixerLiveStrips)
    case lightingSetPinned(LightingSetPinned)
    case mixerArmMain(MixerArmMain)
    case mixerInspect(MixerInspect)
    case mixerSetProcessing(MixerSetProcessing)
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
        case .mixerSetStrip: return "mixer.setStrip"
        case .mixerSubscribe: return "mixer.subscribe"
        case .ppTriggerIndex: return "pp.triggerIndex"
        case .ppTimer: return "pp.timer"
        case .atemSetPreview: return "atem.setPreview"
        case .atemSetProgram: return "atem.setProgram"
        case .atemCut: return "atem.cut"
        case .atemAuto: return "atem.auto"
        case .atemMacro: return "atem.macro"
        case .atemStream: return "atem.stream"
        case .atemRecord: return "atem.record"
        case .lightingPrevious: return "lighting.previous"
        case .pcoControl: return "pco.control"
        case .pttKill: return "ptt.kill"
        case .mixerSetSolo: return "mixer.setSolo"
        case .mixerClearSolo: return "mixer.clearSolo"
        case .mixerRefreshNames: return "mixer.refreshNames"
        case .mixerRename: return "mixer.rename"
        case .mixerSetLiveStrips: return "mixer.setLiveStrips"
        case .lightingSetPinned: return "lighting.setPinned"
        case .mixerArmMain: return "mixer.armMain"
        case .mixerInspect: return "mixer.inspect"
        case .mixerSetProcessing: return "mixer.setProcessing"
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
