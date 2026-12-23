// Brain configuration: ~/Library/Application Support/BoothBrain/config.json (outside the repo).
// Every key is optional when decoding; missing keys take the defaults below. Keys added after v1 are additive.
import Foundation
import BoothProtocol
import BoothSupport

extension KeyedDecodingContainer {
    func v<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        do { return try decodeIfPresent(T.self, forKey: key) ?? fallback } catch {
            Log("BrainConfig").warn("config key invalid key=\(key.stringValue) using default")
            return fallback
        }
    }
}

public struct BrainConfig: Codable, Equatable, Sendable {
    public struct Sim: Codable, Equatable, Sendable {
        public var mixer = true, propresenter = true, pco = true, atem = true, lighting = true, audio = true
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            mixer = c.v(.mixer, true); propresenter = c.v(.propresenter, true); pco = c.v(.pco, true)
            atem = c.v(.atem, true); lighting = c.v(.lighting, true); audio = c.v(.audio, true)
        }
        public static let allOff: Sim = {
            var s = Sim(); s.mixer = false; s.propresenter = false; s.pco = false; s.atem = false; s.lighting = false; s.audio = false
            return s
        }()
        public var anyReal: Bool { !(mixer && propresenter && pco && atem && lighting && audio) }
    }

    public struct MixerChannelConfig: Codable, Equatable, Sendable {
        public var ch: Int
        public var role: String?
        public init(ch: Int, role: String? = nil) { self.ch = ch; self.role = role }
    }

    public struct Mixer: Codable, Equatable, Sendable {
        public var host = "192.0.2.10"
        public var port = 10023
        public var channels: [MixerChannelConfig] = [
            .init(ch: 1, role: "Lapel"), .init(ch: 3, role: "Vocal"), .init(ch: 5, role: "Keys"), .init(ch: 7),
            .init(ch: 9, role: "Guitar"), .init(ch: 11, role: "DI"), .init(ch: 13, role: "Drums"), .init(ch: 15, role: "Media"),
        ]
        /// sim | live | off. nil = derived from `sim.mixer`.
        public var mode: DeviceMode?
        /// Main LR / mono writes ship disarmed.
        public var allowMain = false
        // Added after v1 (optional)
        /// Ordered Live-tab strips ("ch/5", "dca/2"), edited from the phone or console. nil = the configured channels.
        public var liveStrips: [String]?
        /// Mute groups (1-6) that phones engage only with a 1 s hold. Release stays a single tap. Default none.
        public var criticalMuteGroups: [Int] = []
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Mixer()
            host = c.v(.host, z.host); port = c.v(.port, z.port); channels = c.v(.channels, z.channels)
            mode = c.v(.mode, nil as DeviceMode?); allowMain = c.v(.allowMain, z.allowMain)
            liveStrips = c.v(.liveStrips, nil as [String]?)
            criticalMuteGroups = c.v(.criticalMuteGroups, z.criticalMuteGroups)
        }

        /// criticalMuteGroups limited to 1-6, sorted, no duplicates.
        public var validCriticalMuteGroups: [Int] { Array(Set(criticalMuteGroups.filter { (1...6).contains($0) })).sorted() }
    }

    public struct TalkTargetConfig: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var detail: String?
        public var buses: [Int]
        public init(id: String, name: String, detail: String? = nil, buses: [Int]) {
            self.id = id; self.name = name; self.detail = detail; self.buses = buses
        }
    }

    public struct Talkback: Codable, Equatable, Sendable {
        /// Opt-in. false = no talkback at all: no strip is locked or force-muted and every press is refused
        /// (talkback_disabled). nil (unset) = on with a simulated console, off with a real one (see BrainConfig.talkbackEnabled).
        public var enabled: Bool?
        /// Strip prefix without leading slash, e.g. "ch/32" or "auxin/07". nil (unset) = "ch/32" with a simulated
        /// console, unconfigured with a real one. Empty = unconfigured.
        public var strip: String?
        /// Real-console talkback ships disarmed. Sim mixer is always treated as armed.
        public var armed = false
        public var maxSeconds = 30
        public var heartbeatTimeoutMs = 750
        public var targets: [TalkTargetConfig] = [
            .init(id: "band", name: "Band IEM", detail: "6 musicians", buses: [1, 2, 3, 4, 5, 6]),
            .init(id: "pastor", name: "Pastor", detail: "Pastor Dan IEM", buses: [7]),
            .init(id: "booth", name: "Booth", detail: "Booth wedge", buses: [8]),
        ]
        public var outputDeviceUID: String?
        /// 1-based output channel on the output device.
        public var outputChannel = 1
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Talkback()
            enabled = c.v(.enabled, nil as Bool?); strip = c.v(.strip, nil as String?); armed = c.v(.armed, z.armed)
            maxSeconds = c.v(.maxSeconds, z.maxSeconds); heartbeatTimeoutMs = c.v(.heartbeatTimeoutMs, z.heartbeatTimeoutMs)
            targets = c.v(.targets, z.targets); outputDeviceUID = c.v(.outputDeviceUID, z.outputDeviceUID)
            outputChannel = c.v(.outputChannel, z.outputChannel)
        }
        /// "/ch/32" style OSC prefix of the configured strip ("/" when unset or empty).
        public var stripPrefix: String { "/" + (strip ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
    }

    public struct ListenMixConfig: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        /// 1-based input channel indices on the capture device.
        public var left: Int
        public var right: Int
        public init(id: String, name: String, left: Int, right: Int) {
            self.id = id; self.name = name; self.left = left; self.right = right
        }
    }

    public struct Listen: Codable, Equatable, Sendable {
        public var inputDeviceUID: String?
        public var mixes: [ListenMixConfig] = [
            .init(id: "foh", name: "FOH", left: 1, right: 2),
            .init(id: "broadcast", name: "Broadcast", left: 3, right: 4),
            .init(id: "band", name: "Band IEM", left: 5, right: 6),
        ]
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Listen()
            inputDeviceUID = c.v(.inputDeviceUID, z.inputDeviceUID); mixes = c.v(.mixes, z.mixes)
        }
    }

    public struct ProPresenter: Codable, Equatable, Sendable {
        public var host = "192.0.2.20"
        public var port = 50001
        public var mode: DeviceMode?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = ProPresenter()
            host = c.v(.host, z.host); port = c.v(.port, z.port); mode = c.v(.mode, nil as DeviceMode?)
        }
    }

    public struct PCO: Codable, Equatable, Sendable {
        public var serviceTypeId: String?
        public var planId: String?
        public var mode: DeviceMode?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            serviceTypeId = c.v(.serviceTypeId, nil as String?); planId = c.v(.planId, nil as String?)
            mode = c.v(.mode, nil as DeviceMode?)
        }
    }

    public enum ATEMMode: String, Codable, Equatable, Sendable { case native, sim, off, bridge }

    public struct ATEM: Codable, Equatable, Sendable {
        public var host = "192.0.2.30"
        public var mode: ATEMMode = .native
        /// Live switcher writes ship disarmed. The simulator is always armed.
        public var controlArmed = false
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = ATEM()
            host = c.v(.host, z.host); mode = c.v(.mode, z.mode); controlArmed = c.v(.controlArmed, z.controlArmed)
        }
    }

    public struct LightCueConfig: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var subtitle: String?
        /// Raw OSC address override. Empty = built from the preset (`page` + `cue`).
        public var address: String
        public var args: [Double]?
        // Added after v1 (optional)
        /// Lightkey page and cue name for the preset address /live/{page}/cue/{cue}/activate.
        public var page: String?
        public var cue: String?
        /// "osc" (default) or "midi". Exactly one transport per cue.
        public var transport: String?
        public var midiChannel: Int?
        public var midiNote: Int?
        /// Allows a MIDI note inside the ProPresenter-reserved ranges.
        public var shareWithProPresenter: Bool?
        /// Starred on a phone (lighting.setPinned). nil = not pinned.
        public var pinned: Bool?
        /// Clients confirm before sending. nil = derived from the name (e.g. "Blackout").
        public var confirmBeforeFire: Bool?
        public init(id: String, name: String, subtitle: String? = nil, address: String, args: [Double]? = nil,
                    page: String? = nil, cue: String? = nil, transport: String? = nil, midiChannel: Int? = nil,
                    midiNote: Int? = nil, shareWithProPresenter: Bool? = nil, pinned: Bool? = nil,
                    confirmBeforeFire: Bool? = nil) {
            self.id = id; self.name = name; self.subtitle = subtitle; self.address = address; self.args = args
            self.page = page; self.cue = cue; self.transport = transport; self.midiChannel = midiChannel
            self.midiNote = midiNote; self.shareWithProPresenter = shareWithProPresenter
            self.pinned = pinned; self.confirmBeforeFire = confirmBeforeFire
        }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
            subtitle = c.v(.subtitle, nil as String?); address = c.v(.address, ""); args = c.v(.args, nil as [Double]?)
            page = c.v(.page, nil as String?); cue = c.v(.cue, nil as String?); transport = c.v(.transport, nil as String?)
            midiChannel = c.v(.midiChannel, nil as Int?); midiNote = c.v(.midiNote, nil as Int?)
            shareWithProPresenter = c.v(.shareWithProPresenter, nil as Bool?)
            pinned = c.v(.pinned, nil as Bool?); confirmBeforeFire = c.v(.confirmBeforeFire, nil as Bool?)
        }
    }

    /// Optional send-only CoreMIDI output for lighting cues. Off by default; never automated.
    public struct LightingMIDI: Codable, Equatable, Sendable {
        public var enabled = false
        /// Display name of the ONE destination endpoint.
        public var destination: String?
        /// 1-16. Default 16 so ProPresenter's MIDI cues keep their channels.
        public var channel = 16
        /// Channels / notes ProPresenter uses. A cue there is refused (midi_collision) unless shareWithProPresenter.
        public var reservedChannels: [Int] = []
        public var reservedNotes: [Int] = []
        /// Optional observe-only input. Never forwarded.
        public var monitorSource: String?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = LightingMIDI()
            enabled = c.v(.enabled, z.enabled); destination = c.v(.destination, nil as String?)
            channel = c.v(.channel, z.channel); reservedChannels = c.v(.reservedChannels, z.reservedChannels)
            reservedNotes = c.v(.reservedNotes, z.reservedNotes); monitorSource = c.v(.monitorSource, nil as String?)
        }
    }

    public struct Lighting: Codable, Equatable, Sendable {
        public var host = "192.0.2.40"
        public var port = 21600
        public var cues: [LightCueConfig] = [
            .init(id: "walkin", name: "Walk-in", subtitle: "House half", address: "/live/Main/cue/Walk-in/activate"),
            .init(id: "worship", name: "Worship", subtitle: "Warm wash", address: "/live/Main/cue/Worship/activate"),
            .init(id: "sermon", name: "Sermon", subtitle: "Pulpit special", address: "/live/Main/cue/Sermon/activate"),
            .init(id: "response", name: "Response", subtitle: "Low blue", address: "/live/Main/cue/Response/activate"),
            .init(id: "dismissal", name: "Dismissal", subtitle: "House full", address: "/live/Main/cue/Dismissal/activate"),
        ]
        /// Unset by default: Lightkey's next/previous addresses must be confirmed on site.
        public var nextAddress: String?
        public var previousAddress: String?
        public var mode: DeviceMode?
        /// "lightkey" (address /live/{page}/cue/{cue}/activate) or "raw" (cue.address only).
        public var preset = "lightkey"
        /// Default Lightkey page for preset cues.
        public var page = "Main"
        public var midi = LightingMIDI()
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Lighting()
            host = c.v(.host, z.host); port = c.v(.port, z.port); cues = c.v(.cues, z.cues)
            nextAddress = c.v(.nextAddress, z.nextAddress); previousAddress = c.v(.previousAddress, z.previousAddress)
            mode = c.v(.mode, nil as DeviceMode?); preset = c.v(.preset, z.preset); page = c.v(.page, z.page)
            midi = c.v(.midi, z.midi)
        }
    }

    /// Read-only MCP server for an AI app on this Mac. Loopback only, off by default.
    public struct MCP: Codable, Equatable, Sendable {
        public var enabled = false
        /// Screen Buddy uses 7412 and Sound Buddy 7413, so all three can run at once.
        public var port = 7414
        /// Bearer token. Generated and persisted when MCP is turned on without one.
        public var token: String?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = MCP()
            enabled = c.v(.enabled, z.enabled); port = c.v(.port, z.port); token = c.v(.token, nil as String?)
        }
    }

    public var brainName = "Booth Mac"
    public var port = 7777
    public var httpPort = 7778
    /// Six digits. Generated and persisted when any real integration is enabled.
    public var pairingCode: String?
    public var sim = Sim()
    public var mixer = Mixer()
    public var talkback = Talkback()
    public var listen = Listen()
    public var propresenter = ProPresenter()
    public var pco = PCO()
    public var atem = ATEM()
    public var lighting = Lighting()

    // Added after v1 (all optional)
    public enum AudioMode: String, Codable, Equatable, Sendable { case off, sim, device }
    public struct Audio: Codable, Equatable, Sendable {
        /// off = control-only Host (listen off, talkback refused); sim = tone source; device = real devices only
        /// (never the system default). nil = derived from `sim.audio`.
        public var mode: AudioMode?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            mode = c.v(.mode, nil as AudioMode?)
        }
    }
    /// "host" (owns devices) or "remote" (console client of a Host). The app's -bbRole launch arg wins.
    public var role = "host"
    /// Stable Host id for Bonjour TXT and welcome. Generated per run when unset.
    public var hostId: String?
    public var audio = Audio()
    public var mcp = MCP()
    /// Hello.role -> permission groups. Missing roles use the built-in defaults; unknown roles act as producer.
    public var permissions: [String: [String]]?
    /// Loopback simulator ports are derived from this base (X32 +23, ProPresenter +1, lighting +600, ATEM +910).
    public var simPortBase = 20000

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let z = BrainConfig()
        brainName = c.v(.brainName, z.brainName); port = c.v(.port, z.port); httpPort = c.v(.httpPort, z.httpPort)
        pairingCode = c.v(.pairingCode, nil as String?); sim = c.v(.sim, z.sim); mixer = c.v(.mixer, z.mixer)
        talkback = c.v(.talkback, z.talkback); listen = c.v(.listen, z.listen)
        propresenter = c.v(.propresenter, z.propresenter); pco = c.v(.pco, z.pco); atem = c.v(.atem, z.atem)
        lighting = c.v(.lighting, z.lighting)
        role = c.v(.role, z.role); hostId = c.v(.hostId, nil as String?); audio = c.v(.audio, z.audio)
        mcp = c.v(.mcp, z.mcp)
        permissions = c.v(.permissions, nil as [String: [String]]?); simPortBase = c.v(.simPortBase, z.simPortBase)
    }

    // MARK: Sim ports (loopback only)
    public static let simX32Port: UInt16 = 20023
    public static let simProPresenterPort: UInt16 = 20001
    public static let simLightingPort: UInt16 = 20600

    private func simPort(_ offset: Int) -> UInt16 { UInt16(clamping: simPortBase + offset) }
    public var simX32Port: UInt16 { simPort(23) }
    public var simProPresenterPort: UInt16 { simPort(1) }
    public var simLightingPort: UInt16 { simPort(600) }
    public var simATEMPort: UInt16 { simPort(910) }

    // MARK: Device modes

    public var mixerMode: DeviceMode { mixer.mode ?? (sim.mixer ? .sim : .live) }
    public var propresenterMode: DeviceMode { propresenter.mode ?? (sim.propresenter ? .sim : .live) }
    public var pcoMode: DeviceMode { pco.mode ?? (sim.pco ? .sim : .live) }
    public var lightingMode: DeviceMode { lighting.mode ?? (sim.lighting ? .sim : .live) }
    public var atemMode: DeviceMode {
        if sim.atem { return .sim }
        switch atem.mode { case .sim: return .sim; case .off: return .off; case .native, .bridge: return .live }
    }
    public var audioMode: AudioMode { audio.mode ?? (sim.audio ? .sim : .device) }

    /// Device id (LinkID raw value) -> mode, for devices.state.
    public var deviceModes: [String: DeviceMode] {
        ["mixer": mixerMode, "propresenter": propresenterMode, "pco": pcoMode, "atem": atemMode, "lighting": lightingMode,
         "audio": audioMode == .off ? .off : (audioMode == .sim ? .sim : .live)]
    }

    /// True when nothing talks to real hardware (pairing code 000000, SIM tags).
    public var allSimulated: Bool { !deviceModes.values.contains(.live) }

    /// CLI --sim: every device simulated.
    public mutating func forceAllSim() {
        sim = Sim()
        mixer.mode = .sim; propresenter.mode = .sim; pco.mode = .sim; lighting.mode = .sim; atem.mode = .sim
        audio.mode = .sim
    }

    // MARK: Derived

    /// Talkback on/off. Unset = on with a simulated console (the smoke suite and first launch), off with a real one:
    /// a real booth turns talkback on in Settings (Mixer tab) once a strip is chosen.
    public var talkbackEnabled: Bool { talkback.enabled ?? (mixerMode == .sim) }

    /// The configured strip ("ch/32"), or nil when unconfigured. Unset = "ch/32" with a simulated console only.
    public var talkbackStripSetting: String? {
        let raw = talkback.strip ?? (mixerMode == .sim ? "ch/32" : "")
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespacesAndNewlines))
        return s.isEmpty ? nil : s
    }

    /// True only when talkback is enabled AND a strip is configured. Then every talkback interlock applies (strip
    /// locked, boot / reconnect / shutdown force-mute). False: the Brain never writes or locks any strip for talkback.
    public var talkbackActive: Bool { talkbackEnabled && talkbackStripSetting != nil }

    /// "/ch/32" style prefix of the talkback strip while talkback is active, else nil.
    public var talkbackStripPrefix: String? { talkbackActive ? talkbackStripSetting.map { "/" + $0 } : nil }

    /// Talkback is armed when the mixer is simulated, or when the real-console config explicitly arms it.
    /// Never armed without a console, without Brain audio (control-only Host) or while talkback is off.
    public var talkbackEffectivelyArmed: Bool {
        talkbackActive && mixerMode != .off && audioMode != .off && (mixerMode == .sim || talkback.armed)
    }

    public func clientConfig() -> ClientConfig {
        ClientConfig(talkTargets: talkback.targets.map { TalkTarget(id: $0.id, name: $0.name, detail: $0.detail) },
                     listenMixes: listen.mixes.map { ListenMix(id: $0.id, name: $0.name) },
                     pttMaxSec: talkback.maxSeconds, hbIntervalMs: 250, hbTimeoutMs: talkback.heartbeatTimeoutMs,
                     talkbackArmed: talkbackEffectivelyArmed, talkbackEnabled: talkbackActive,
                     allowMain: mixer.allowMain, criticalMuteGroups: mixer.validCriticalMuteGroups)
    }

    // MARK: Files

    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("BoothBrain", isDirectory: true)
    }

    public static var defaultPath: URL { supportDirectory.appendingPathComponent("config.json") }

    /// Loads config, writing defaults (all sims on) on first run.
    public static func load(from url: URL = defaultPath) -> BrainConfig {
        let log = Log("BrainConfig")
        let fm = FileManager.default
        if let data = fm.contents(atPath: url.path) {
            do { return try JSONDecoder().decode(BrainConfig.self, from: data) } catch {
                log.warn("config parse failed path=config.json error=\(errorCode(error)); using defaults (file left untouched)")
                return BrainConfig()
            }
        }
        let cfg = BrainConfig()
        cfg.save(to: url)
        log.info("wrote default config (all simulators on)")
        return cfg
    }

    /// The file as it is on disk, or nil when it is missing or does not parse (logged). Runtime edits (pins, Live
    /// strips) start from this so they never write CLI overrides or defaults over a file the operator must fix.
    public static func loadExisting(from url: URL) -> BrainConfig? {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            Log("BrainConfig").warn("runtime edit skipped path=config.json reason=missing")
            return nil
        }
        do { return try JSONDecoder().decode(BrainConfig.self, from: data) } catch {
            Log("BrainConfig").warn("runtime edit skipped path=config.json error=\(errorCode(error))")
            return nil
        }
    }

    public func save(to url: URL = BrainConfig.defaultPath) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(self).write(to: url, options: .atomic)
        } catch {
            Log("BrainConfig").warn("config save failed error=\(errorCode(error))")
        }
    }
}
