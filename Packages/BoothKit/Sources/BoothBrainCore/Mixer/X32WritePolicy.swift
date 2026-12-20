// Every console write outside the talkback gate passes through here. Default deny: only the exact on/mute and
// fader addresses of the mixer surface are writable. The talkback strip, sends, LR/mono assigns, talkback config,
// actions (scene/snippet recall), status, routing and headamps are never writable through check().
// Three narrow, typed exceptions have their own checks, so check() itself stays unchanged:
//   checkProcessing: digital trim, low cut and 4-band EQ of ch 01-32 / aux in 01-08 (never the talkback strip,
//   never /headamp);
//   checkName: /ch/NN/config/name with a 1-12 printable-ASCII value (input channels only, never the talkback strip);
//   checkSolo: /-stat/solosw/NN (01-80, never the talkback strip's switch) and /-stat/clear/solo.
// Talkback is opt-in: with no talkback strip (talkbackStrip nil = talkback off) no strip is locked, and every other
// rule above stays exactly the same. With a strip set, an unparseable one still fails closed.
import Foundation

public struct X32WritePolicy: Sendable {
    public enum Verdict: Equatable, Sendable {
        case allow
        /// Address belongs to the talkback strip (any spelling).
        case talkback
        case deny(String)
    }

    public enum Leaf: Sendable { case on, fader }

    /// Inclusive index ranges per strip kind. main is the single stereo main (index 1).
    public static let ranges: [StripKind: ClosedRange<Int>] = [
        .ch: 1...32, .auxin: 1...8, .bus: 1...16, .dca: 1...8, .main: 1...1, .mutegroup: 1...6,
    ]

    /// "/-" covers /-action (scene, snippet, cue recall), /-stat, /-snap, /-show, /-prefs.
    private static let deniedPrefixes = ["/-", "/config/talk", "/config/routing", "/config/userrout", "/outputs",
                                         "/headamp", "/load", "/save", "/copy", "/delete", "/node"]

    /// Talkback strip as (kind, index), e.g. "/ch/32" or "auxin/7". nil when the prefix cannot be parsed:
    /// then every ch and auxin write is denied (fail closed).
    public let talkback: (StripKind, Int)?
    private let talkbackPrefixValid: Bool
    /// False when talkback is off (no strip configured): nothing is locked for talkback.
    public let talkbackEnabled: Bool
    public let allowMain: Bool
    private let allowed: Set<String>

    /// - Parameter talkbackStrip: the talkback strip prefix ("/ch/32", "auxin/07"), or nil when talkback is off.
    public init(talkbackStrip: String?, allowMain: Bool) {
        var tb: (StripKind, Int)?
        let enabled = talkbackStrip != nil
        if let talkbackStrip {
            let parts = talkbackStrip.lowercased().split(separator: "/").map(String.init)
            // An index outside the console's range (e.g. "ch/33", "auxin/0") counts as unparseable: fail closed.
            if parts.count == 2, let k = StripKind(rawValue: parts[0]), k == .ch || k == .auxin, let n = Int(parts[1]),
               Self.ranges[k]?.contains(n) == true { tb = (k, n) }
            if tb == nil { Log("X32Policy").warn("talkback strip unparseable; every ch and auxin write is refused") }
        }
        talkback = tb
        talkbackEnabled = enabled
        talkbackPrefixValid = tb != nil || !enabled
        self.allowMain = allowMain
        var set = Set<String>()
        for (kind, range) in Self.ranges {
            if kind == .main && !allowMain { continue }
            for i in range {
                if let t = tb, t.0 == kind, t.1 == i { continue }
                if tb == nil, enabled, kind == .ch || kind == .auxin { continue }
                for leaf in [Leaf.on, .fader] { if let a = Self.address(kind, i, leaf) { set.insert(a) } }
            }
        }
        allowed = set
    }

    /// Canonical console address for a strip control, or nil (out of range, or no such control: mute groups have no fader).
    public static func address(_ kind: StripKind, _ index: Int, _ leaf: Leaf) -> String? {
        guard ranges[kind]?.contains(index) == true else { return nil }
        let tail = leaf == .on ? "on" : "fader"
        switch kind {
        case .ch: return String(format: "/ch/%02d/mix/%@", index, tail)
        case .auxin: return String(format: "/auxin/%02d/mix/%@", index, tail)
        case .bus: return String(format: "/bus/%02d/mix/%@", index, tail)
        case .dca: return "/dca/\(index)/\(tail)"
        case .main: return "/main/st/mix/\(tail)"
        case .mutegroup: return leaf == .on ? "/config/mute/\(index)" : nil
        }
    }

    public func isTalkback(_ kind: StripKind, _ index: Int) -> Bool {
        guard talkbackEnabled else { return false }
        guard let t = talkback else { return kind == .ch || kind == .auxin }
        return t.0 == kind && t.1 == index
    }

