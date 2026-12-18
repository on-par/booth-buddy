// Additive wire types for the live booth UX: console solo, scribble-strip names, Live strips, Lightkey pins and
// QR pairing links. Protocol version stays 1; every field on an existing message is Optional.
import Foundation

// MARK: Console solo

/// X32/M32 solo switch numbering (/-stat/solosw/NN, two digits, 1-based):
/// Ch 1-32 = 01-32, Aux in 1-8 = 33-40, FX return 1-8 = 41-48, Bus 1-16 = 49-64, Matrix 1-6 = 65-70,
/// Main LR = 71, Mono/Centre = 72, DCA 1-8 = 73-80.
public enum X32Solo {
    public static let range = 1...80

    /// Solo index for a strip kind and its 1-based index. nil when the strip has no solo switch (mute groups).
    public static func index(_ kind: StripKind, _ n: Int) -> Int? {
        switch kind {
        case .ch: return (1...32).contains(n) ? n : nil
        case .auxin: return (1...8).contains(n) ? 32 + n : nil
        case .bus: return (1...16).contains(n) ? 48 + n : nil
        case .main: return n == 1 ? 71 : nil
        case .dca: return (1...8).contains(n) ? 72 + n : nil
        case .mutegroup: return nil
        }
    }

    /// Strip kind and 1-based index for a solo index. nil for FX returns, matrices and M/C (no StripKind).
    public static func strip(_ solo: Int) -> (kind: StripKind, index: Int)? {
        switch solo {
        case 1...32: return (.ch, solo)
        case 33...40: return (.auxin, solo - 32)
        case 49...64: return (.bus, solo - 48)
        case 71: return (.main, 1)
        case 73...80: return (.dca, solo - 72)
        default: return nil
        }
    }

    /// Short label such as "Ch 5", "FX Ret 2", "Matrix 3", "M/C".
    public static func label(_ solo: Int) -> String {
        switch solo {
        case 1...32: return "Ch \(solo)"
        case 33...40: return "Aux \(solo - 32)"
        case 41...48: return "FX Ret \(solo - 40)"
        case 49...64: return "Bus \(solo - 48)"
        case 65...70: return "Matrix \(solo - 64)"
        case 71: return "Main LR"
        case 72: return "M/C"
        case 73...80: return "DCA \(solo - 72)"
        default: return "Solo \(solo)"
        }
    }

    /// Console address of one solo switch, e.g. "/-stat/solosw/05". nil out of range.
    public static func address(_ solo: Int) -> String? {
        range.contains(solo) ? String(format: "/-stat/solosw/%02d", solo) : nil
    }

    public static let clearAddress = "/-stat/clear/solo"
}

/// Payload of mixer.setSolo.
public struct MixerSetSolo: Codable, Equatable, Sendable {
    /// X32Solo index, 1-80.
    public var index: Int
    public var on: Bool
    public init(index: Int, on: Bool) { self.index = index; self.on = on }
}

// MARK: Scribble strips

/// Console scribble-strip names: at most 12 printable ASCII characters.
public enum ScribbleName {
    public static let maxLength = 12

    /// Keeps printable ASCII (space through tilde) only, drops newlines and everything else, cuts to 12.
    public static func sanitize(_ s: String) -> String {
        let kept = s.unicodeScalars.filter { $0.value >= 0x20 && $0.value <= 0x7E }
        return String(String.UnicodeScalarView(kept).prefix(maxLength))
    }

    /// True when `s` is 1-12 printable ASCII characters and not only spaces.
    public static func isValid(_ s: String) -> Bool {
        !s.isEmpty && s.count <= maxLength && sanitize(s) == s && !s.allSatisfy { $0 == " " }
    }
}

/// Payload of mixer.rename: one input channel (1-32) scribble-strip name.
public struct MixerRename: Codable, Equatable, Sendable {
    public var channel: Int
    public var name: String
    public init(channel: Int, name: String) { self.channel = channel; self.name = name }
}

// MARK: Live strips

/// One strip on the phone's Live tab: an input channel (1-32) or a DCA (1-8). Wire form "ch/5" or "dca/2".
public struct StripRef: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case ch, dca }
    public var kind: Kind
    public var index: Int
    public var id: String { "\(kind.rawValue)/\(index)" }
    public init(kind: Kind, index: Int) { self.kind = kind; self.index = index }

    /// Parses "ch/5", "ch/05", "dca/2". nil when malformed or out of range.
    public init?(_ raw: String) {
        let parts = raw.lowercased().split(separator: "/").map(String.init)
        guard parts.count == 2, let k = Kind(rawValue: parts[0]), let n = Int(parts[1]) else { return nil }
        switch k {
        case .ch: guard (1...32).contains(n) else { return nil }
        case .dca: guard (1...8).contains(n) else { return nil }
        }
        kind = k; index = n
    }

    public var stripKind: StripKind { kind == .ch ? .ch : .dca }
    public var label: String { kind == .ch ? "Ch \(index)" : "DCA \(index)" }
    /// At most this many ids are stored.
    public static let maxCount = 40
}

