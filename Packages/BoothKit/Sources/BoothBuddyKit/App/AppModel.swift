// The single source of truth for the iPhone UI.
// Screens read AppModel from the environment and never touch Net or Audio directly.
// UI state comes only from Brain messages: "on air" shows only on a confirmed ptt.state `open`.
import Foundation
import Observation
import BoothProtocol
import BoothSupport
import BoothTransport
import Network

public enum ConnectionState: Equatable, Sendable {
    case searching
    case connecting
    case connected(name: String)
    case needsPairing
    case offline(reason: String)

    public var isConnected: Bool { if case .connected = self { return true }; return false }
}

public enum PTTUIState: Equatable, Sendable {
    case idle
    case opening
    case onAir
    case closing
    case denied(PTTDenyReason)
}


public enum MicPermission: Equatable, Sendable { case undetermined, granted, denied }

/// A command the Brain refused with confirm_required. Confirming resends it with confirmed:true and a fresh atMs.
public struct PendingConfirm: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var actionTitle: String
    let message: ClientMessage
}

/// The five tabs shown once connected. Kept across brief disconnects.
public enum BoothTab: String, Hashable, CaseIterable, Sendable {
    case live, audio, room, booth, chat
}

/// The Audio tab's two surfaces. Persisted per phone.
public enum AudioSurface: String, Hashable, CaseIterable, Sendable {
    case quick, mixer
}

/// Refresh Names progress on the Audio tab.
public enum NamesRefreshState: Equatable, Sendable {
    case idle, refreshing, synced(Date), failed
}

/// One chip on the Live tab's LIVE STRIPS row.
public struct LiveStripItem: Equatable, Identifiable, Sendable {
    public var ref: StripRef
    public var name: String
    public var muted: Bool
    public var id: String { ref.id }
    public var isDCA: Bool { ref.kind == .dca }
}

public struct AppAlert: Equatable, Sendable, Identifiable {
    public var id: String
    public var level: AlertLevel
    public var text: String
    public var ts: Int64
    public init(id: String = UUID().uuidString, level: AlertLevel, text: String, ts: Int64 = nowMs()) {
        self.id = id; self.level = level; self.text = text; self.ts = ts
    }
}

@Observable
public final class AppModel {
    // MARK: Connection
    public var connection: ConnectionState = .searching
    public var discovered: [DiscoveredBrain] = []
    public var simMode = false
    /// serverTime - localTime, ms. Add to local time to get Brain time.
    public var clockOffsetMs: Int64 = 0
    /// Shown when the socket drops (e.g. "Disconnected — talkback auto-muted by Booth Brain").
    public var banner: String?

    // MARK: Booth state
    public var snapshot: BoothSnapshot
    public var meters: [Double] = []
    public var config: ClientConfig

    // MARK: Talkback
    public var ptt: PTTState = PTTState()
    public var pttUI: PTTUIState = .idle
    public var selectedTargetId: String = "band"

    // MARK: Listen-in
    public var listen: ListenState = ListenState()
    public var selectedMixId: String = "foh"
    public var listenDelayMs: Int?
    public var outputRouteOK = true
    public var outputRouteName = "iPhone"
    public var micPermission: MicPermission = .undetermined
    /// True only while Listen In plays on the iPhone speaker after the operator confirmed it.
    public var listeningOnSpeaker = false

    // MARK: Navigation
    public var selectedTab: BoothTab = .live

    // MARK: Console
    public var namesRefresh: NamesRefreshState = .idle

    // MARK: Banked mixer (Audio tab, Mixer surface). See AppModel+Mixer.swift.
    /// Quick or Mixer, persisted per phone across launches. Switching never touches solo, Listen In or talkback.
    public var audioSurface: AudioSurface = .quick {
        didSet { if oldValue != audioSurface { defaults.set(audioSurface.rawValue, forKey: Key.audioSurface) } }
    }
    public var mixerBank: MixerBank = .ch1
    /// Portrait page inside an 8-strip bank: 0 = strips 1-4, 1 = strips 5-8.
    public var mixerPage = 0
    /// mixer.levels (10 Hz) while the Mixer surface is on screen.
    public var levels = MixerLevels()
    /// No mixer.levels for more than 3 s: meters go dark.
    public var levelsStale = true
    /// Local mirror of the Brain's Main LR arm (15 s idle). nil = disarmed.
    public var mainArmedUntil: Date?
    /// Fader values shown instead of the board's while dragging and briefly after release (echo suppression).
    public var faderOverrides: [String: Double] = [:]
    /// The Audio tab is showing the landscape Mixer (it draws its own compact tab row and dock).
    public var audioLandscapeMixer = false
    /// Feature words from welcome. nil = a Brain that predates capabilities.
    public var capabilities: [String]?

    // MARK: Comms
    public var chats: [String: [ChatMessage]] = [:]
    public var unread: [String: Int] = [:]
    /// Unread messages across every channel (the Chat tab badge).
    public var unreadTotal: Int { unread.values.reduce(0, +) }
    public var flight: [FlightEntry] = []
    public var alerts: [AppAlert] = []
    public var me: Peer

    // MARK: Commands
    /// Permission groups from welcome. nil = a Brain that predates permissions.
    public var permissions: [String]?
    /// Set when the Brain asks for a confirm; the root view shows the dialog.
    public var pendingConfirm: PendingConfirm?
    /// Plain-words result of the last refused command. Clears itself after a few seconds.
    public var notice: String?

