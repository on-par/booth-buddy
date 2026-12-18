// Additive wire types for the backstage command center. Protocol version stays 1.
// Every new field on an existing message is Optional, and decoding is lenient so new values never break welcome.
import Foundation

// MARK: Lenient decoding

public enum ProtocolDiagnostics {
    /// One debug line per lenient fallback. Never carries payload bodies.
    public static var log: @Sendable (String) -> Void = { NSLog("[BoothProtocol] %@", $0) }
}

/// Decodes a String-backed enum; an unknown raw value becomes `fallback` (logged).
public func lenientEnum<E: RawRepresentable>(_ d: Decoder, fallback: E) throws -> E where E.RawValue == String {
    let raw = try d.singleValueContainer().decode(String.self)
    if let v = E(rawValue: raw) { return v }
    ProtocolDiagnostics.log("debug lenient-decode type=\(E.self) raw=\(raw)")
    return fallback
}

/// Array that drops elements it cannot decode (logged) instead of failing.
public struct LossyArray<T: Decodable>: Decodable {
    public var elements: [T]
    private struct Skip: Decodable {}
    public init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            do { out.append(try c.decode(T.self)) } catch {
                ProtocolDiagnostics.log("debug lossy-array-drop type=\(T.self) index=\(c.currentIndex)")
                _ = try? c.decode(Skip.self)
            }
        }
        elements = out
    }
}

// MARK: Ack codes

public enum AckCode: String, Codable, Equatable, Sendable {
    case confirmRequired = "confirm_required"
    case staleState = "stale_state"
    case staleCommand = "stale_command"
    case notPermitted = "not_permitted"
    case notArmed = "not_armed"
    case lockedTalkback = "locked_talkback"
    case notController = "not_controller"
    case midiCollision = "midi_collision"
    case unsupported
    /// ok=true: an identical command already ran moments ago.
    case deduped
    case unknownType = "unknown_type"
    case failed
    // Added after v1
    /// Refused while talkback is opening, open or closing (e.g. a console rename).
    case talkbackActive = "talkback_active"
    /// The console answered, but with a different value than the one sent.
    case readbackMismatch = "readback_mismatch"
    /// Talkback is off on this Brain (opt-in, or no strip configured). A press is refused.
    case talkbackDisabled = "talkback_disabled"
}

// MARK: Mixer

public enum StripKind: String, Codable, Equatable, Sendable, CaseIterable {
    case ch, auxin, bus, dca, main, mutegroup
}

public struct SetStrip: Codable, Equatable, Sendable {
    public var kind: StripKind
    public var index: Int
    public var muted: Bool?
    /// 0...1 X32 fader position.
    public var fader: Double?
    /// true while a fader is being dragged (latest wins, no read-back), false/nil on release.
    public var touch: Bool?
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(kind: StripKind, index: Int, muted: Bool? = nil, fader: Double? = nil, touch: Bool? = nil,
                confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.kind = kind; self.index = index; self.muted = muted; self.fader = fader; self.touch = touch
        self.confirmed = confirmed; self.atMs = atMs
    }
}

public struct MixerSubscribe: Codable, Equatable, Sendable {
    public var levels: Bool
    // Added after v1 (optional)
    /// Strip ids the client is showing ("ch/9", "auxin/1", "bus/12", "dca/3", "mutegroup/1", "main/1"). The Brain
    /// polls these first. nil = unchanged; empty = none.
    public var focus: [String]?
    public init(levels: Bool, focus: [String]? = nil) { self.levels = levels; self.focus = focus }
}

/// Payload of mixer.armMain: arms (or disarms) Main LR writes for this session. Only with mixer.allowMain on the
/// Brain. The arm ends by itself after MixerArmMain.idleTimeoutMs without a Main LR write, and on disconnect.
public struct MixerArmMain: Codable, Equatable, Sendable {
    public var armed: Bool
    public init(armed: Bool) { self.armed = armed }
    public static let idleTimeoutMs: Int64 = 15_000
}

public struct MixerStrip: Codable, Equatable, Sendable, Identifiable {
    public var kind: StripKind
    public var index: Int
    public var name: String
    public var muted: Bool
    public var fader: Double
    /// Talkback strip or policy-locked: read-only everywhere.
    public var locked: Bool?
    public var id: String { "\(kind.rawValue)/\(index)" }
    public init(kind: StripKind, index: Int, name: String, muted: Bool, fader: Double, locked: Bool? = nil) {
        self.kind = kind; self.index = index; self.name = name; self.muted = muted; self.fader = fader; self.locked = locked
    }
    private enum CodingKeys: String, CodingKey { case kind, index, name, muted, fader, locked }
}

public struct MixerStrips: Codable, Equatable, Sendable {
    public var strips: [MixerStrip]
    public init(strips: [MixerStrip]) { self.strips = strips }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        strips = try c.decode(LossyArray<MixerStrip>.self, forKey: .strips).elements
    }
}

/// 10 Hz, droppable, subscribers only. Levels 0...1.
public struct MixerLevels: Codable, Equatable, Sendable {
    public var ch: [Double]
    public var bus: [Double]
    public var main: [Double]
    // Added after v1 (optional)
    /// Aux inputs 1-8 when the console's meter block carries them. nil = not metered.
    public var aux: [Double]?
    public init(ch: [Double] = [], bus: [Double] = [], main: [Double] = [], aux: [Double]? = nil) {
        self.ch = ch; self.bus = bus; self.main = main; self.aux = aux
    }
}

