// Wire protocol v1 domain models. Stable: later changes are additive and optional only.
import Foundation

public enum LinkID: String, Codable, Equatable, Sendable, CaseIterable {
    case mixer, propresenter, pco, atem, lighting, audio
}

public enum LinkState: String, Codable, Equatable, Sendable {
    case connected, connecting, offline, sim, disabled
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .offline) }
}

public struct LinkStatus: Codable, Equatable, Sendable {
    public var id: LinkID
    public var status: LinkState
    public var detail: String?
    public init(id: LinkID, status: LinkState, detail: String? = nil) {
        self.id = id; self.status = status; self.detail = detail
    }
}

public struct MixerChannel: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var role: String?
    public var muted: Bool
    public var fader: Double
    public init(id: Int, name: String, role: String? = nil, muted: Bool, fader: Double) {
        self.id = id; self.name = name; self.role = role; self.muted = muted; self.fader = fader
    }
}

public struct MixerState: Codable, Equatable, Sendable {
    public var channels: [MixerChannel]
    // Added after v1 (optional)
    /// DCAs 1-8 as read from the console (name, on, fader). nil on a Brain that predates them.
    public var dcas: [MixerDCA]?
    /// Ordered strip ids shown on the phone's Live tab ("ch/5", "dca/2"). nil = not customized (clients show channels).
    public var liveStrips: [String]?
    /// X32/M32 solo switch indices currently on (1-80, see X32Solo). nil = unknown / not read yet.
    public var solos: [Int]?
    public init(channels: [MixerChannel] = [], dcas: [MixerDCA]? = nil, liveStrips: [String]? = nil, solos: [Int]? = nil) {
        self.channels = channels; self.dcas = dcas; self.liveStrips = liveStrips; self.solos = solos
    }

    /// Lenient for the fields added after v1: a bad entry is dropped instead of failing the whole state.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        channels = try c.decode([MixerChannel].self, forKey: .channels)
        dcas = try c.decodeIfPresent(LossyArray<MixerDCA>.self, forKey: .dcas)?.elements
        liveStrips = try c.decodeIfPresent(LossyArray<String>.self, forKey: .liveStrips)?.elements
        solos = try c.decodeIfPresent(LossyArray<Int>.self, forKey: .solos)?.elements
    }
}

/// One DCA (1-8). Mute = DCA off.
public struct MixerDCA: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var muted: Bool
    public var fader: Double
    public init(id: Int, name: String, muted: Bool, fader: Double) {
        self.id = id; self.name = name; self.muted = muted; self.fader = fader
    }
}

public struct Slide: Codable, Equatable, Sendable {
    public var text: String
    public var notes: String
    public var uuid: String
    public init(text: String, notes: String = "", uuid: String) {
        self.text = text; self.notes = notes; self.uuid = uuid
    }
}

public struct PPState: Codable, Equatable, Sendable {
    public var presentationName: String?
    public var slideIndex: Int?
    public var slideCount: Int?
    public var current: Slide?
    public var next: Slide?
    public var stageMessage: String
    public var stageMessageFrom: String?
    // Added after v1 (optional)
    public var presentationUUID: String?
    public var slides: [PPSlide]?
    public var timers: [PPTimerState]?
    public init(presentationName: String? = nil, slideIndex: Int? = nil, slideCount: Int? = nil,
                current: Slide? = nil, next: Slide? = nil, stageMessage: String = "", stageMessageFrom: String? = nil,
                presentationUUID: String? = nil, slides: [PPSlide]? = nil, timers: [PPTimerState]? = nil) {
        self.presentationName = presentationName; self.slideIndex = slideIndex; self.slideCount = slideCount
        self.current = current; self.next = next; self.stageMessage = stageMessage; self.stageMessageFrom = stageMessageFrom
        self.presentationUUID = presentationUUID; self.slides = slides; self.timers = timers
    }
}

public enum PlanItemKind: String, Codable, Equatable, Sendable {
    case song, header, item, media
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .item) }
}
public enum PlanItemStatus: String, Codable, Equatable, Sendable {
    case done, current, upcoming
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .upcoming) }
}