    /// True once a welcome has been received for the current Brain (keeps the UI up while reconnecting).
    var hasSession = false

    /// A boothbuddy://pair link opened from outside the app (Camera, Safari, Messages), waiting for the operator to
    /// confirm. A link never switches Brains on its own.
    public var pendingPairLink: PairingLink?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var conn: BrainConnection?
    @ObservationIgnored private var browser: BrainBrowser?
    @ObservationIgnored private var audio: AudioSessionController?
    @ObservationIgnored private var player: ListenPlayer?
    @ObservationIgnored private var pttCtl: PTTController?
    @ObservationIgnored private var autoConnectDone = false
    @ObservationIgnored private var currentEndpoint: NWEndpoint?
    @ObservationIgnored private var currentBrainKey: String?
    @ObservationIgnored private var pendingCodes: [String] = []
    @ObservationIgnored private var currentCode = "000000"
    @ObservationIgnored private var openChatId: String?
    @ObservationIgnored private var exportToken = 0
    @ObservationIgnored private var pendingExport: CheckedContinuation<URL?, Never>?
    @ObservationIgnored private var listenFormat: ListenState?
    @ObservationIgnored private var tickTimer: Timer?
    /// Commands sent with an id and not acked yet, by id.
    @ObservationIgnored private var inFlight: [String: ClientMessage] = [:]
    @ObservationIgnored private var noticeToken = 0
    /// Callbacks for commands whose screen shows the result itself (no generic notice), by command id.
    @ObservationIgnored private var ackHandlers: [String: (Ack) -> Void] = [:]
    @ObservationIgnored let log = Log("AppModel")
    @ObservationIgnored let defaults = UserDefaults.standard
    // Banked mixer bookkeeping (AppModel+Mixer.swift).
    @ObservationIgnored var levelsAtMono: Int64 = 0
    @ObservationIgnored var mixerVisible = false
    @ObservationIgnored var faderLastSend: [String: Int64] = [:]
    // Channel processing knob sends (AppModel+Processing.swift), keyed by strip|control|band.
    @ObservationIgnored var procLastSend: [String: Int64] = [:]
    @ObservationIgnored var procPending: [String: MixerSetProcessing] = [:]
    @ObservationIgnored var procScheduled: Set<String> = []
    /// The strip the channel sheet shows (re-sent to the Brain after a reconnect).
    @ObservationIgnored var inspectedStrip: String?
    @ObservationIgnored var faderPending: [String: Double] = [:]
    @ObservationIgnored var faderGeneration: [String: Int] = [:]
    @ObservationIgnored var faderRejected: Set<String> = []
    @ObservationIgnored var faderScheduled: Set<String> = []
    @ObservationIgnored var backgroundToken = 0

    enum Key {
        static let audioSurface = "bb.audioSurface"
        static let clientId = "bb.clientId"
        static let pairCode = "bb.pairCode"
        static let lastBrain = "bb.lastBrain"
        static let lastHost = "bb.lastManualHost"
        static let lastPort = "bb.lastManualPort"
    }

    /// - Parameter preview: true fills everything from SampleData and never touches the network or audio.
    public init(preview: Bool = false) {
        self.snapshot = SampleData.snapshot()
        self.config = SampleData.clientConfig
        self.me = Peer(clientId: "local", name: "Producer", role: "producer", online: true)
        if preview {
            snapshot.mixer.dcas = [MixerDCA(id: 1, name: "Band", muted: false, fader: 0.75),
                                   MixerDCA(id: 2, name: "Vocals", muted: false, fader: 0.75)]
            snapshot.mixer.solos = []
            connection = .connected(name: "Booth Mac")
            simMode = true
            hasSession = true
            meters = SampleData.mixer.channels.map { $0.muted ? 0 : 0.6 }
            chats = ["booth": SampleData.chat()]
            unread = ["booth": 2]
            flight = SampleData.flight()
            listen = ListenState(active: true, mixId: "foh")
            listenDelayMs = 300
        } else {
            self.me = Peer(clientId: AppModel.persistentClientId(defaults), name: "Producer", role: "producer", online: true)
            if let raw = defaults.string(forKey: Key.audioSurface), let s = AudioSurface(rawValue: raw) { audioSurface = s }
        }
    }

    private static func persistentClientId(_ d: UserDefaults) -> String {
        if let id = d.string(forKey: Key.clientId), !id.isEmpty { return id }
        let id = UUID().uuidString
        d.set(id, forKey: Key.clientId)
        return id
    }

    /// Starts discovery and auto-connect. Call once from the root view.
    public func start() {
        guard !started else { return }
        started = true
        setUpAudio()
        setUpConnection()

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t

        #if targetEnvironment(simulator)
        // Simulator test hook: `-bbHost 127.0.0.1` connects straight to a Brain on this Mac, skipping Bonjour.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-bbHost"), args.indices.contains(i + 1) {
            log.info("launch argument host override")
            connectManual(host: args[i + 1], port: WSParameters.defaultPort)
            return
        }
        #endif

