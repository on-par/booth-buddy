// Brain internal contracts. FROZEN at contracts-v1 (coordinator-owned). Changes after the freeze are additive.
import Foundation
import BoothProtocol
import BoothSupport

/// Brain-internal flight event before it gets an id and timestamp.
public struct FlightDraft: Equatable, Sendable {
    public var kind: FlightKind
    public var source: FlightSource
    public var text: String
    public var author: String?
    public init(kind: FlightKind, source: FlightSource, text: String, author: String? = nil) {
        self.kind = kind; self.source = source; self.text = text; self.author = author
    }
}

/// Error with a user-facing message, returned in `ack.error`.
public struct ServiceError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The central state + fan-out point. Thread-safe: implementations hop to one serial queue.
public protocol BrainHub: AnyObject {
    func publish(mixer: MixerState)
    func publish(meters: [Double])
    func publish(pp: PPState)
    func publish(pco: PCOState)
    func publish(team: TeamState)
    func publish(atem: ATEMState)
    func publish(lighting: LightingState)
    func publish(link: LinkStatus)
    func publish(ptt: PTTState)
    func record(_ draft: FlightDraft)
    func alert(_ level: AlertLevel, _ text: String)
    func send(_ message: ServerMessage, to clientId: String)
    func sendBinary(_ data: Data, to clientId: String)
    func broadcast(_ message: ServerMessage)
}

// MARK: Mixer

public enum TalkbackGateError: Error, Equatable, Sendable {
    case consoleOffline
    case mainsRouted(String)
    case readbackFailed
}

/// Console side of the talkback double gate. Only TalkbackGuard may call open/close/forceMute.
public protocol TalkbackConsoleGate: AnyObject {
    /// Mute the strip, all its sends off, LR and mono assigns off, then read back. True only if mute confirmed.
    func forceMute() async -> Bool
    /// Throws consoleOffline, or mainsRouted(detail) if strip or any target bus is on LR/mono, or a query times out.
    func preflight(buses: [Int]) async throws
    /// Opens sends to `buses` (others off) and unmutes the strip, then reads back. Throws readbackFailed.
    func open(buses: [Int]) async throws
    /// Mutes the strip and all sends, reads back with retries. True if the mute was confirmed.
    func close() async -> Bool
    /// Last known strip on-state from console traffic (true = unmuted). nil if unknown.
    var isStripOpenCached: Bool? { get }
    /// Called (on any thread) when routing becomes unsafe while open.
    var onUnsafeChange: (() -> Void)? { get set }
}

public protocol MixerService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func setMute(channel: Int, muted: Bool) async throws
    func setFader(channel: Int, value: Double) async throws
    var isOnline: Bool { get }
    var gate: TalkbackConsoleGate { get }
}

/// Debug hooks of the simulated console (sim mode only).
public protocol SimConsoleDebug: AnyObject {
    func debugGet(_ address: String) -> Double?
    func debugSet(_ address: String, value: Double)
    var debugOffline: Bool { get set }
    var debugStuck: Bool { get set }
}

// MARK: Other integrations

public protocol PresentationService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func trigger(_ action: SlideAction) async throws
    func setStageMessage(_ text: String, from: String?) async throws
    func clearStageMessage() async throws
}

public protocol PlanService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func advance(_ direction: Direction) async throws
    func takeControl() async throws
}

public protocol SwitcherService: AnyObject {
    func start(hub: BrainHub)
    func stop()
}

public protocol LightingService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func trigger(cueId: String) async throws
    func next() async throws
}

// MARK: Audio

public protocol ListenInService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    /// Subscribes (mixId non-nil) or unsubscribes a client. Returns the listen.state to send to that client.
    func setListener(clientId: String, mixId: String?) -> ListenState
    func removeClient(_ clientId: String)
    var currentFormat: ListenState { get }
}

/// Brain audio side of the talkback double gate. Only TalkbackGuard may call setGate.
public protocol TalkbackAudioSink: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func setGate(open: Bool)
    func push(frame: AudioFrame)
    var isAvailable: Bool { get }
}

public struct TalkbackDebugStats: Codable, Equatable, Sendable {
    public var state: PTTPhase
    public var framesAccepted: Int
    public var framesDropped: Int
    public init(state: PTTPhase, framesAccepted: Int, framesDropped: Int) {
        self.state = state; self.framesAccepted = framesAccepted; self.framesDropped = framesDropped
    }
}

public protocol TalkbackService: AnyObject {
    func bootForceMute() async
    func begin(clientId: String, name: String, pressId: String, targetId: String)
    func heartbeat(clientId: String, pressId: String, seq: Int)
    func end(clientId: String, pressId: String)
    func audio(clientId: String, frame: AudioFrame)
    func clientDisconnected(_ clientId: String)
    func shutdown() async
    func debugStats() -> TalkbackDebugStats
    var currentState: PTTState { get }
}

// MARK: Comms

public protocol ChatService: AnyObject {
    func send(from: Peer, channelId: String, text: String, clientMsgId: String?) -> ChatMessage
    func history(channelId: String) -> [ChatMessage]
}

public protocol FlightService: AnyObject {
    func append(_ draft: FlightDraft) -> FlightEntry
    func today() -> [FlightEntry]
    func exportCSV() -> String
}

/// Everything ClientSession / DebugRoutes route to. Built by BrainRuntime.
public final class BrainServices {
    public let mixer: MixerService
    public let presentation: PresentationService
    public let plan: PlanService
    public let switcher: SwitcherService
    public let lighting: LightingService
    public let listen: ListenInService
    public let talkbackSink: TalkbackAudioSink
    public let talkback: TalkbackService
    public let chat: ChatService
    public let flight: FlightService
    /// Non-nil only when the mixer runs against the in-process X32 simulator.
    public let simConsole: SimConsoleDebug?

    public init(mixer: MixerService, presentation: PresentationService, plan: PlanService, switcher: SwitcherService,
                lighting: LightingService, listen: ListenInService, talkbackSink: TalkbackAudioSink,
                talkback: TalkbackService, chat: ChatService, flight: FlightService, simConsole: SimConsoleDebug?) {
        self.mixer = mixer; self.presentation = presentation; self.plan = plan; self.switcher = switcher
        self.lighting = lighting; self.listen = listen; self.talkbackSink = talkbackSink; self.talkback = talkback
        self.chat = chat; self.flight = flight; self.simConsole = simConsole
    }
}