public struct PlanItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var kind: PlanItemKind
    public var lengthSec: Int
    public var scheduledStartMs: Int64?
    public var detail: String?
    public var status: PlanItemStatus
    public init(id: String, title: String, kind: PlanItemKind, lengthSec: Int, scheduledStartMs: Int64? = nil,
                detail: String? = nil, status: PlanItemStatus) {
        self.id = id; self.title = title; self.kind = kind; self.lengthSec = lengthSec
        self.scheduledStartMs = scheduledStartMs; self.detail = detail; self.status = status
    }
}

public struct PCOState: Codable, Equatable, Sendable {
    public var serviceLabel: String
    public var items: [PlanItem]
    public var currentItemId: String?
    public var currentIndex: Int?
    public var liveStartMs: Int64?
    public var controllerName: String?
    public var canControl: Bool?
    // Added after v1 (optional)
    public var controllerIsMe: Bool?
    public var controllerId: String?
    public init(serviceLabel: String = "", items: [PlanItem] = [], currentItemId: String? = nil, currentIndex: Int? = nil,
                liveStartMs: Int64? = nil, controllerName: String? = nil, canControl: Bool? = nil,
                controllerIsMe: Bool? = nil, controllerId: String? = nil) {
        self.serviceLabel = serviceLabel; self.items = items; self.currentItemId = currentItemId
        self.currentIndex = currentIndex; self.liveStartMs = liveStartMs; self.controllerName = controllerName
        self.canControl = canControl; self.controllerIsMe = controllerIsMe; self.controllerId = controllerId
    }
}

public struct TeamMember: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var position: String
    public var status: String
    public init(id: String, name: String, position: String, status: String) {
        self.id = id; self.name = name; self.position = position; self.status = status
    }
}

public struct TeamState: Codable, Equatable, Sendable {
    public var members: [TeamMember]
    public init(members: [TeamMember] = []) { self.members = members }
}

public struct ATEMInput: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var shortName: String
    public var longName: String
    public init(id: Int, shortName: String, longName: String) {
        self.id = id; self.shortName = shortName; self.longName = longName
    }
}

public struct ATEMState: Codable, Equatable, Sendable {
    public var model: String?
    public var programInput: Int?
    public var previewInput: Int?
    public var inputs: [ATEMInput]
    public var streaming: Bool
    public var recording: Bool
    public var streamDurationSec: Int?
    public var recordDurationSec: Int?
    public var asOfMs: Int64
    // Added after v1 (optional)
    public var macros: [ATEMMacroInfo]?
    /// Free-form switcher state words, e.g. "idle", "connecting", "streaming", "stopping".
    public var streamState: String?
    public var recordState: String?
    public var controlArmed: Bool?
    public var inTransition: Bool?
    public init(model: String? = nil, programInput: Int? = nil, previewInput: Int? = nil, inputs: [ATEMInput] = [],
                streaming: Bool = false, recording: Bool = false, streamDurationSec: Int? = nil,
                recordDurationSec: Int? = nil, asOfMs: Int64 = 0, macros: [ATEMMacroInfo]? = nil,
                streamState: String? = nil, recordState: String? = nil, controlArmed: Bool? = nil, inTransition: Bool? = nil) {
        self.model = model; self.programInput = programInput; self.previewInput = previewInput; self.inputs = inputs
        self.streaming = streaming; self.recording = recording; self.streamDurationSec = streamDurationSec
        self.recordDurationSec = recordDurationSec; self.asOfMs = asOfMs; self.macros = macros
        self.streamState = streamState; self.recordState = recordState; self.controlArmed = controlArmed
        self.inTransition = inTransition
    }
}

public struct LightCue: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var subtitle: String?
    /// "osc" or "midi".
    public var transport: String?
    // Added after v1 (optional)
    /// Lightkey page the cue lives on. nil = no page (clients list such cues flat, A-Z).
    public var page: String?
    /// Starred as a favorite (shown in the phone's pinned strip). nil = false.
    public var isPinned: Bool?
    /// Clients ask before sending (e.g. Blackout). nil = false.
    public var confirmBeforeFire: Bool?
    public init(id: String, name: String, subtitle: String? = nil, transport: String? = nil, page: String? = nil,
                isPinned: Bool? = nil, confirmBeforeFire: Bool? = nil) {
        self.id = id; self.name = name; self.subtitle = subtitle; self.transport = transport
        self.page = page; self.isPinned = isPinned; self.confirmBeforeFire = confirmBeforeFire
    }
}