        let b = BrainBrowser()
        b.onChange = { [weak self] list in
            guard let self else { return }
            self.discovered = list
            self.autoConnectIfPossible()
        }
        browser = b
        b.start()


        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.autoConnectFallback() }
    }

    // MARK: Setup

    private func setUpAudio() {
        let a = AudioSessionController()
        audio = a
        outputRouteOK = a.outputRouteOK
        outputRouteName = a.outputRouteName
        switch a.micPermissionGranted {
        case .some(true): micPermission = .granted
        case .some(false): micPermission = .denied
        case .none: micPermission = .undetermined
        }
        a.onRouteChange = { [weak self] in
            guard let self, let a = self.audio else { return }
            let wasOK = self.outputRouteOK
            self.outputRouteOK = a.outputRouteOK
            self.outputRouteName = a.outputRouteName
            if a.outputRouteOK, self.listeningOnSpeaker {
                // Headphones / IEMs came back: leave the speaker.
                self.listeningOnSpeaker = false
                a.setSpeakerOverride(false)
            } else if self.listen.active && !a.outputRouteOK && !self.listeningOnSpeaker {
                self.stopListening()
                if wasOK { self.showNotice("Headphones / IEMs disconnected. Listen In stopped.") }
            }
            self.pttRelease()
        }
        a.onInterruption = { [weak self] in self?.pttRelease() }

        player = ListenPlayer()
        let ctl = PTTController(
            send: { [weak self] msg in self?.conn?.send(msg) },
            sendBinary: { [weak self] data in self?.conn?.sendBinary(data) },
            capture: TalkbackCapture())
        ctl.myClientId = me.clientId
        ctl.onUIState = { [weak self] s in self?.pttUI = s }
        ctl.onLocalAlert = { [weak self] text in self?.appendAlert(AppAlert(level: .critical, text: text)) }
        pttCtl = ctl
    }

    private func setUpConnection() {
        let c = BrainConnection(hello: makeHello(currentCode))
        c.onEvent = { [weak self] event in self?.handle(event) }
        conn = c
    }

    private func makeHello(_ code: String) -> Hello {
        Hello(clientId: me.clientId, name: me.name, role: me.role, code: code)
    }

    // MARK: Connecting

    private func autoConnectIfPossible() {
        guard !autoConnectDone, !discovered.isEmpty else { return }
        let last = defaults.string(forKey: Key.lastBrain)
        if let last, let match = discovered.first(where: { $0.serviceName == last || $0.name == last }) {
            connect(to: match)
        } else if discovered.count == 1 {
            connect(to: discovered[0])
        }
    }

    private func autoConnectFallback() {
        guard !autoConnectDone else { return }
        #if targetEnvironment(simulator)
        log.info("no brain discovered, using loopback host=127.0.0.1")
        connectManual(host: "127.0.0.1", port: WSParameters.defaultPort)
        #else
        if let host = defaults.string(forKey: Key.lastHost), !host.isEmpty {
            let port = UInt16(clamping: defaults.integer(forKey: Key.lastPort))
            log.info("no brain discovered, retrying last manual host")
            connectManual(host: host, port: port == 0 ? WSParameters.defaultPort : port)
        }
        #endif
    }

    public func connect(to brain: DiscoveredBrain) {
        let endpoint: NWEndpoint
        if let service = brain.serviceName {
            endpoint = .service(name: service, type: WSParameters.bonjourType, domain: "local", interface: nil)
            defaults.set(service, forKey: Key.lastBrain)
        } else if let host = brain.host {
            let p = NWEndpoint.Port(rawValue: brain.port ?? WSParameters.defaultPort) ?? NWEndpoint.Port(integerLiteral: WSParameters.defaultPort)
            endpoint = .hostPort(host: NWEndpoint.Host(host), port: p)
        } else {
            log.warn("connect ignored: brain has no endpoint")
            return
        }
        beginConnect(endpoint: endpoint, key: brain.id)
    }

    public func connectManual(host: String, port: UInt16) {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return }
        let p = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: WSParameters.defaultPort)
        defaults.set(h, forKey: Key.lastHost)
        defaults.set(Int(port), forKey: Key.lastPort)
        beginConnect(endpoint: .hostPort(host: NWEndpoint.Host(h), port: p), key: "\(h):\(port)")
    }

    private func beginConnect(endpoint: NWEndpoint, key: String) {
        autoConnectDone = true
        if currentBrainKey != key { hasSession = false }
        currentBrainKey = key
        currentEndpoint = endpoint
        connection = .connecting
        var codes: [String] = []
        if let stored = defaults.string(forKey: Key.pairCode), !stored.isEmpty { codes.append(stored) }
        if !codes.contains("000000") { codes.append("000000") }
        currentCode = codes.removeFirst()
        pendingCodes = codes
        conn?.updateHello(makeHello(currentCode))
        conn?.connect(endpoint: endpoint)
    }

    /// boothbuddy://pair links opened from outside the app (system Camera, a tapped link). Only LAN hosts parse
    /// (PairingLink.isLANHost); the operator then confirms before the phone connects or switches Brains.
    @discardableResult
    public func handleOpenURL(_ url: URL) -> Bool {
        guard let link = PairingLink(url: url) else {
            log.info("open url ignored scheme=\(url.scheme ?? "none") reason=not_a_lan_pairing_link")
            return false
        }
        log.info("pairing link waiting for confirm port=\(link.port)")
        pendingPairLink = link
        return true
    }

    public func confirmPairLink() {
        guard let link = pendingPairLink else { return }
        pendingPairLink = nil
        connectPaired(link)
    }

    public func cancelPairLink() {
        if pendingPairLink != nil { log.info("pairing link cancelled") }
        pendingPairLink = nil
    }

    /// Connects to the host:port from a QR code and sends its code in hello first.
    public func connectPaired(_ link: PairingLink) {
        log.info("pairing link port=\(link.port)")
        defaults.set(link.code, forKey: Key.pairCode)
        connectManual(host: link.host, port: link.port)
    }

    public func submitPairingCode(_ code: String) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, let endpoint = currentEndpoint else { return }
        defaults.set(c, forKey: Key.pairCode)
        currentCode = c
        pendingCodes = []
        connection = .connecting
        conn?.updateHello(makeHello(c))
        conn?.connect(endpoint: endpoint)
    }

    // MARK: Event reduction

    private func handle(_ event: BrainConnection.Event) {
        switch event {
        case .connecting:
            if case .offline = connection { break }
            if case .needsPairing = connection { break }
            connection = .connecting
        case .welcome(let w):
            handleWelcome(w)
        case .message(let m):
            reduce(m)
        case .binary(let data):
            handleBinary(data)
        case .rejected(let reason):
            switch reason {
            case .badCode:
                if !pendingCodes.isEmpty, let endpoint = currentEndpoint {
                    currentCode = pendingCodes.removeFirst()
                    conn?.updateHello(makeHello(currentCode))
                    conn?.connect(endpoint: endpoint)
                } else {
                    hasSession = false
                    connection = .needsPairing
                }
            case .badVersion:
                hasSession = false
                connection = .offline(reason: "Booth Brain uses an incompatible version")
            }
        case .disconnected(let reason):
            handleDisconnect(reason: reason)
        }
    }

    private func handleWelcome(_ w: Welcome) {
        defaults.set(currentCode, forKey: Key.pairCode)
        hasSession = true
        banner = nil
        simMode = w.simMode
        snapshot = w.snapshot
        config = w.config
        meters = []
        ptt = w.snapshot.ptt
        permissions = w.permissions
        inFlight = [:]
        pendingConfirm = nil
        clockOffsetMs = conn?.clockOffsetMs ?? (w.serverTimeMs - nowMs())
        capabilities = w.capabilities
        connection = .connected(name: w.brainName)
        if selectedTargetId != "all", !config.talkTargets.contains(where: { $0.id == selectedTargetId }),
           let first = config.talkTargets.first { selectedTargetId = first.id }
        if !config.listenMixes.contains(where: { $0.id == selectedMixId }), let first = config.listenMixes.first {
            selectedMixId = first.id
        }
        // A new session has no listen subscription.
        listen = ListenState()
        listenFormat = nil
        listenDelayMs = nil
        pttCtl?.handle(state: w.snapshot.ptt)
        send(.chatHistory(ChatHistoryRequest(channelId: "booth")))
        send(.flightList)
        // A new session has no Main LR arm and no levels subscription.
        resetMixerSession()
        if mixerVisible { sendMixerSubscription() }
        resendInspect()
    }

    private func handleDisconnect(reason: String) {
        pttCtl?.connectionLost()
        stopListeningLocally()
        // No offline queue: nothing sent before the drop is resent or confirmed later.
        inFlight = [:]
        failAckHandlers("Disconnected")
        if namesRefresh == .refreshing { namesRefresh = .failed }
        pendingConfirm = nil
        resetMixerSession()
        if hasSession {
            banner = talkbackConfigured ? "Disconnected. Talkback auto-muted by Booth Brain" : "Disconnected. Reconnecting to Booth Brain"
            connection = .connecting
        } else if case .needsPairing = connection {
            // keep
        } else {
            connection = .offline(reason: "Can't reach Booth Brain (\(reason))")
        }
    }

    private func reduce(_ m: ServerMessage) {
        switch m {
        case .welcome, .helloRejected, .pong:
            break
        case .ack(let a):
            handleAck(a)
        case .mixerState(let s): snapshot.mixer = s
        case .mixerMeters(let s): meters = s.l
        case .ppState(let s): snapshot.pp = s
        case .pcoState(let s): snapshot.pco = s
        case .teamState(let s): snapshot.team = s
        case .atemState(let s): snapshot.atem = s
        case .lightingState(let s): snapshot.lighting = s
        case .links(let l): snapshot.links = l.links
        case .presence(let p): snapshot.presence = p.peers
        case .listenState(let s): handleListenState(s)
        case .pttState(let s):
            ptt = s
            snapshot.ptt = s
            pttCtl?.handle(state: s)
        case .pttDenied(let d):
            pttCtl?.handleDenied(pressId: d.pressId, reason: d.reason)
        case .chatMessage(let msg):
            var list = chats[msg.channelId] ?? []
            guard !list.contains(where: { $0.id == msg.id }) else { break }
            list.append(msg)
            chats[msg.channelId] = list
            if openChatId != msg.channelId && msg.fromClientId != me.clientId {
                unread[msg.channelId, default: 0] += 1
            }
        case .chatHistory(let h):
            chats[h.channelId] = h.messages
        case .flightEntry(let e):
            guard e.kind != .auto, !flight.contains(where: { $0.id == e.id }) else { break }
            flight.insert(e, at: 0)
            flight.sort { $0.ts > $1.ts }
        case .flightList(let l):
            flight = l.entries.filter { $0.kind != .auto }.sorted { $0.ts > $1.ts }
        case .flightExportData(let d):
            finishExport(d)
        case .alert(let a):
            appendAlert(AppAlert(level: a.level, text: a.text))
        case .devicesState(let d): snapshot.devices = d.devices
        case .mixerStrips(let s):
            // Names for every input and DCA (Customize Strips, Live chips) and the locked talkback strip.
            snapshot.strips = s.strips
        case .mixerProcessing(let l): snapshot.processing = l.strips
        case .ppThumbnail(let t): snapshot.ppThumbnail = t.jpeg == nil ? nil : t
        case .mixerLevels(let l):
            levels = l
            levelsAtMono = MonotonicClock.nowMs()
            if levelsStale { levelsStale = false }
        case .unknown(let t):
            log.debug("ignored message type=\(t)")
        }
    }

    // MARK: Acks

    private func handleAck(_ a: Ack) {
        let message = inFlight.removeValue(forKey: a.id)
        if let h = ackHandlers.removeValue(forKey: a.id) { h(a); return }
        if a.ok { return }   // includes "deduped"
        let type = message?.type ?? "unknown"
        log.info("command refused type=\(type) id=\(a.id.prefix(8)) code=\(a.code ?? "none")")
        let code = a.code.flatMap(AckCode.init(rawValue:))
        if code == .confirmRequired, let message {
            guard confirmed(message) != nil else {
                showNotice(a.error ?? "Confirm required")
                return
            }
            pendingConfirm = confirmPrompt(for: message, reason: a.error)
            return
        }
        showNotice(Self.plainText(code: code, type: type, error: a.error))
    }

    static func plainText(code: AckCode?, type: String, error: String?) -> String {
        switch code {
        case .notPermitted: return "Not allowed from this phone"
        case .staleState: return "Changed on the Brain, try again"
        case .staleCommand: return "Took too long to reach the Brain. Not sent, try again"
        case .notArmed:
            return type.hasPrefix("atem.") ? "Switcher control disarmed on the Brain" : "Not armed on the Brain"
        case .notController: return "You are not the PCO Live controller. Take control first"
        case .lockedTalkback: return "Talkback strip is controlled by Booth Brain"
        case .talkbackDisabled: return AppModel.talkbackSetupText
        case .unsupported: return "Not supported by this Booth Brain"
        case .talkbackActive: return "Talkback is open. Try again after it closes"
        default: return error ?? "Command failed"
        }
    }

    private func confirmPrompt(for message: ClientMessage, reason: String?) -> PendingConfirm {
        let id = UUID().uuidString
        switch message {
        case .pcoControl, .pcoTakeControl:
            return PendingConfirm(id: id, title: "\(reason ?? "Someone else controls PCO Live"). Take control?",
                                  actionTitle: "Take control", message: message)
        case .atemCut:
            return PendingConfirm(id: id, title: "Cut preview to program?", actionTitle: "Cut", message: message)
        default:
            return PendingConfirm(id: id, title: reason ?? "Confirm on Booth Brain?", actionTitle: "Confirm", message: message)
        }
    }

    /// The same command marked confirmed with a fresh Brain-clock atMs, or nil when it has no confirm field.
    private func confirmed(_ m: ClientMessage) -> ClientMessage? {
        let at = brainNowMs
        switch m {
        case .pcoControl(var c): c.confirmed = true; return .pcoControl(c)
        case .pcoTakeControl: return .pcoControl(PCOControl(action: .take, confirmed: true))
        case .atemCut(var c): c.confirmed = true; c.atMs = at; return .atemCut(c)
        case .atemAuto(var c): c.confirmed = true; c.atMs = at; return .atemAuto(c)
        case .atemSetProgram(var c): c.confirmed = true; c.atMs = at; return .atemSetProgram(c)
        case .atemMacro(var c): c.confirmed = true; c.atMs = at; return .atemMacro(c)
        case .atemStream(var c): c.confirmed = true; c.atMs = at; return .atemStream(c)
        case .atemRecord(var c): c.confirmed = true; c.atMs = at; return .atemRecord(c)
        case .mixerSetStrip(var c): c.confirmed = true; c.atMs = at; return .mixerSetStrip(c)
        default: return nil
        }
    }

    /// Takes the prompt itself: the dialog may clear `pendingConfirm` before its button action runs.
    public func confirmPending(_ p: PendingConfirm) {
        if pendingConfirm?.id == p.id { pendingConfirm = nil }
        guard isConnected, let m = confirmed(p.message) else {
            log.warn("confirm dropped type=\(p.message.type) connected=\(isConnected)")
            return
        }
        send(m)
    }

    public func cancelPending() { pendingConfirm = nil }

    func showNotice(_ text: String) {
        notice = text
        noticeToken += 1
        let token = noticeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.noticeToken == token else { return }
            self.notice = nil
        }
    }

    public func dismissNotice() { notice = nil }

    private func appendAlert(_ alert: AppAlert) {
        alerts.append(alert)
        if alerts.count > 10 { alerts.removeFirst(alerts.count - 10) }
    }

    private func finishExport(_ d: FlightExportData) {
        guard let cont = pendingExport else { return }
        pendingExport = nil
        let name = URL(fileURLWithPath: d.filename).lastPathComponent
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name.isEmpty ? "flight.csv" : name)
        do {
            try Data(d.text.utf8).write(to: url, options: .atomic)
            cont.resume(returning: url)
        } catch {
            log.warn("flight export write failed error=\(errorCode(error))")
            cont.resume(returning: nil)
        }
    }

    // MARK: Listen-in

    private func handleListenState(_ s: ListenState) {
        listen = s
        if s.active {
            // Headphones may have gone between the tap and the Brain's answer: never start on the speaker
            // unless the operator confirmed it.
            if !outputRouteOK && !listeningOnSpeaker {
                log.info("listen start stopped reason=no_headphones")
                stopListening()
                showNotice("Headphones / IEMs disconnected. Listen In stopped.")
                return
            }
            if listenFormat != s {
                listenFormat = s
                player?.start(format: s)
            }
        } else {
            listenFormat = nil
            player?.stop()
            listenDelayMs = nil
        }
    }

    private func handleBinary(_ data: Data) {
        guard listen.active, let frame = AudioFrame.decode(data) else { return }
        if frame.kind == .listen { player?.enqueue(frame) }
    }

    private func stopListeningLocally() {
        if listeningOnSpeaker {
            listeningOnSpeaker = false
            audio?.setSpeakerOverride(false)
        }
        player?.stop()
        listenFormat = nil
        listenDelayMs = nil
        if listen.active { listen.active = false }
    }

    private func stopListening() {
        if isConnected { send(.listenStop) }
        stopListeningLocally()
    }

    private func tick() {
        if let off = conn?.clockOffsetMs, off != clockOffsetMs, isConnected { clockOffsetMs = off }
        mixerTick()
        guard listen.active, let p = player else {
            if listenDelayMs != nil { listenDelayMs = nil }
            return
        }
        let d = p.bufferedMs + ((audio?.isBluetoothRoute ?? false) ? 180 : 0)
        if listenDelayMs != d { listenDelayMs = d }
    }

    // MARK: Derived helpers (stable; UI lanes may use freely)

    public var isConnected: Bool { connection.isConnected }
    public var brainName: String { if case .connected(let n) = connection { return n }; return "Booth Brain" }
    /// Brain-clock "now" in epoch ms.
    public var brainNowMs: Int64 { nowMs() + clockOffsetMs }
    public var currentItem: PlanItem? {
        guard let i = snapshot.pco.currentIndex, snapshot.pco.items.indices.contains(i) else { return nil }
        return snapshot.pco.items[i]
    }
    /// Seconds remaining for the current PCO item (negative = over), computed on the Brain clock.
    public func remainingSec(at brainNow: Int64? = nil) -> Int? {
        guard let item = currentItem, let start = snapshot.pco.liveStartMs else { return nil }
        let now = brainNow ?? brainNowMs
        return item.lengthSec - Int((now - start) / 1000)
    }
    public func level(for channel: Int) -> Double {
        guard let i = snapshot.mixer.channels.firstIndex(where: { $0.id == channel }), meters.indices.contains(i) else { return 0 }
        return meters[i]
    }
    public func link(_ id: LinkID) -> LinkStatus? { snapshot.links.first { $0.id == id } }
    public var selectedTarget: TalkTarget? {
        selectedTargetId == "all" ? TalkTarget(id: "all", name: "All", detail: "Every talk target")
            : config.talkTargets.first { $0.id == selectedTargetId }
    }
    public var selectedMix: ListenMix? { config.listenMixes.first { $0.id == selectedMixId } }
    public var onlinePeers: [Peer] { snapshot.presence.filter { $0.online && $0.clientId != me.clientId } }
    public static func dmChannel(_ a: String, _ b: String) -> String { "dm:" + [a, b].sorted().joined(separator: ":") }

    // MARK: Actions

    /// Permission group granted by the Brain. False on a Brain that sends no permissions.
    public func can(_ group: String) -> Bool { permissions?.contains(group) == true }

    /// Sends a command with an id so the Brain acks it. Dropped while disconnected (no offline queue).
    /// With `onAck` the caller shows the result itself (called on main; a 10 s timeout or a drop fails it).
    func send(_ message: ClientMessage, onAck: ((Ack) -> Void)? = nil) {
        guard isConnected else {
            log.debug("send dropped type=\(message.type) reason=disconnected")
            onAck?(Ack(id: "local", ok: false, error: "Not connected", code: "disconnected"))
            return
        }
        let id = UUID().uuidString
        if inFlight.count > 64 { inFlight.removeAll() }
        inFlight[id] = message
        if let onAck {
            ackHandlers[id] = onAck
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, let h = self.ackHandlers.removeValue(forKey: id) else { return }
                self.log.warn("ack timeout type=\(message.type) id=\(id.prefix(8))")
                h(Ack(id: id, ok: false, error: "No reply from Booth Brain", code: "timeout"))
            }
        }
        conn?.send(message, id: id)
    }

    /// Async form of send(_:onAck:) for screens that wait for the Brain (rename, Save strips).
    public func perform(_ message: ClientMessage) async -> Ack {
        await withCheckedContinuation { (c: CheckedContinuation<Ack, Never>) in
            DispatchQueue.main.async { self.send(message) { c.resume(returning: $0) } }
        }
    }

    private func failAckHandlers(_ why: String) {
        let all = ackHandlers
        ackHandlers.removeAll()
        for (id, h) in all { h(Ack(id: id, ok: false, error: why, code: "disconnected")) }
    }

    /// Feature word from welcome.capabilities.
    public func has(_ capability: String) -> Bool { capabilities?.contains(capability) == true }

    // MARK: Console: names, solo, Live strips

    /// Mixer link up (ok or degraded). Refresh Names and rename are disabled otherwise.
    public var mixerOnline: Bool {
        if let d = snapshot.devices?.first(where: { $0.id == "mixer" }) { return d.state == .ok || d.state == .degraded }
        guard let l = link(.mixer) else { return isConnected }
        return l.status == .connected || l.status == .sim
    }

    /// The locked talkback strip (read-only everywhere).
    public var talkbackStrip: MixerStrip? { snapshot.strips?.first { $0.locked == true && $0.kind != .main } }

    public var solos: [Int] { snapshot.mixer.solos ?? [] }
    public func isSoloed(channel: Int) -> Bool { X32Solo.index(.ch, channel).map(solos.contains) ?? false }

    /// A listen mix that carries the console's solo bus.
    public static func isSoloBus(_ m: ListenMix) -> Bool {
        m.id.lowercased().contains("solo") || m.name.lowercased().contains("solo")
    }
    public var hasSoloBus: Bool { config.listenMixes.contains(where: Self.isSoloBus) }

    /// Display name of a solo switch: the strip's console name when known.
    public func soloName(_ index: Int) -> String {
        if let (k, n) = X32Solo.strip(index) {
            if k == .ch, let c = snapshot.mixer.channels.first(where: { $0.id == n }) { return c.name }
            if let s = snapshot.strips?.first(where: { $0.kind == k && $0.index == n }) { return s.name }
        }
        return X32Solo.label(index)
    }

    /// Pull to refresh: same as refreshNames(), awaited.
    @MainActor
    public func refreshNamesNow() async {
        guard mixerOnline, isConnected, namesRefresh != .refreshing else { return }
        namesRefresh = .refreshing
        let a = await perform(.mixerRefreshNames)
        if !a.ok { log.info("names refresh failed code=\(a.code ?? "none")") }
        namesRefresh = a.ok ? .synced(Date()) : .failed
    }

    public func refreshNames() {
        guard mixerOnline, namesRefresh != .refreshing else { return }
        namesRefresh = .refreshing
        send(.mixerRefreshNames) { [weak self] a in
            guard let self else { return }
            if !a.ok { self.log.info("names refresh failed code=\(a.code ?? "none")") }
            self.namesRefresh = a.ok ? .synced(Date()) : .failed
        }
    }

    /// nil when the console confirmed the new name; otherwise plain words for the inline notice.
    public func rename(channel: Int, to name: String) async -> String? {
        let a = await perform(.mixerRename(MixerRename(channel: channel, name: name)))
        if a.ok { return nil }
        let code = a.code.flatMap(AckCode.init(rawValue:))
        if code == .readbackMismatch { return "\(a.error ?? "Console shows a different name"). Check the M32R." }
        if code == .talkbackActive { return "Talkback is open. Rename after it closes." }
        return Self.plainText(code: code, type: "mixer.rename", error: a.error)
    }

    public func toggleSolo(_ index: Int) {
        send(.mixerSetSolo(MixerSetSolo(index: index, on: !solos.contains(index))))
    }

    public func clearSolo() { send(.mixerClearSolo) }

    public func setStrip(_ ref: StripRef, muted: Bool) {
        send(.mixerSetStrip(SetStrip(kind: ref.stripKind, index: ref.index, muted: muted)))
    }

    /// Console name for an input or DCA, falling back to "Ch N" / "DCA N".
    public func stripName(_ ref: StripRef) -> String {
        switch ref.kind {
        case .ch:
            if let c = snapshot.mixer.channels.first(where: { $0.id == ref.index }) { return c.name }
        case .dca:
            if let d = snapshot.mixer.dcas?.first(where: { $0.id == ref.index }) { return d.name }
        }
        return snapshot.strips?.first { $0.kind == ref.stripKind && $0.index == ref.index }?.name ?? ref.label
    }

    private func stripMuted(_ ref: StripRef) -> Bool {
        switch ref.kind {
        case .ch:
            if let c = snapshot.mixer.channels.first(where: { $0.id == ref.index }) { return c.muted }
        case .dca:
            if let d = snapshot.mixer.dcas?.first(where: { $0.id == ref.index }) { return d.muted }
        }
        return snapshot.strips?.first { $0.kind == ref.stripKind && $0.index == ref.index }?.muted ?? true
    }

    /// Saved Live strips, or the configured mic channels before anyone customized them.
    public var liveStripRefs: [StripRef] {
        if let ids = snapshot.mixer.liveStrips, !ids.isEmpty { return ids.compactMap(StripRef.init) }
        return snapshot.mixer.channels.map { StripRef(kind: .ch, index: $0.id) }
    }

    public var liveStripItems: [LiveStripItem] {
        liveStripRefs.map { LiveStripItem(ref: $0, name: stripName($0), muted: stripMuted($0)) }
    }

    /// nil on success, else plain words.
    public func saveLiveStrips(_ refs: [StripRef]) async -> String? {
        let a = await perform(.mixerSetLiveStrips(MixerLiveStrips(strips: refs.map(\.id))))
        return a.ok ? nil : Self.plainText(code: a.code.flatMap(AckCode.init(rawValue:)), type: "mixer.setLiveStrips", error: a.error)
    }

    public func setPinned(cueId: String, pinned: Bool) {
        send(.lightingSetPinned(LightingSetPinned(cueId: cueId, pinned: pinned)))
    }

    public func toggleMute(channel: Int) {
        guard let ch = snapshot.mixer.channels.first(where: { $0.id == channel }) else { return }
        send(.mixerSetMute(SetMute(channel: channel, muted: !ch.muted)))
    }
    public func advancePCO() { advance(.next) }
    public func previousPCO() { advance(.previous) }
    private func advance(_ d: Direction) {
        let expect = snapshot.pco.currentItemId ?? currentItem?.id
        send(.pcoAdvance(PCOAdvance(direction: d, expectItemId: expect, atMs: brainNowMs)))
    }
    /// A Brain that sends controllerIsMe understands pco.control (and asks for a confirm when someone else controls).
    public func takePCOControl() {
        if snapshot.pco.controllerIsMe != nil {
            send(.pcoControl(PCOControl(action: .take)))
        } else {
            send(.pcoTakeControl)
        }
    }
    public func releasePCOControl() { send(.pcoControl(PCOControl(action: .release))) }
    public func triggerSlide(_ action: SlideAction) { send(.ppTrigger(PPTrigger(action: action))) }
    public func triggerSlide(index: Int) {
        send(.ppTriggerIndex(PPTriggerIndex(index: index, presentationUUID: snapshot.pp.presentationUUID)))
    }
    public func sendStageMessage(_ text: String) { send(.ppStageMessage(StageMessage(text: text))) }
    public func clearStageMessage() { send(.ppClearStageMessage) }
    public func triggerCue(_ id: String) { send(.lightingTrigger(LightingTrigger(cueId: id))) }
    public func nextCue() { send(.lightingNext) }
    public func previousCue() { send(.lightingPrevious) }
    public func timer(_ id: String, _ op: TimerOp) { send(.ppTimer(PPTimer(timerId: id, op: op))) }
    public func setPreview(_ input: Int) { send(.atemSetPreview(ATEMSetPreview(input: input))) }
    /// Sent only after the phone's own confirm dialog, so it carries confirmed:true.
    /// Confirmed cut. Pass the program/preview the operator saw when they asked, so a change while the
    /// confirm dialog was open is refused (stale_state) instead of cutting a different source on air.
    public func cut(expectProgram: Int?, expectPreview: Int?) {
        send(.atemCut(ATEMTransition(expectProgram: expectProgram, expectPreview: expectPreview,
                                     confirmed: true, atMs: brainNowMs)))
    }
    /// Ends someone else's talkback. Never needs a confirm; it only ever closes.
    public func killTalkback() { send(.pttKill) }
    /// Someone other than this phone holds talkback (opening or open).
    public var otherOnAir: Bool {
        (ptt.state == .open || ptt.state == .opening) && ptt.holderClientId != nil && ptt.holderClientId != me.clientId
    }

    /// Listen In needs headphones / IEMs unless the operator confirmed the iPhone speaker (`allowSpeaker`).
    public func setListen(_ on: Bool, allowSpeaker: Bool = false) {
        if on {
            guard outputRouteOK || allowSpeaker else {
                showNotice("Connect headphones / IEMs to listen in")
                return
            }
            do {
                try audio?.activate()
                let speaker = !outputRouteOK && allowSpeaker
                audio?.setSpeakerOverride(speaker)
                listeningOnSpeaker = speaker
            } catch {
                log.warn("audio activate failed error=\(errorCode(error))")
                appendAlert(AppAlert(level: .warn, text: "Could not start audio"))
                return
            }
            send(.listenStart(ListenStart(mixId: selectedMixId)))
        } else {
            send(.listenStop)
            stopListeningLocally()
        }
    }

    /// Switching mix while listening restarts listen-in on the new mix; otherwise it only selects it.
    public func selectMix(_ id: String) {
        selectedMixId = id
        if listen.active, outputRouteOK || listeningOnSpeaker { send(.listenStart(ListenStart(mixId: id))) }
    }

    public func selectTarget(_ id: String) { selectedTargetId = id }

    public func pttPress() {
        guard isConnected else { return }
        guard talkbackConfigured else {
            showTalkbackSetup()
            return
        }
        switch micPermission {
        case .granted:
            pttCtl?.press(targetId: selectedTargetId)
        case .undetermined:
            requestMicPermission()
        case .denied:
            Haptics.error()
            appendAlert(AppAlert(level: .warn, text: "Microphone access is off. Enable it in Settings to use talkback"))
        }
    }

    public func pttRelease() { pttCtl?.release() }

    public func requestMicPermission() {
        guard let a = audio else { return }
        a.requestMicPermission { [weak self] granted in
            DispatchQueue.main.async { self?.micPermission = granted ? .granted : .denied }
        }
    }

    public func sendChat(channelId: String, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        send(.chatSend(ChatSend(channelId: channelId, text: t, clientMsgId: UUID().uuidString)))
    }

    public func openChat(_ channelId: String) {
        unread[channelId] = 0
        openChatId = channelId
        send(.chatHistory(ChatHistoryRequest(channelId: channelId)))
    }

    /// Marks a chat as no longer open so new messages count as unread again.
    func closeChat(_ channelId: String) {
        if openChatId == channelId { openChatId = nil }
    }

    public func logFlight(kind: FlightLogKind, text: String) { send(.flightLog(FlightLog(kind: kind, text: text))) }

    public func exportFlight() async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            DispatchQueue.main.async { [self] in
                guard isConnected else { cont.resume(returning: nil); return }
                pendingExport?.resume(returning: nil)
                exportToken += 1
                let token = exportToken
                pendingExport = cont
                send(.flightExport(FlightExport(format: "csv")))
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.exportToken == token, let c = self.pendingExport else { return }
                    self.pendingExport = nil
                    self.log.warn("flight export timed out")
                    c.resume(returning: nil)
                }
            }
        }
    }

    public func dismissAlert(_ id: String) { alerts.removeAll { $0.id == id } }
    /// Called when the scene leaves .active (releases talkback).
    public func sceneBecameInactive() {
        openChatId = nil
        pttRelease()
        scheduleBackgroundDisarm()
    }

    /// Back in the foreground within the grace: an armed Main LR stays armed (its idle timer still runs).
    public func sceneBecameActive() {
        backgroundToken += 1
    }
}
