// Channel processing (added after v1): digital trim, low cut (HPF) and the 4-band parametric EQ of input channels
// and aux inputs. Wire values are engineering units (dB, Hz, Q); only the Brain converts them to the console's 0...1
// OSC floats, and only the Brain builds console addresses. Analog headamp gain is NOT here and is never writable.
//
// Messages:
//   client mixer.inspect {strip}                     the strip this client's channel view shows ("ch/5"); nil = none.
//   client mixer.setProcessing {kind,index,control,band,value,touch}
//   server mixer.processing {strips:[MixerProcessing]}  every strip the Brain has read (sent on change).
import Foundation

/// X32/M32 EQ band shape. Raw values are the console's enum order.
public enum EQBandType: Int, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case lowCut = 0, lowShelf, peq, veq, highShelf, highCut
    public var id: Int { rawValue }

    public var short: String {
        switch self {
        case .lowCut: return "LCUT"
        case .lowShelf: return "LSHV"
        case .peq: return "PEQ"
        case .veq: return "VEQ"
        case .highShelf: return "HSHV"
        case .highCut: return "HCUT"
        }
    }

    /// Cut filters ignore gain.
    public var usesGain: Bool { self != .lowCut && self != .highCut }
    /// Shelves and cuts ignore Q on the console.
    public var usesQ: Bool { self == .peq || self == .veq }
}

public struct EQBand: Codable, Equatable, Sendable {
    public var type: EQBandType
    /// Hz, 20...20000.
    public var freq: Double
    /// dB, -15...+15.
    public var gain: Double
    /// 0.3...10.
    public var q: Double
    public init(type: EQBandType, freq: Double, gain: Double, q: Double) {
        self.type = type; self.freq = freq; self.gain = gain; self.q = q
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(EQBandType.self, forKey: .type)) ?? .peq
        freq = try c.decode(Double.self, forKey: .freq)
        gain = try c.decode(Double.self, forKey: .gain)
        q = try c.decode(Double.self, forKey: .q)
    }
    private enum CodingKeys: String, CodingKey { case type, freq, gain, q }

    /// The X32's factory band layout, used before the console answers.
    public static let defaults: [EQBand] = [
        EQBand(type: .lowShelf, freq: 120, gain: 0, q: 2),
        EQBand(type: .peq, freq: 500, gain: 0, q: 2),
        EQBand(type: .peq, freq: 2000, gain: 0, q: 2),
        EQBand(type: .highShelf, freq: 10000, gain: 0, q: 2),
    ]
}

/// What the Brain knows about one strip's processing. nil fields have not been read yet.
public struct MixerProcessing: Codable, Equatable, Sendable, Identifiable {
    public var kind: StripKind
    public var index: Int
    /// Digital trim in dB (-18...+18).
    public var trim: Double?
    /// Low cut on (input channels only).
    public var hpfOn: Bool?
    /// Low cut frequency in Hz (20...400, input channels only).
    public var hpfFreq: Double?
    public var eqOn: Bool?
    /// Four bands, band 1 first. Missing bands are not read yet.
    public var bands: [EQBand]?
    public var id: String { "\(kind.rawValue)/\(index)" }

    public init(kind: StripKind, index: Int, trim: Double? = nil, hpfOn: Bool? = nil, hpfFreq: Double? = nil,
                eqOn: Bool? = nil, bands: [EQBand]? = nil) {
        self.kind = kind; self.index = index; self.trim = trim; self.hpfOn = hpfOn; self.hpfFreq = hpfFreq
        self.eqOn = eqOn; self.bands = bands
    }
    private enum CodingKeys: String, CodingKey { case kind, index, trim, hpfOn, hpfFreq, eqOn, bands }
}

public struct MixerProcessingList: Codable, Equatable, Sendable {
    public var strips: [MixerProcessing]
    public init(strips: [MixerProcessing]) { self.strips = strips }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        strips = try c.decode(LossyArray<MixerProcessing>.self, forKey: .strips).elements
    }
}

/// One processing control. Band controls carry `band` 1-4.
public enum ProcessingControl: String, Codable, Equatable, Sendable, CaseIterable {
    case trim
    case hpfOn = "hpf.on"
    case hpfFreq = "hpf.freq"
    case eqOn = "eq.on"
    case eqType = "eq.type"
    case eqFreq = "eq.freq"
    case eqGain = "eq.gain"
    case eqQ = "eq.q"

