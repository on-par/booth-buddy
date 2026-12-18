// Shared, pure helpers for the banked mixer surface: the X32/M32 fader taper and the phone's bank layout.
// No wire types here; protocol version stays 1.
import Foundation

/// X32/M32 fader law on the 0...1 OSC float. Piecewise linear in dB:
/// p >= 0.5: 40p - 30 | 0.25..<0.5: 80p - 50 | 0.0625..<0.25: 160p - 70 | 0 <.. 0.0625: 480p - 90 | 0 = -inf.
public enum X32Taper {
    /// Fader position of 0 dB (unity).
    public static let unity = 0.75

    /// dB for a fader position. -infinity at 0.
    public static func db(_ p: Double) -> Double {
        let v = min(1, max(0, p))
        if v <= 0 { return -.infinity }
        if v >= 0.5 { return 40 * v - 30 }
        if v >= 0.25 { return 80 * v - 50 }
        if v >= 0.0625 { return 160 * v - 70 }
        return 480 * v - 90
    }

    /// Fader position for a dB value (inverse of db). -inf or below -90 dB is 0, above +10 dB is 1.
    public static func position(db: Double) -> Double {
        guard db.isFinite, db > -90 else { return 0 }
        if db >= 10 { return 1 }
        if db >= -10 { return (db + 30) / 40 }
        if db >= -30 { return (db + 50) / 80 }
        if db >= -60 { return (db + 70) / 160 }
        return (db + 90) / 480
    }

    /// "0.0 dB", "-12.5 dB", "-inf dB". Plain ASCII minus.
    public static func label(_ p: Double, unit: Bool = true) -> String {
        let d = db(p)
        let text = d.isFinite ? String(format: "%.1f", (d * 10).rounded() / 10 == 0 ? 0 : d) : "-inf"
        return unit ? "\(text) dB" : text
    }
}

/// One page of the banked mixer. Eight strips per bank (mute groups: six pads).
public enum MixerBank: String, CaseIterable, Hashable, Sendable, Identifiable {
    case ch1 = "ch1-8", ch9 = "ch9-16", ch17 = "ch17-24", ch25 = "ch25-32"
    case aux = "aux1-8", bus1 = "bus1-8", bus9 = "bus9-16", dca = "dca1-8", muteGroups = "mutegroups"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ch1: return "Ch 1-8"
        case .ch9: return "Ch 9-16"
        case .ch17: return "Ch 17-24"
        case .ch25: return "Ch 25-32"
        case .aux: return "Aux 1-8"
        case .bus1: return "Bus 1-8"
        case .bus9: return "Bus 9-16"
        case .dca: return "DCA 1-8"
        case .muteGroups: return "Mute Grps"
        }
    }

    public var kind: StripKind {
        switch self {
        case .ch1, .ch9, .ch17, .ch25: return .ch
        case .aux: return .auxin
        case .bus1, .bus9: return .bus
        case .dca: return .dca
        case .muteGroups: return .mutegroup
        }
    }

    /// 1-based strip indices in this bank.
    public var indices: [Int] {
        switch self {
        case .ch1: return Array(1...8)
        case .ch9: return Array(9...16)
        case .ch17: return Array(17...24)
        case .ch25: return Array(25...32)
        case .aux, .bus1, .dca: return Array(1...8)
        case .bus9: return Array(9...16)
        case .muteGroups: return Array(1...6)
        }
    }

    /// Strip ids for mixer.subscribe focus ("ch/9").
    public var stripIds: [String] { indices.map { "\(kind.rawValue)/\($0)" } }

    /// Short header for a strip: "CH 01", "AUX 3", "BUS 12", "DCA 4", "MG 2", "MAIN".
    public static func header(_ kind: StripKind, _ index: Int) -> String {
        switch kind {
        case .ch: return String(format: "CH %02d", index)
        case .auxin: return "AUX \(index)"
        case .bus: return "BUS \(index)"
        case .dca: return "DCA \(index)"
        case .mutegroup: return "MG \(index)"
        case .main: return "MAIN"
        }
    }

    /// True when the console's meter blocks carry this kind (DCAs and mute groups have no meter).
    public static func hasMeter(_ kind: StripKind) -> Bool { kind == .ch || kind == .auxin || kind == .bus || kind == .main }
}
