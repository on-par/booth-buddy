// Brain internal contracts. Later additions are additive: every new service method
// has a default "unsupported" implementation below, so adapters compile untouched and each adapter overrides what it supports.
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
    /// Machine-readable ack code. nil = generic failure.
    public var code: AckCode?
    public init(_ message: String, code: AckCode? = nil) { self.message = message; self.code = code }
    public var errorDescription: String? { message }

    public static func unsupported(_ what: String) -> ServiceError { ServiceError("\(what) is not supported", code: .unsupported) }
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
    /// Rich device health (overrides the status derived from publish(link:) for that id).
    func publish(device: DeviceStatus)
    /// Full strip list (mixer.strips). Broadcast on change.
    func publish(strips: [MixerStrip])
    /// Bus/main/ch levels, 10 Hz, droppable, sent only to mixer.subscribe{levels:true} clients.
    func publish(levels: MixerLevels)
    /// Channel processing the Brain has read (mixer.processing). Broadcast on change.
    func publish(processing: [MixerProcessing])
    /// Live slide image (pp.thumbnail). Broadcast on change.
    func publish(ppThumbnail: PPThumbnail?)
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
    /// The adapter enforces X32WritePolicy (talkback strip, sends, LR/mono, routing are never reachable).
    func setStrip(_ command: SetStrip) async throws
    // Added after v1. Each write goes through X32WritePolicy's typed check and is read back.
    /// /-stat/solosw/NN (X32Solo index). Never the talkback strip's switch.
    func setSolo(index: Int, on: Bool) async throws
    func clearSolo() async throws
    /// Paced read of every input and DCA name. Returns how many answered; throws when none did.
    func refreshNames() async throws -> Int
    /// /ch/NN/config/name, 1-12 printable ASCII. Never the talkback strip. Throws readback_mismatch if the console differs.
    func rename(channel: Int, name: String) async throws
    /// Validated Live-tab strip ids (nil = default). Published in mixer.state.
    func setLiveStrips(_ ids: [String]?) throws
    /// Strips a client shows ("ch/9", "bus/12"): read first and on a short paced cycle. Empty clears it.
    func setFocus(clientId: String, strips: [String])
    /// A client disconnected: forget its focus.
    func clientGone(_ clientId: String)
    /// Trim, low cut or EQ of an input channel or aux input, through X32WritePolicy.checkProcessing.
    func setProcessing(_ command: MixerSetProcessing) async throws
    /// The strip whose processing a client shows ("ch/5"); nil clears it. Read now and re-read on a slow cycle.
    func inspect(clientId: String, strip: String?)
}

public extension MixerService {
    func setStrip(_ command: SetStrip) async throws { throw ServiceError.unsupported("mixer.setStrip") }
    func setSolo(index: Int, on: Bool) async throws { throw ServiceError.unsupported("mixer.setSolo") }
    func clearSolo() async throws { throw ServiceError.unsupported("mixer.clearSolo") }
    func refreshNames() async throws -> Int { throw ServiceError.unsupported("mixer.refreshNames") }
    func rename(channel: Int, name: String) async throws { throw ServiceError.unsupported("mixer.rename") }
    func setLiveStrips(_ ids: [String]?) throws { throw ServiceError.unsupported("mixer.setLiveStrips") }
    /// Adapters without focused polling read everything on their own schedule.
    func setFocus(clientId: String, strips: [String]) {}
    func clientGone(_ clientId: String) {}
    func setProcessing(_ command: MixerSetProcessing) async throws { throw ServiceError.unsupported("mixer.setProcessing") }
    func inspect(clientId: String, strip: String?) {}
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
    // Added after v1
    func trigger(index: Int, presentationUUID: String?) async throws
    func timer(id: String, op: TimerOp) async throws
}

public extension PresentationService {
    func trigger(index: Int, presentationUUID: String?) async throws { throw ServiceError.unsupported("pp.triggerIndex") }
    func timer(id: String, op: TimerOp) async throws { throw ServiceError.unsupported("pp.timer") }
}

public protocol PlanService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func advance(_ direction: Direction) async throws
    func takeControl() async throws
    // Added after v1
    /// Refuses with stale_state when `expectItemId` is set and is not the current item.
    func advance(_ direction: Direction, expectItemId: String?) async throws
    /// take only when not controller (confirm_required if someone else controls and !confirmed); release only when controller.
    func control(_ action: PCOControlAction, confirmed: Bool) async throws
}

public extension PlanService {
    func advance(_ direction: Direction, expectItemId: String?) async throws {
        guard expectItemId == nil else { throw ServiceError.unsupported("pco.advance expectItemId") }
        try await advance(direction)
    }
    /// Default: take = legacy takeControl(); release is unsupported until the adapter implements it.
    func control(_ action: PCOControlAction, confirmed: Bool) async throws {
        guard action == .take else { throw ServiceError.unsupported("pco.control release") }
        try await takeControl()
    }
}

public protocol SwitcherService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    // Services check every expect* against current state (stale_state) before writing.
    func setPreview(input: Int) async throws
    func setProgram(input: Int, expectProgram: Int?) async throws
    func cut(expectProgram: Int?, expectPreview: Int?) async throws
    func auto(expectProgram: Int?, expectPreview: Int?) async throws
    func runMacro(index: Int) async throws
    func setStreaming(_ on: Bool, expectStreaming: Bool) async throws
    func setRecording(_ on: Bool, expectRecording: Bool) async throws
}

public extension SwitcherService {
    func setPreview(input: Int) async throws { throw ServiceError.unsupported("atem.setPreview") }
    func setProgram(input: Int, expectProgram: Int?) async throws { throw ServiceError.unsupported("atem.setProgram") }
    func cut(expectProgram: Int?, expectPreview: Int?) async throws { throw ServiceError.unsupported("atem.cut") }
    func auto(expectProgram: Int?, expectPreview: Int?) async throws { throw ServiceError.unsupported("atem.auto") }
    func runMacro(index: Int) async throws { throw ServiceError.unsupported("atem.macro") }
    func setStreaming(_ on: Bool, expectStreaming: Bool) async throws { throw ServiceError.unsupported("atem.stream") }
    func setRecording(_ on: Bool, expectRecording: Bool) async throws { throw ServiceError.unsupported("atem.record") }
}

public protocol LightingService: AnyObject {
    func start(hub: BrainHub)
    func stop()
    func trigger(cueId: String) async throws
    func next() async throws
    // `by` is the actor name for lastSentBy. After next/previous the service never guesses the cue.
    func trigger(cueId: String, by: String) async throws
    func next(by: String) async throws
    func previous(by: String) async throws
    /// Stars / unstars a cue. Published in lighting.state; the caller persists it.
    func setPinned(cueId: String, pinned: Bool) throws
}

public extension LightingService {
    func setPinned(cueId: String, pinned: Bool) throws { throw ServiceError.unsupported("lighting.setPinned") }
    func trigger(cueId: String, by: String) async throws { try await trigger(cueId: cueId) }
    func next(by: String) async throws { try await next() }
    func previous(by: String) async throws { throw ServiceError.unsupported("lighting.previous") }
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
    /// Closes any open or opening press (reason operator_kill). Only ever closes.
    func operatorKill(by: String)
}

// MARK: Debug routes

/// Sim objects register their own loopback-only debug routes (only when that device runs in sim mode).
public protocol DebugRouteProvider: AnyObject {
    func registerDebugRoutes(_ server: MiniHTTPServer)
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

/// Everything CommandRouter / DebugRoutes route to. Built by BrainRuntime.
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
