// Brain configuration: ~/Library/Application Support/BoothBrain/config.json (outside the repo).
// Every key is optional when decoding; missing keys take the defaults below. FROZEN at contracts-v1.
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
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Mixer()
            host = c.v(.host, z.host); port = c.v(.port, z.port); channels = c.v(.channels, z.channels)
        }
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
        /// Kill switch. false = every press is denied with `disabled`.
        public var enabled = true
        /// Strip prefix without leading slash, e.g. "ch/32" or "auxin/07".
        public var strip = "ch/32"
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
            enabled = c.v(.enabled, z.enabled); strip = c.v(.strip, z.strip); armed = c.v(.armed, z.armed)
            maxSeconds = c.v(.maxSeconds, z.maxSeconds); heartbeatTimeoutMs = c.v(.heartbeatTimeoutMs, z.heartbeatTimeoutMs)
            targets = c.v(.targets, z.targets); outputDeviceUID = c.v(.outputDeviceUID, z.outputDeviceUID)
            outputChannel = c.v(.outputChannel, z.outputChannel)
        }
        /// "/ch/32" style OSC prefix.
        public var stripPrefix: String { "/" + strip.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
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
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = ProPresenter()
            host = c.v(.host, z.host); port = c.v(.port, z.port)
        }
    }

    public struct PCO: Codable, Equatable, Sendable {
        public var serviceTypeId: String?
        public var planId: String?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            serviceTypeId = c.v(.serviceTypeId, nil as String?); planId = c.v(.planId, nil as String?)
        }
    }

    public enum ATEMMode: String, Codable, Equatable, Sendable { case native, sim, off, bridge }

    public struct ATEM: Codable, Equatable, Sendable {
        public var host = "192.0.2.30"
        public var mode: ATEMMode = .native
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = ATEM()
            host = c.v(.host, z.host); mode = c.v(.mode, z.mode)
        }
    }

    public struct LightCueConfig: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var subtitle: String?
        public var address: String
        public var args: [Double]?
        public init(id: String, name: String, subtitle: String? = nil, address: String, args: [Double]? = nil) {
            self.id = id; self.name = name; self.subtitle = subtitle; self.address = address; self.args = args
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
        public var nextAddress: String? = "/live/nextCue"
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self); let z = Lighting()
            host = c.v(.host, z.host); port = c.v(.port, z.port); cues = c.v(.cues, z.cues)
            nextAddress = c.v(.nextAddress, z.nextAddress)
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

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let z = BrainConfig()
        brainName = c.v(.brainName, z.brainName); port = c.v(.port, z.port); httpPort = c.v(.httpPort, z.httpPort)
        pairingCode = c.v(.pairingCode, nil as String?); sim = c.v(.sim, z.sim); mixer = c.v(.mixer, z.mixer)
        talkback = c.v(.talkback, z.talkback); listen = c.v(.listen, z.listen)
        propresenter = c.v(.propresenter, z.propresenter); pco = c.v(.pco, z.pco); atem = c.v(.atem, z.atem)
        lighting = c.v(.lighting, z.lighting)
    }

    // MARK: Sim ports (fixed, loopback only)
    public static let simX32Port: UInt16 = 20023
    public static let simProPresenterPort: UInt16 = 20001
    public static let simLightingPort: UInt16 = 20600

    // MARK: Derived

    /// Talkback is armed when the mixer is simulated, or when the real-console config explicitly arms it.
    public var talkbackEffectivelyArmed: Bool { talkback.enabled && (sim.mixer || talkback.armed) }

    public func clientConfig() -> ClientConfig {
        ClientConfig(talkTargets: talkback.targets.map { TalkTarget(id: $0.id, name: $0.name, detail: $0.detail) },
                     listenMixes: listen.mixes.map { ListenMix(id: $0.id, name: $0.name) },
                     pttMaxSec: talkback.maxSeconds, hbIntervalMs: 250, hbTimeoutMs: talkback.heartbeatTimeoutMs,
                     talkbackArmed: talkbackEffectivelyArmed)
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