    public var isBand: Bool { self == .eqType || self == .eqFreq || self == .eqGain || self == .eqQ }
    public var isSwitch: Bool { self == .hpfOn || self == .eqOn }
}

/// Payload of mixer.setProcessing. `value` is dB (trim, eq.gain), Hz (hpf.freq, eq.freq), Q (eq.q),
/// 0/1 (hpf.on, eq.on) or the EQBandType raw value (eq.type).
public struct MixerSetProcessing: Codable, Equatable, Sendable {
    public var kind: StripKind
    public var index: Int
    public var control: ProcessingControl
    public var band: Int?
    public var value: Double
    /// true while a knob is being turned (latest wins, no read-back), false/nil on release.
    public var touch: Bool?
    public init(kind: StripKind, index: Int, control: ProcessingControl, band: Int? = nil, value: Double, touch: Bool? = nil) {
        self.kind = kind; self.index = index; self.control = control; self.band = band; self.value = value; self.touch = touch
    }
}

/// Payload of mixer.inspect: the strip whose processing this client shows ("ch/5", "auxin/2"); nil clears it.
public struct MixerInspect: Codable, Equatable, Sendable {
    public var strip: String?
    public init(strip: String?) { self.strip = strip }
}

/// The console's parameter laws for the processing controls (X32/M32 OSC: linf / logf on a 0...1 float).
public enum X32Processing {
    public struct Law: Sendable {
        public let min: Double
        public let max: Double
        public let log: Bool
        /// Console resolution: number of positions on the 0...1 float.
        public let steps: Int

        public func normalized(_ v: Double) -> Double {
            let c = Swift.min(Swift.max(v, Swift.min(min, max)), Swift.max(min, max))
            let n = log ? Foundation.log(c / min) / Foundation.log(max / min) : (c - min) / (max - min)
            let q = (n * Double(steps - 1)).rounded() / Double(steps - 1)
            return Swift.min(1, Swift.max(0, q))
        }

        public func value(_ n: Double) -> Double {
            let x = Swift.min(1, Swift.max(0, n))
            return log ? min * exp(x * Foundation.log(max / min)) : min + x * (max - min)
        }

        /// Half a console step on the 0...1 float: read-back tolerance.
        public var tolerance: Double { 0.5 / Double(steps - 1) + 1e-4 }
    }

    public static let trim = Law(min: -18, max: 18, log: false, steps: 145)
    public static let hpf = Law(min: 20, max: 400, log: true, steps: 101)
    public static let eqFreq = Law(min: 20, max: 20000, log: true, steps: 201)
    public static let eqGain = Law(min: -15, max: 15, log: false, steps: 121)
    /// Q runs from 10 at 0 to 0.3 at 1.
    public static let eqQ = Law(min: 10, max: 0.3, log: true, steps: 72)

    public static func law(_ c: ProcessingControl) -> Law? {
        switch c {
        case .trim: return trim
        case .hpfFreq: return hpf
        case .eqFreq: return eqFreq
        case .eqGain: return eqGain
        case .eqQ: return eqQ
        case .hpfOn, .eqOn, .eqType: return nil
        }
    }

    /// Strip kinds with processing on this surface. Aux inputs have trim and EQ but no low cut.
    public static func supports(_ kind: StripKind) -> Bool { kind == .ch || kind == .auxin }
    public static func supports(_ kind: StripKind, _ c: ProcessingControl) -> Bool {
        guard supports(kind) else { return false }
        if kind == .auxin && (c == .hpfOn || c == .hpfFreq) { return false }
        return true
    }
    public static let bandRange = 1...4

    // MARK: Labels

    public static func hz(_ f: Double) -> String {
        f >= 1000 ? String(format: f >= 10000 ? "%.0fk" : "%.1fk", f / 1000) : String(format: "%.0f", f)
    }

    public static func db(_ v: Double, plus: Bool = true) -> String {
        let r = (v * 10).rounded() / 10
        if r == 0 { return "0.0" }
        return String(format: plus ? "%+.1f" : "%.1f", r)
    }

    // MARK: Response curve (display only)

