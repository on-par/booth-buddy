// Every console write outside the talkback gate passes through here. Default deny: only the exact on/mute and
// fader addresses of the mixer surface are writable. The talkback strip, sends, LR/mono assigns, talkback config,
// actions (scene/snippet recall), status, routing and headamps are never writable.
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
    public let allowMain: Bool
    private let allowed: Set<String>

    public init(talkbackStrip: String, allowMain: Bool) {
        let parts = talkbackStrip.lowercased().split(separator: "/").map(String.init)
        var tb: (StripKind, Int)?
        if parts.count == 2, let k = StripKind(rawValue: parts[0]), k == .ch || k == .auxin, let n = Int(parts[1]) { tb = (k, n) }
        talkback = tb
        talkbackPrefixValid = tb != nil
        self.allowMain = allowMain
        var set = Set<String>()
        for (kind, range) in Self.ranges {
            if kind == .main && !allowMain { continue }
            for i in range {
                if let t = tb, t.0 == kind, t.1 == i { continue }
                if tb == nil, kind == .ch || kind == .auxin { continue }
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
        guard let t = talkback else { return kind == .ch || kind == .auxin }
        return t.0 == kind && t.1 == index
    }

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