public struct LightObserved: Codable, Equatable, Sendable {
    public var text: String
    public var ts: Int64
    public init(text: String, ts: Int64) { self.text = text; self.ts = ts }
}

public struct LightingState: Codable, Equatable, Sendable {
    public var cues: [LightCue]
    public var lastCueId: String?
    public var lastSentMs: Int64?
    public var confirmed: Bool
    // Added after v1 (optional)
    /// "cue", "next" or "previous".
    public var lastAction: String?
    public var lastSentBy: String?
    /// Observe-only input (e.g. MIDI monitor). Never forwarded anywhere.
    public var observed: LightObserved?
    /// True when the Brain has a next / previous address configured (clients show those buttons only then).
    public var nextConfigured: Bool?
    public var previousConfigured: Bool?
    public init(cues: [LightCue] = [], lastCueId: String? = nil, lastSentMs: Int64? = nil, confirmed: Bool = false,
                lastAction: String? = nil, lastSentBy: String? = nil, observed: LightObserved? = nil,
                nextConfigured: Bool? = nil, previousConfigured: Bool? = nil) {
        self.cues = cues; self.lastCueId = lastCueId; self.lastSentMs = lastSentMs; self.confirmed = confirmed
        self.lastAction = lastAction; self.lastSentBy = lastSentBy; self.observed = observed
        self.nextConfigured = nextConfigured; self.previousConfigured = previousConfigured
    }
}

public struct Peer: Codable, Equatable, Sendable, Identifiable {
    public var clientId: String
    public var name: String
    public var role: String
    public var online: Bool
    public var id: String { clientId }
    public init(clientId: String, name: String, role: String, online: Bool) {
        self.clientId = clientId; self.name = name; self.role = role; self.online = online
    }
    private enum CodingKeys: String, CodingKey { case clientId, name, role, online }
}

public struct TalkTarget: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var detail: String?
    public init(id: String, name: String, detail: String? = nil) {
        self.id = id; self.name = name; self.detail = detail
    }
}

public struct ListenMix: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct ClientConfig: Codable, Equatable, Sendable {
    public var talkTargets: [TalkTarget]
    public var listenMixes: [ListenMix]
    public var pttMaxSec: Int
    public var hbIntervalMs: Int
    public var hbTimeoutMs: Int
    public var talkbackArmed: Bool
    // Added after v1 (optional)
    /// false = talkback is off on the Brain (opt-in, no strip set): phones show Hold to Talk as not set up.
    /// nil = a Brain that predates opt-in talkback (treat as on).
    public var talkbackEnabled: Bool?
    /// mixer.allowMain on the Brain. nil / false = Main LR is read-only everywhere.
    public var allowMain: Bool?
    /// Mute groups (1-6) that engage only after a 1 s hold on phones. nil = none.
    public var criticalMuteGroups: [Int]?
    public init(talkTargets: [TalkTarget] = [], listenMixes: [ListenMix] = [], pttMaxSec: Int = 30,
                hbIntervalMs: Int = 250, hbTimeoutMs: Int = 750, talkbackArmed: Bool = false,
                talkbackEnabled: Bool? = nil, allowMain: Bool? = nil, criticalMuteGroups: [Int]? = nil) {
        self.talkTargets = talkTargets; self.listenMixes = listenMixes; self.pttMaxSec = pttMaxSec
        self.hbIntervalMs = hbIntervalMs; self.hbTimeoutMs = hbTimeoutMs; self.talkbackArmed = talkbackArmed
        self.talkbackEnabled = talkbackEnabled; self.allowMain = allowMain; self.criticalMuteGroups = criticalMuteGroups
    }
}