    /// Scribble-strip rename. Exactly "/ch/NN/config/name" (two digits, 01-32), not the talkback strip in any
    /// spelling, and a value of 1-12 printable ASCII characters.
    public func checkName(_ address: String, value: String) -> Verdict {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = a.split(separator: "/").map(String.init)
        if let head = parts.first, head == "ch" || head == "auxin", parts.count >= 2 {
            if !talkbackPrefixValid { return .talkback }
            if let t = talkback, t.0.rawValue == head, Int(parts[1]) == t.1 { return .talkback }
        }
        guard parts.count == 4, parts[0] == "ch", parts[1].count == 2, let n = Int(parts[1]), (1...32).contains(n),
              parts[2] == "config", parts[3] == "name", a == String(format: "/ch/%02d/config/name", n) else {
            return .deny("not a channel name")
        }
        guard ScribbleName.isValid(value) else { return .deny("name must be 1-12 printable ASCII characters") }
        return .allow
    }

    /// Solo switches. "/-stat/solosw/NN" (two digits, 01-80) except the talkback strip's switch, or "/-stat/clear/solo".
    /// With an unparseable talkback prefix every ch and aux-in switch (01-40) is refused (fail closed).
    public func checkSolo(_ address: String) -> Verdict {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if a == X32Solo.clearAddress { return .allow }
        let parts = a.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "", parts[1] == "-stat", parts[2] == "solosw", parts[3].count == 2,
              let n = Int(parts[3]), X32Solo.range.contains(n) else { return .deny("not a solo switch") }
        if let tb = talkbackSolo, tb == n { return .talkback }
        if !talkbackPrefixValid, (1...40).contains(n) { return .talkback }
        return .allow
    }

    /// Console address of one processing control, or nil (kind without processing, aux low cut, band out of 1-4,
    /// index out of range). Digital trim only: the analog headamp (/headamp) is never built here.
    /// UNVERIFIED on a console: /auxin/NN/preamp/trim and /auxin/NN/eq/B/... as the aux input paths.
    public static func processingAddress(_ kind: StripKind, _ index: Int, _ control: ProcessingControl, band: Int?) -> String? {
        guard X32Processing.supports(kind, control), ranges[kind]?.contains(index) == true else { return nil }
        let base = kind == .ch ? String(format: "/ch/%02d", index) : String(format: "/auxin/%02d", index)
        if control.isBand {
            guard let b = band, X32Processing.bandRange.contains(b) else { return nil }
            let leaf: String
            switch control {
            case .eqType: leaf = "type"
            case .eqFreq: leaf = "f"
            case .eqGain: leaf = "g"
            default: leaf = "q"
            }
            return "\(base)/eq/\(b)/\(leaf)"
        }
        guard band == nil else { return nil }
        switch control {
        case .trim: return base + "/preamp/trim"
        case .hpfOn: return base + "/preamp/hpon"
        case .hpfFreq: return base + "/preamp/hpf"
        case .eqOn: return base + "/eq/on"
        default: return nil
        }
    }

    /// Processing writes: exactly an address processingAddress builds (trim, low cut, EQ of ch 01-32 and aux in
    /// 01-08), never the talkback strip in any spelling, never /headamp. Fails closed on an unparseable talkback prefix.
    public func checkProcessing(_ address: String) -> Verdict {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = a.split(separator: "/").map(String.init)
        if let head = parts.first, head == "ch" || head == "auxin", parts.count >= 2 {
            if !talkbackPrefixValid { return .talkback }
            if let t = talkback, t.0.rawValue == head, Int(parts[1]) == t.1 { return .talkback }
        }
        if a.hasPrefix("/headamp") { return .deny("headamp") }
        return Self.processingAddresses.contains(a) ? .allow : .deny("not a processing control")
    }

    private static let processingAddresses: Set<String> = {
        var s = Set<String>()
        for kind in [StripKind.ch, .auxin] {
            for i in ranges[kind] ?? 1...1 {
                for c in ProcessingControl.allCases {
                    if c.isBand {
                        for b in X32Processing.bandRange { if let a = processingAddress(kind, i, c, band: b) { s.insert(a) } }
                    } else if let a = processingAddress(kind, i, c, band: nil) { s.insert(a) }
                }
            }
        }
        return s
    }()

    /// The talkback strip's solo switch number, or nil when the prefix is unparseable.
    public var talkbackSolo: Int? { talkback.flatMap { X32Solo.index($0.0, $0.1) } }

    public func check(_ address: String) -> Verdict {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = a.split(separator: "/").map(String.init)
        guard let head = parts.first else { return .deny("empty address") }
        // Talkback strip in any spelling: /ch/32, /ch/032, /auxin/7, /auxin/07, extra slashes.
        if head == "ch" || head == "auxin", parts.count >= 2 {
            if !talkbackPrefixValid { return .talkback }
            if let t = talkback, t.0.rawValue == head, Int(parts[1]) == t.1 { return .talkback }
        }
        if let i = parts.firstIndex(of: "mix"), i + 1 < parts.count {
            let next = parts[i + 1]
            if next == "st" || next == "mono" { return .deny("LR/mono assign") }
            if Int(next) != nil { return .deny("send") }
        }
        if Self.deniedPrefixes.contains(where: { a.hasPrefix($0) }) { return .deny("protected area") }
        if a.hasPrefix("/main/") && !allowMain { return .deny("main disarmed") }
        return allowed.contains(address) ? .allow : .deny("not on the write list")
    }
}