    /// Combined magnitude response in dB at `f` Hz: RBJ biquads at 48 kHz for the bands, plus a 12 dB/oct low cut.
    public static func response(at f: Double, bands: [EQBand], eqOn: Bool, hpfOn: Bool, hpfFreq: Double) -> Double {
        var total = 0.0
        if eqOn { for b in bands { total += bandResponse(b, at: f) } }
        if hpfOn { total += highPass(f, fc: hpfFreq, q: 0.707) }
        return total
    }

    public static func bandResponse(_ b: EQBand, at f: Double) -> Double {
        switch b.type {
        case .lowCut: return highPass(f, fc: b.freq, q: 0.707)
        case .highCut: return lowPass(f, fc: b.freq, q: 0.707)
        case .peq, .veq: return peaking(f, fc: b.freq, gain: b.gain, q: max(0.3, b.q))
        case .lowShelf: return shelf(f, fc: b.freq, gain: b.gain, high: false)
        case .highShelf: return shelf(f, fc: b.freq, gain: b.gain, high: true)
        }
    }

    private static let fs = 48_000.0

    private static func mag(_ b: (Double, Double, Double), _ a: (Double, Double, Double), _ f: Double) -> Double {
        let w = 2 * Double.pi * f / fs
        let c1 = cos(w), c2 = cos(2 * w), s1 = sin(w), s2 = sin(2 * w)
        let nr = b.0 + b.1 * c1 + b.2 * c2, ni = -(b.1 * s1 + b.2 * s2)
        let dr = a.0 + a.1 * c1 + a.2 * c2, di = -(a.1 * s1 + a.2 * s2)
        let m = sqrt((nr * nr + ni * ni) / max(1e-12, dr * dr + di * di))
        return 20 * log10(max(1e-9, m))
    }

    private static func peaking(_ f: Double, fc: Double, gain: Double, q: Double) -> Double {
        let A = pow(10, gain / 40), w0 = 2 * Double.pi * min(fc, fs * 0.45) / fs, al = sin(w0) / (2 * q)
        return mag((1 + al * A, -2 * cos(w0), 1 - al * A), (1 + al / A, -2 * cos(w0), 1 - al / A), f)
    }

    private static func shelf(_ f: Double, fc: Double, gain: Double, high: Bool) -> Double {
        let A = pow(10, gain / 40), w0 = 2 * Double.pi * min(fc, fs * 0.45) / fs
        let c = cos(w0), al = sin(w0) / 2 * sqrt(2), s = 2 * sqrt(A) * al
        if high {
            return mag((A * ((A + 1) + (A - 1) * c + s), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - s)),
                       ((A + 1) - (A - 1) * c + s, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - s), f)
        }
        return mag((A * ((A + 1) - (A - 1) * c + s), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - s)),
                   ((A + 1) + (A - 1) * c + s, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - s), f)
    }

    private static func highPass(_ f: Double, fc: Double, q: Double) -> Double {
        let w0 = 2 * Double.pi * min(fc, fs * 0.45) / fs, c = cos(w0), al = sin(w0) / (2 * q)
        return mag(((1 + c) / 2, -(1 + c), (1 + c) / 2), (1 + al, -2 * c, 1 - al), f)
    }

    private static func lowPass(_ f: Double, fc: Double, q: Double) -> Double {
        let w0 = 2 * Double.pi * min(fc, fs * 0.45) / fs, c = cos(w0), al = sin(w0) / (2 * q)
        return mag(((1 - c) / 2, 1 - c, (1 - c) / 2), (1 + al, -2 * c, 1 - al), f)
    }
}

// MARK: ProPresenter live slide image

/// Payload of pp.thumbnail: a JPEG of the live slide, as ProPresenter renders it. Sent on change; nil data clears it.
public struct PPThumbnail: Codable, Equatable, Sendable {
    public var presentationUUID: String?
    public var slideIndex: Int?
    /// Base64 JPEG (about 320-480 px wide). nil = no image for the current slide.
    public var jpeg: String?
    public var capturedMs: Int64
    public init(presentationUUID: String?, slideIndex: Int?, jpeg: String?, capturedMs: Int64 = nowMs()) {
        self.presentationUUID = presentationUUID; self.slideIndex = slideIndex; self.jpeg = jpeg; self.capturedMs = capturedMs
    }
    public var imageData: Data? { jpeg.flatMap { Data(base64Encoded: $0) } }
}