/// Payload of mixer.setLiveStrips. An empty list resets to the default (the configured mic channels).
public struct MixerLiveStrips: Codable, Equatable, Sendable {
    public var strips: [String]
    public init(strips: [String]) { self.strips = strips }
}

// MARK: Lighting pins

/// Payload of lighting.setPinned.
public struct LightingSetPinned: Codable, Equatable, Sendable {
    public var cueId: String
    public var pinned: Bool
    public init(cueId: String, pinned: Bool) { self.cueId = cueId; self.pinned = pinned }
}

// MARK: QR pairing

/// boothbuddy://pair?host=<lan-ip>&port=<port>&code=<6 digits>&name=<url-encoded name>.
/// Carries only the short pairing code shown on the Host, never a secret or token.
public struct PairingLink: Equatable, Sendable {
    public static let scheme = "boothbuddy"
    public var host: String
    public var port: UInt16
    public var code: String
    public var name: String?

    public init(host: String, port: UInt16, code: String, name: String? = nil) {
        self.host = host; self.port = port; self.code = code; self.name = name
    }

    public var url: URL? {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "pair"
        c.queryItems = [URLQueryItem(name: "host", value: host), URLQueryItem(name: "port", value: "\(port)"),
                        URLQueryItem(name: "code", value: code)]
        if let name, !name.isEmpty { c.queryItems?.append(URLQueryItem(name: "name", value: name)) }
        return c.url
    }

    /// Strict parse: scheme boothbuddy, host "pair", a LAN host (see isLANHost), port 1-65535, a 6-digit code.
    /// A link from a web page or a stranger's QR code can never point the phone at an internet host.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ k: String) -> String? { items.first { $0.name == k }?.value }
        guard let h = value("host")?.trimmingCharacters(in: .whitespaces), Self.isLANHost(h),
              let p = value("port").flatMap({ UInt16($0) }), p > 0,
              let code = value("code"), code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        host = h; port = p; self.code = code
        name = value("name").map { n in
            // Display only. Control and format characters (newlines, bidi overrides) are dropped so a name cannot
            // disguise the host shown next to it.
            String(String.UnicodeScalarView(n.unicodeScalars.filter {
                $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
            }).prefix(64))
        }
    }

    /// True for a private / link-local / loopback IP literal or an mDNS ".local" name: IPv4 10/8, 172.16/12,
    /// 192.168/16, 169.254/16, 127/8; IPv6 ::1, fe80::/10, fc00::/7 (optional %zone, optional brackets).
    /// Everything else (public IPs, DNS names, user@host, ports, paths, control characters) is refused.
    public static func isLANHost(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 253, raw.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value < 0x7F })
        else { return false }
        if let v4 = ipv4Octets(raw) {
            switch (v4[0], v4[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, let b): return (16...31).contains(b)
            default: return false
            }
        }
        var h = raw
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.contains(":") {
            if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
            guard let v6 = ipv6Bytes(h) else { return false }
            if v6 == [UInt8](repeating: 0, count: 15) + [1] { return true }       // ::1
            if v6[0] == 0xFE && (v6[1] & 0xC0) == 0x80 { return true }           // fe80::/10
            return (v6[0] & 0xFE) == 0xFC                                         // fc00::/7
        }
        let lower = h.lowercased()
        guard lower.hasSuffix(".local") else { return false }
        let labels = lower.dropLast(".local".count).split(separator: ".", omittingEmptySubsequences: false)
        return !labels.isEmpty && labels.allSatisfy { l in
            (1...63).contains(l.count) && l.first != "-" && l.last != "-"
                && l.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
        }
    }

    /// Four dotted decimal octets, each 0-255, no sign and no leading zero (some resolvers read "010" as octal 8,
    /// which would turn a private-looking address into a public one). nil otherwise.
    private static func ipv4Octets(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [Int] = []
        for p in parts {
            guard (1...3).contains(p.count), p.allSatisfy({ $0.isASCII && $0.isNumber }), p.count == 1 || p.first != "0",
                  let n = Int(p), n <= 255 else { return nil }
            out.append(n)
        }
        return out
    }

    /// The 16 bytes of an IPv6 literal (no zone), or nil.
    private static func ipv6Bytes(_ s: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, s, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    public init?(string: String) {
        guard let u = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: u)
    }
}
