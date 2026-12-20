// Brain -> client messages. Fields added after v1 are additive and optional.
import Foundation

public struct Welcome: Codable, Equatable, Sendable {
    public var brainName: String
    public var sessionId: String
    public var serverTimeMs: Int64
    public var simMode: Bool
    public var snapshot: BoothSnapshot
    public var config: ClientConfig
    // Added after v1 (optional)
    /// Feature words the Host supports, e.g. "router", "strips", "devices", "ptt.kill".
    public var capabilities: [String]?
    public var hostId: String?
    /// Permission groups granted to this client's role.
    public var permissions: [String]?
    public init(brainName: String, sessionId: String, serverTimeMs: Int64, simMode: Bool, snapshot: BoothSnapshot,
                config: ClientConfig, capabilities: [String]? = nil, hostId: String? = nil, permissions: [String]? = nil) {
        self.brainName = brainName; self.sessionId = sessionId; self.serverTimeMs = serverTimeMs
        self.simMode = simMode; self.snapshot = snapshot; self.config = config
        self.capabilities = capabilities; self.hostId = hostId; self.permissions = permissions
    }
}

public enum HelloRejectReason: String, Codable, Equatable, Sendable {
    case badCode = "bad_code"
    case badVersion = "bad_version"
}

public struct HelloRejected: Codable, Equatable, Sendable {
    public var reason: HelloRejectReason
    public init(reason: HelloRejectReason) { self.reason = reason }
}

public struct Pong: Codable, Equatable, Sendable {
    public var n: Int
    public var serverTimeMs: Int64
    public init(n: Int, serverTimeMs: Int64) { self.n = n; self.serverTimeMs = serverTimeMs }
}

public struct Ack: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var error: String?
    /// Machine-readable reason (see AckCode). Optional.
    public var code: String?
    public init(id: String, ok: Bool, error: String? = nil, code: String? = nil) {
        self.id = id; self.ok = ok; self.error = error; self.code = code
    }
}

public struct Meters: Codable, Equatable, Sendable {
    /// Levels 0...1 aligned to mixer.channels.
    public var l: [Double]
    public init(l: [Double]) { self.l = l }
}

public struct Links: Codable, Equatable, Sendable {
    public var links: [LinkStatus]
    public init(links: [LinkStatus]) { self.links = links }
    /// Lenient: entries with an unknown link id are dropped.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        links = try c.decode(LossyArray<LinkStatus>.self, forKey: .links).elements
    }
}

public struct Presence: Codable, Equatable, Sendable {
    public var peers: [Peer]
    public init(peers: [Peer]) { self.peers = peers }
}

public struct PTTDenied: Codable, Equatable, Sendable {
    public var pressId: String
    public var reason: PTTDenyReason
    public var detail: String?
    public init(pressId: String, reason: PTTDenyReason, detail: String? = nil) {
        self.pressId = pressId; self.reason = reason; self.detail = detail
    }
}

public struct ChatHistory: Codable, Equatable, Sendable {
    public var channelId: String
    public var messages: [ChatMessage]
    public init(channelId: String, messages: [ChatMessage]) { self.channelId = channelId; self.messages = messages }
}

public struct FlightList: Codable, Equatable, Sendable {
    public var entries: [FlightEntry]
    public init(entries: [FlightEntry]) { self.entries = entries }
}

public struct FlightExportData: Codable, Equatable, Sendable {
    public var format: String
    public var filename: String
    public var text: String
    public init(format: String, filename: String, text: String) {
        self.format = format; self.filename = filename; self.text = text
    }
}

public struct Alert: Codable, Equatable, Sendable {
    public var level: AlertLevel
    public var text: String
    public init(level: AlertLevel, text: String) { self.level = level; self.text = text }
}

public enum ServerMessage: Equatable, Sendable {
    case welcome(Welcome)
    case helloRejected(HelloRejected)
    case pong(Pong)
    case ack(Ack)
    case mixerState(MixerState)
    case mixerMeters(Meters)
    case ppState(PPState)
    case pcoState(PCOState)
    case teamState(TeamState)
    case atemState(ATEMState)
    case lightingState(LightingState)
    case links(Links)
    case presence(Presence)
    case listenState(ListenState)
    case pttState(PTTState)
    case pttDenied(PTTDenied)
    case chatMessage(ChatMessage)
    case chatHistory(ChatHistory)
    case flightEntry(FlightEntry)
    case flightList(FlightList)
    case flightExportData(FlightExportData)
    case alert(Alert)
    // Added after v1
    case mixerStrips(MixerStrips)
    case mixerLevels(MixerLevels)
    case devicesState(DevicesState)
    case mixerProcessing(MixerProcessingList)
    case ppThumbnail(PPThumbnail)
    /// Unknown `t`. Receivers ignore it.
    case unknown(String)

    public var type: String {
        switch self {
        case .welcome: return "welcome"
        case .helloRejected: return "hello.rejected"
        case .pong: return "pong"
        case .ack: return "ack"
        case .mixerState: return "mixer.state"
        case .mixerMeters: return "mixer.meters"
        case .ppState: return "pp.state"
        case .pcoState: return "pco.state"
        case .teamState: return "team.state"
        case .atemState: return "atem.state"
        case .lightingState: return "lighting.state"
        case .links: return "links"
        case .presence: return "presence"
        case .listenState: return "listen.state"
        case .pttState: return "ptt.state"
        case .pttDenied: return "ptt.denied"
        case .chatMessage: return "chat.message"
        case .chatHistory: return "chat.history"
        case .flightEntry: return "flight.entry"
        case .flightList: return "flight.list"
        case .flightExportData: return "flight.exportData"
        case .alert: return "alert"
        case .mixerStrips: return "mixer.strips"
        case .mixerLevels: return "mixer.levels"
        case .devicesState: return "devices.state"
        case .mixerProcessing: return "mixer.processing"
        case .ppThumbnail: return "pp.thumbnail"
        case .unknown(let t): return t
        }
    }
}