// MARK: Presentation

public struct PPTriggerIndex: Codable, Equatable, Sendable {
    public var index: Int
    public var presentationUUID: String?
    public init(index: Int, presentationUUID: String? = nil) { self.index = index; self.presentationUUID = presentationUUID }
}

public enum TimerOp: String, Codable, Equatable, Sendable { case start, stop, reset }

public struct PPTimer: Codable, Equatable, Sendable {
    public var timerId: String
    public var op: TimerOp
    public init(timerId: String, op: TimerOp) { self.timerId = timerId; self.op = op }
}

public struct PPSlide: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var label: String?
    public var text: String
    public var group: String?
    public var id: Int { index }
    public init(index: Int, label: String? = nil, text: String, group: String? = nil) {
        self.index = index; self.label = label; self.text = text; self.group = group
    }
    private enum CodingKeys: String, CodingKey { case index, label, text, group }
}

public struct PPTimerState: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// "running", "stopped", "overrun" or another word from ProPresenter.
    public var state: String
    public var display: String
    public var remainingSec: Int?
    public init(id: String, name: String, state: String, display: String, remainingSec: Int? = nil) {
        self.id = id; self.name = name; self.state = state; self.display = display; self.remainingSec = remainingSec
    }
}

// MARK: Switcher

public struct ATEMSetPreview: Codable, Equatable, Sendable {
    public var input: Int
    public init(input: Int) { self.input = input }
}

public struct ATEMSetProgram: Codable, Equatable, Sendable {
    public var input: Int
    public var expectProgram: Int?
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(input: Int, expectProgram: Int? = nil, confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.input = input; self.expectProgram = expectProgram; self.confirmed = confirmed; self.atMs = atMs
    }
}

/// Payload of atem.cut and atem.auto.
public struct ATEMTransition: Codable, Equatable, Sendable {
    public var expectProgram: Int?
    public var expectPreview: Int?
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(expectProgram: Int? = nil, expectPreview: Int? = nil, confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.expectProgram = expectProgram; self.expectPreview = expectPreview; self.confirmed = confirmed; self.atMs = atMs
    }
}

public struct ATEMMacro: Codable, Equatable, Sendable {
    public var index: Int
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(index: Int, confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.index = index; self.confirmed = confirmed; self.atMs = atMs
    }
}

public struct ATEMStream: Codable, Equatable, Sendable {
    public var on: Bool
    public var expectStreaming: Bool
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(on: Bool, expectStreaming: Bool, confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.on = on; self.expectStreaming = expectStreaming; self.confirmed = confirmed; self.atMs = atMs
    }
}

public struct ATEMRecord: Codable, Equatable, Sendable {
    public var on: Bool
    public var expectRecording: Bool
    public var confirmed: Bool?
    public var atMs: Int64?
    public init(on: Bool, expectRecording: Bool, confirmed: Bool? = nil, atMs: Int64? = nil) {
        self.on = on; self.expectRecording = expectRecording; self.confirmed = confirmed; self.atMs = atMs
    }
}

public struct ATEMMacroInfo: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var name: String
    public var running: Bool?
    public var id: Int { index }
    public init(index: Int, name: String, running: Bool? = nil) { self.index = index; self.name = name; self.running = running }
    private enum CodingKeys: String, CodingKey { case index, name, running }
}

// MARK: Planning Center

public enum PCOControlAction: String, Codable, Equatable, Sendable { case take, release }

public struct PCOControl: Codable, Equatable, Sendable {
    public var action: PCOControlAction
    public var confirmed: Bool?
    public init(action: PCOControlAction, confirmed: Bool? = nil) { self.action = action; self.confirmed = confirmed }
}

// MARK: Devices

public enum DeviceMode: String, Codable, Equatable, Sendable, CaseIterable {
    case sim, live, off
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .off) }
}

public enum DeviceHealth: String, Codable, Equatable, Sendable {
    case ok, degraded, offline, unconfirmed, disabled
    public init(from d: Decoder) throws { self = try lenientEnum(d, fallback: .offline) }
}

/// One integration's health. String ids (not LinkID) so new devices never break old clients. Never carries secrets.
public struct DeviceStatus: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var mode: DeviceMode
    public var state: DeviceHealth
    public var endpoint: String?
    public var detail: String?
    public var lastOkMs: Int64?
    public var rttMs: Int?
    /// Fire-and-forget transports (lighting OSC, MIDI): state can never be better than "unconfirmed".
    public var sendOnly: Bool?
    public init(id: String, mode: DeviceMode, state: DeviceHealth, endpoint: String? = nil, detail: String? = nil,
                lastOkMs: Int64? = nil, rttMs: Int? = nil, sendOnly: Bool? = nil) {
        self.id = id; self.mode = mode; self.state = state; self.endpoint = endpoint; self.detail = detail
        self.lastOkMs = lastOkMs; self.rttMs = rttMs; self.sendOnly = sendOnly
    }
}

public struct DevicesState: Codable, Equatable, Sendable {
    public var devices: [DeviceStatus]
    public init(devices: [DeviceStatus]) { self.devices = devices }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        devices = try c.decode(LossyArray<DeviceStatus>.self, forKey: .devices).elements
    }
}