public struct ListenState: Codable, Equatable, Sendable {
    public var active: Bool
    public var mixId: String?
    public var sampleRate: Int
    public var channels: Int
    public var frameMs: Int
    public init(active: Bool = false, mixId: String? = nil, sampleRate: Int = 48000, channels: Int = 2, frameMs: Int = 20) {
        self.active = active; self.mixId = mixId; self.sampleRate = sampleRate; self.channels = channels; self.frameMs = frameMs
    }
}

public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var channelId: String
    public var fromClientId: String
    public var fromName: String
    public var text: String
    public var ts: Int64
    public var clientMsgId: String?
    public init(id: String, channelId: String, fromClientId: String, fromName: String, text: String, ts: Int64,
                clientMsgId: String? = nil) {
        self.id = id; self.channelId = channelId; self.fromClientId = fromClientId; self.fromName = fromName
        self.text = text; self.ts = ts; self.clientMsgId = clientMsgId
    }
}

public enum FlightKind: String, Codable, Equatable, Sendable {
    case moment, issue, auto
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .auto) }
}
public enum FlightSource: String, Codable, Equatable, Sendable {
    case producer, mixer, propresenter, atem, pco, lighting, talkback, system
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .system) }
}

public struct FlightEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var ts: Int64
    public var kind: FlightKind
    public var source: FlightSource
    public var text: String
    public var author: String?
    public init(id: String, ts: Int64, kind: FlightKind, source: FlightSource, text: String, author: String? = nil) {
        self.id = id; self.ts = ts; self.kind = kind; self.source = source; self.text = text; self.author = author
    }
}

public struct BoothSnapshot: Codable, Equatable, Sendable {
    public var mixer: MixerState
    public var pp: PPState
    public var pco: PCOState
    public var team: TeamState
    public var atem: ATEMState
    public var lighting: LightingState
    public var links: [LinkStatus]
    public var presence: [Peer]
    public var ptt: PTTState
    // Added after v1 (optional)
    public var devices: [DeviceStatus]?
    public var strips: [MixerStrip]?
    public var processing: [MixerProcessing]?
    public var ppThumbnail: PPThumbnail?
    public init(mixer: MixerState = MixerState(), pp: PPState = PPState(), pco: PCOState = PCOState(),
                team: TeamState = TeamState(), atem: ATEMState = ATEMState(), lighting: LightingState = LightingState(),
                links: [LinkStatus] = [], presence: [Peer] = [], ptt: PTTState = PTTState(),
                devices: [DeviceStatus]? = nil, strips: [MixerStrip]? = nil, processing: [MixerProcessing]? = nil,
                ppThumbnail: PPThumbnail? = nil) {
        self.mixer = mixer; self.pp = pp; self.pco = pco; self.team = team; self.atem = atem
        self.lighting = lighting; self.links = links; self.presence = presence; self.ptt = ptt
        self.devices = devices; self.strips = strips; self.processing = processing; self.ppThumbnail = ppThumbnail
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mixer = try c.decode(MixerState.self, forKey: .mixer)
        pp = try c.decode(PPState.self, forKey: .pp)
        pco = try c.decode(PCOState.self, forKey: .pco)
        team = try c.decode(TeamState.self, forKey: .team)
        atem = try c.decode(ATEMState.self, forKey: .atem)
        lighting = try c.decode(LightingState.self, forKey: .lighting)
        links = try c.decode(LossyArray<LinkStatus>.self, forKey: .links).elements
        presence = try c.decode([Peer].self, forKey: .presence)
        ptt = try c.decode(PTTState.self, forKey: .ptt)
        devices = try c.decodeIfPresent(LossyArray<DeviceStatus>.self, forKey: .devices)?.elements
        strips = try c.decodeIfPresent(LossyArray<MixerStrip>.self, forKey: .strips)?.elements
        processing = try c.decodeIfPresent(LossyArray<MixerProcessing>.self, forKey: .processing)?.elements
        ppThumbnail = try? c.decodeIfPresent(PPThumbnail.self, forKey: .ppThumbnail)
    }
}

public enum AlertLevel: String, Codable, Equatable, Sendable { case info, warn, critical }

/// Current wall clock in Int64 epoch milliseconds (the wire time format).
public func nowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
