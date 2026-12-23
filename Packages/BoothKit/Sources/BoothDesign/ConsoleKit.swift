// Digital-console visuals shared by the phone's Mixer surface and the Mac's Audio panel: LED meters with a dB scale,
// fader scale, LCD readouts and scribble strips, rotary knobs, the EQ response curve and the channel processing
// editor (trim, low cut, 4-band EQ). State-free: they take values and closures and own no model.
// Colour rules hold here too: meters run green to amber and never red (red means on air).
import SwiftUI
import BoothProtocol

public enum ConsoleTone {
    /// Inset "glass" behind LCDs and meters.
    public static let glass = Color(hex: BuddyTokens.surfaceInset)
    public static let lcdText = Color(hex: BuddyTokens.neutral200)
    public static let panel = LinearGradient(colors: [Color(hex: BuddyTokens.surface), Color(hex: BuddyTokens.bgPanel)],
                                             startPoint: .top, endPoint: .bottom)
    /// EQ band colours, band 1-4 (never red / green / orange / gold, which carry meaning).
    public static let bands: [Color] = [Color(hex: BuddyTokens.eqBand1), Color(hex: BuddyTokens.eqBand2),
                                        Color(hex: BuddyTokens.eqBand3), Color(hex: BuddyTokens.eqBand4)]
    /// Strip kinds that need their own colour beside the gold input strips.
    public static let auxin = Color(hex: BuddyTokens.eqBand2)
    public static let bus = Color(hex: BuddyTokens.eqBand3)
    /// Dark ink on lit amber / accent keys.
    public static let ink = Theme.Palette.onAccent
    public static func band(_ b: Int) -> Color { bands[(max(1, b) - 1) % bands.count] }
}

// MARK: Meters

/// Meter position (0...1, as the Brain sends it: (dBFS + 60) / 60) for a dBFS value.
public func meterPosition(dbfs: Double) -> Double { min(1, max(0, (dbfs + 60) / 60)) }

/// Segmented LED meter, 0...1 = -60...0 dBFS. Green, then amber from -6 dBFS. Dark (unlit) when stale.
public struct LEDMeter: View {
    let level: Double
    let dark: Bool
    let width: CGFloat
    let segments: Int
    public init(level: Double, dark: Bool = false, width: CGFloat = 6, segments: Int = 24) {
        self.level = level; self.dark = dark; self.width = width; self.segments = segments
    }

    public var body: some View {
        Canvas { ctx, size in
            let n = max(4, segments)
            let gap: CGFloat = 1.5
            let segH = max(1, (size.height - gap * CGFloat(n - 1)) / CGFloat(n))
            let lit = dark ? 0 : Int((max(0, min(1, level)) * Double(n)).rounded(.down))
            let amberFrom = Int(Double(n) * meterPosition(dbfs: -6))
            let softFrom = Int(Double(n) * meterPosition(dbfs: -18))
            for i in 0..<n {
                let y = size.height - CGFloat(i + 1) * segH - CGFloat(i) * gap
                let r = CGRect(x: 0, y: y, width: size.width, height: segH)
                let on = i < lit
                let color: Color = i >= amberFrom ? Theme.Palette.warning
                    : (i >= softFrom ? Color(hex: BuddyTokens.gradeB) : Theme.Palette.ready)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(on ? color : color.opacity(0.09)))
            }
        }
        .frame(width: width)
        .padding(2)
        .background(ConsoleTone.glass, in: RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

/// dBFS marks beside a meter (0, -6, -12, -18, -30, -40, -60).
public struct MeterScale: View {
    public init() {}
    private static let marks: [Int] = [0, -6, -12, -18, -30, -40, -60]
    public var body: some View {
        GeometryReader { g in
            ForEach(Self.marks, id: \.self) { m in
                Text(m == 0 ? "0" : "\(m)")
                    .font(.system(size: 8, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.Palette.text3)
                    .position(x: g.size.width / 2, y: (1 - meterPosition(dbfs: Double(m))) * g.size.height)
            }
        }
        .frame(width: 16)
        .accessibilityHidden(true)
    }
}

// MARK: Fader scale

/// X32 fader scale marks, placed with the console taper. `inset` is the thumb's half height (the travel's ends).
public struct FaderScale: View {
    let inset: CGFloat
    let compact: Bool
    public init(inset: CGFloat, compact: Bool = false) { self.inset = inset; self.compact = compact }
    private var marks: [Double] { compact ? [10, 0, -10, -30, -90] : [10, 5, 0, -5, -10, -20, -30, -50, -90] }

    public var body: some View {
        GeometryReader { g in
            let travel = max(1, g.size.height - inset * 2)
            ForEach(marks, id: \.self) { db in
                let y = inset + (1 - CGFloat(X32Taper.position(db: db))) * travel
                HStack(spacing: 2) {
                    Text(db <= -90 ? "∞" : (db > 0 ? "+\(Int(db))" : "\(Int(db))"))
                        .font(.system(size: 8, weight: db == 0 ? .bold : .medium).monospacedDigit())
                        .foregroundStyle(db == 0 ? Theme.Palette.text : Theme.Palette.text3)
                        .lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Rectangle().fill(db == 0 ? Theme.Palette.text2 : Theme.Palette.hairlineStrong)
                        .frame(width: db == 0 ? 6 : 4, height: 1)
                }
                .frame(width: g.size.width)
                .position(x: g.size.width / 2, y: y)
            }
        }
        .frame(width: 24)
        .accessibilityHidden(true)
    }
}

/// Console fader cap: brushed grey with a white index line.
public struct FaderCap: View {
    let enabled: Bool
    let width: CGFloat
    let height: CGFloat
    public init(enabled: Bool, width: CGFloat = 40, height: CGFloat = 44) {
        self.enabled = enabled; self.width = width; self.height = height
    }
    public var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(LinearGradient(colors: enabled ? [Color(hex: 0x5A606A), Color(hex: 0x2E3238), Color(hex: 0x464B53)]
                                                 : [Color(hex: 0x2A2D33), Color(hex: 0x1E2025)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                VStack(spacing: 4) {
                    Capsule().fill(Color.black.opacity(0.35)).frame(height: 1)
                    Capsule().fill(enabled ? Color.white : Theme.Palette.text3).frame(height: 2)
                    Capsule().fill(Color.black.opacity(0.35)).frame(height: 1)
                }
                .padding(.horizontal, 6)
            }
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
    }
}

/// Backlit console key: dark when off, filled with `color` and dark ink when lit.
public struct ConsoleKey: View {
    let title: String
    let lit: Bool
    let color: Color
    var height: CGFloat = Theme.Size.minTouch
    public init(title: String, lit: Bool, color: Color, height: CGFloat = Theme.Size.minTouch) {
        self.title = title; self.lit = lit; self.color = color; self.height = height
    }

    public var body: some View {
        Text(title)
            .font(.system(size: title.count > 1 ? 11 : 15, weight: .heavy)).kerning(title.count > 1 ? 0.6 : 0)
            .foregroundStyle(lit ? ConsoleTone.ink : Theme.Palette.text2)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(lit ? AnyShapeStyle(LinearGradient(colors: [color, color.opacity(0.82)], startPoint: .top, endPoint: .bottom))
                              : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x24272D), Color(hex: 0x1A1C20)],
                                                             startPoint: .top, endPoint: .bottom)))
            )
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(lit ? Color.white.opacity(0.25) : Theme.Palette.hairlineStrong, lineWidth: 1))
            .shadow(color: lit ? color.opacity(0.45) : .black.opacity(0.4), radius: lit ? 6 : 2, y: lit ? 0 : 1)
    }
}

// MARK: LCD and scribble strip

/// Small inset LCD readout ("-12.5", "+3.0 dB", "120 Hz").
public struct LCDReadout: View {
    let text: String
    let dim: Bool
    let size: CGFloat
    public init(_ text: String, dim: Bool = false, size: CGFloat = 12) { self.text = text; self.dim = dim; self.size = size }
    public var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundStyle(dim ? Theme.Palette.text3 : ConsoleTone.lcdText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity)
            .background(ConsoleTone.glass, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.05), lineWidth: 1))
    }
}

/// Scribble strip: channel label over a lit name panel. Amber edge while soloed, dashed while locked.
public struct ScribbleStrip: View {
    let header: String
    let name: String
    let tint: Color
    let lines: Int
    let locked: Bool
    public init(header: String, name: String, tint: Color = Theme.Palette.accent, lines: Int = 2, locked: Bool = false) {
        self.header = header; self.name = name; self.tint = tint; self.lines = lines; self.locked = locked
    }
    public var body: some View {
        VStack(spacing: 2) {
            Text(header)
                .font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(0.6)
                .foregroundStyle(locked ? Theme.Palette.text3 : tint)
            Text(name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(locked ? Theme.Palette.text2 : Theme.Palette.text)
                .multilineTextAlignment(.center)
                .lineLimit(lines)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.vertical, 4).padding(.horizontal, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [tint.opacity(locked ? 0.04 : 0.16), ConsoleTone.glass],
                                     startPoint: .top, endPoint: .bottom))
        )
        .overlay(alignment: .top) {
            Capsule().fill(locked ? Theme.Palette.text3.opacity(0.4) : tint).frame(height: 2).padding(.horizontal, 8)
        }
    }
}

// MARK: Knob

/// Rotary knob on a 0...1 position (270° sweep). Vertical drag turns it (200 pt full travel, quarter speed with
/// `fine`); double tap returns to `reset`. Reports drag values with touch = true and the final one with touch = false.
public struct RotaryKnob: View {
    let position: Double
    let label: String
    let valueText: String
    let tint: Color
    let bipolar: Bool
    let reset: Double?
    let enabled: Bool
    let size: CGFloat
    let onChange: (_ position: Double, _ touch: Bool) -> Void

    @State private var start: Double?
    @State private var local: Double?
    @State private var releaseToken = 0

    public init(position: Double, label: String, valueText: String, tint: Color = Theme.Palette.accent,
                bipolar: Bool = false, reset: Double? = nil, enabled: Bool = true, size: CGFloat = 44,
                onChange: @escaping (_ position: Double, _ touch: Bool) -> Void) {
        self.position = position; self.label = label; self.valueText = valueText; self.tint = tint
        self.bipolar = bipolar; self.reset = reset; self.enabled = enabled; self.size = size; self.onChange = onChange
    }

    private var shown: Double { min(1, max(0, local ?? position)) }

    public var body: some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9, weight: .bold)).kerning(0.6)
                .foregroundStyle(Theme.Palette.text3)
            dial
                .frame(width: size, height: size)
                .contentShape(Circle().inset(by: -8))
                .gesture(enabled ? drag : nil)
                .onTapGesture(count: 2) {
                    guard enabled, let reset else { return }
                    onChange(reset, false)
                }
            Text(valueText)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(enabled ? ConsoleTone.lcdText : Theme.Palette.text3)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            onChange(min(1, max(0, position + (dir == .increment ? 0.02 : -0.02))), false)
        }
    }

    private var dial: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let lw = max(2.5, s * 0.08)
            let sweep = 0.75
            let from = bipolar ? min(0.375, shown * sweep) : 0
            let to = bipolar ? max(0.375, shown * sweep) : shown * sweep
            ZStack {
                Circle().trim(from: 0, to: sweep)
                    .stroke(Theme.Palette.surface3, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: from, to: to)
                    .stroke(enabled ? tint : Theme.Palette.text3, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle()
                    .fill(LinearGradient(colors: [Color(hex: 0x3A3F47), Color(hex: 0x1B1D22)], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
                    .padding(lw * 1.6)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                Capsule().fill(Color.white)
                    .frame(width: 2, height: s * 0.2)
                    .offset(y: -s * 0.2)
                    .rotationEffect(.degrees(-135 + 270 * shown))
            }
            .frame(width: s, height: s)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if start == nil { start = position }
                let next = min(1, max(0, (start ?? position) - Double(v.translation.height) / 200))
                local = next
                onChange(next, true)
            }
            .onEnded { v in
                let next = min(1, max(0, (start ?? position) - Double(v.translation.height) / 200))
                start = nil
                local = next
                onChange(next, false)
                releaseToken += 1
                let token = releaseToken
                // Hold the released value briefly so the read-back does not flicker the pointer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if releaseToken == token { local = nil } }
            }
    }
}

// MARK: EQ curve

/// Frequency response view: log 20 Hz-20 kHz across, ±18 dB up. Draggable band handles (x = frequency, y = gain)
/// when `onBand` is set.
public struct EQCurveView: View {
    let bands: [EQBand]
    let eqOn: Bool
    let hpfOn: Bool
    let hpfFreq: Double
    let selected: Int?
    let showHandles: Bool
    let onSelect: ((Int) -> Void)?
    let onBand: ((_ band: Int, _ freq: Double, _ gain: Double, _ touch: Bool) -> Void)?

    @State private var dragBand: Int?

    public init(bands: [EQBand], eqOn: Bool, hpfOn: Bool, hpfFreq: Double, selected: Int? = nil, showHandles: Bool = true,
                onSelect: ((Int) -> Void)? = nil,
                onBand: ((_ band: Int, _ freq: Double, _ gain: Double, _ touch: Bool) -> Void)? = nil) {
        self.bands = bands; self.eqOn = eqOn; self.hpfOn = hpfOn; self.hpfFreq = hpfFreq; self.selected = selected
        self.showHandles = showHandles; self.onSelect = onSelect; self.onBand = onBand
    }

    static let range = 18.0
    static func x(_ f: Double, _ w: CGFloat) -> CGFloat { CGFloat(log(max(20, f) / 20) / log(1000)) * w }
    static func f(_ x: CGFloat, _ w: CGFloat) -> Double { 20 * pow(1000, Double(min(1, max(0, x / max(1, w))))) }
    static func y(_ db: Double, _ h: CGFloat) -> CGFloat { h / 2 - CGFloat(max(-range, min(range, db)) / range) * (h / 2 - 4) }
    static func db(_ y: CGFloat, _ h: CGFloat) -> Double { Double((h / 2 - y) / max(1, h / 2 - 4)) * range }

    public var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Canvas { ctx, size in drawGrid(ctx, size); drawCurve(ctx, size) }
                if showHandles {
                    ForEach(Array(bands.enumerated()), id: \.offset) { i, b in
                        let y = b.type.usesGain ? Self.y(b.gain, h) : h / 2
                        Circle()
                            .fill(ConsoleTone.band(i + 1).opacity(selected == i + 1 ? 1 : 0.75))
                            .overlay(Text("\(i + 1)").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.Palette.canvas))
                            .overlay(Circle().stroke(Color.white.opacity(selected == i + 1 ? 0.9 : 0), lineWidth: 2))
                            .frame(width: selected == i + 1 ? 20 : 16, height: selected == i + 1 ? 20 : 16)
                            .position(x: Self.x(b.freq, w), y: y)
                            .opacity(eqOn ? 1 : 0.4)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(onBand == nil ? nil : DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if dragBand == nil { dragBand = nearest(v.startLocation, w, h); if let b = dragBand { onSelect?(b) } }
                    guard let b = dragBand else { return }
                    onBand?(b, Self.f(v.location.x, w), Self.db(v.location.y, h), true)
                }
                .onEnded { v in
                    guard let b = dragBand else { return }
                    dragBand = nil
                    onBand?(b, Self.f(v.location.x, w), Self.db(v.location.y, h), false)
                })
        }
        .background(ConsoleTone.glass, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.Palette.hairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("EQ curve")
        .accessibilityValue(eqOn ? "On" : "Bypassed")
    }

    private func nearest(_ p: CGPoint, _ w: CGFloat, _ h: CGFloat) -> Int? {
        var best: (Int, CGFloat)?
        for (i, b) in bands.enumerated() {
            let y = b.type.usesGain ? Self.y(b.gain, h) : h / 2
            let d = hypot(Self.x(b.freq, w) - p.x, y - p.y)
            if best == nil || d < best!.1 { best = (i + 1, d) }
        }
        return best.map(\.0)
    }

    private func drawGrid(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        for f in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000] {
            let x = Self.x(f, w)
            var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
            ctx.stroke(p, with: .color(.white.opacity(f == 100 || f == 1000 || f == 10000 ? 0.08 : 0.04)), lineWidth: 1)
        }
        for db in [-12.0, -6, 0, 6, 12] {
            let y = Self.y(db, h)
            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(p, with: .color(.white.opacity(db == 0 ? 0.14 : 0.05)), lineWidth: 1)
        }
        for (f, t) in [(100.0, "100"), (1000.0, "1k"), (10000.0, "10k")] {
            ctx.draw(Text(t).font(.system(size: 8, weight: .medium)).foregroundColor(Theme.Palette.text3),
                     at: CGPoint(x: Self.x(f, w) + 2, y: h - 7), anchor: .leading)
        }
        for db in [-12.0, 12] {
            ctx.draw(Text(db > 0 ? "+12" : "-12").font(.system(size: 8, weight: .medium)).foregroundColor(Theme.Palette.text3),
                     at: CGPoint(x: 4, y: Self.y(db, h)), anchor: .leading)
        }
    }

    private func drawCurve(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let n = max(48, Int(w / 3))
        var line = Path()
        for i in 0...n {
            let x = CGFloat(i) / CGFloat(n) * w
            let db = X32Processing.response(at: Self.f(x, w), bands: bands, eqOn: eqOn, hpfOn: hpfOn, hpfFreq: hpfFreq)
            let pt = CGPoint(x: x, y: Self.y(db, h))
            if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
        }
        var fill = line
        fill.addLine(to: CGPoint(x: w, y: h / 2)); fill.addLine(to: CGPoint(x: 0, y: h / 2)); fill.closeSubpath()
        let tint = eqOn || hpfOn ? Theme.Palette.accent : Theme.Palette.text3
        ctx.fill(fill, with: .color(tint.opacity(0.16)))
        ctx.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

// MARK: Processing editor

/// Trim, low cut and 4-band EQ for one strip. `compact` (phone) edits one band at a time; wide (Mac) shows all four.
/// Values arrive in engineering units; `onSet` reports (control, band, value, touch) in the same units.
public struct ProcessingEditor: View {
    let processing: MixerProcessing?
    let hasLowCut: Bool
    let editable: Bool
    let compact: Bool
    let onSet: (_ control: ProcessingControl, _ band: Int?, _ value: Double, _ touch: Bool) -> Void
    @State private var band = 2

    public init(processing: MixerProcessing?, hasLowCut: Bool, editable: Bool, compact: Bool,
                onSet: @escaping (_ control: ProcessingControl, _ band: Int?, _ value: Double, _ touch: Bool) -> Void) {
        self.processing = processing; self.hasLowCut = hasLowCut; self.editable = editable; self.compact = compact
        self.onSet = onSet
    }

    private var bands: [EQBand] { processing?.bands ?? EQBand.defaults }
    private var eqOn: Bool { processing?.eqOn ?? false }
    private var hpfOn: Bool { hasLowCut && (processing?.hpfOn ?? false) }
    private var hpfFreq: Double { processing?.hpfFreq ?? 80 }
    private var loading: Bool { processing == nil }

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 14) {
            inputRow
            EQCurveView(bands: bands, eqOn: eqOn, hpfOn: hpfOn, hpfFreq: hpfFreq, selected: band,
                        onSelect: { band = $0 },
                        onBand: editable ? { b, f, g, touch in
                            onSet(.eqFreq, b, f, touch)
                            if bands[b - 1].type.usesGain { onSet(.eqGain, b, g, touch) }
                        } : nil)
                .frame(height: compact ? 150 : 190)
                .overlay { if loading { ProgressView().controlSize(.small) } }
            if compact {
                bandPicker
                bandControls(band)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(1...4, id: \.self) { b in
                        bandControls(b)
                            .padding(10)
                            .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(b == band ? ConsoleTone.band(b).opacity(0.6) : Theme.Palette.hairline, lineWidth: 1))
                            .onTapGesture { band = b }
                    }
                }
            }
            if !editable {
                Label("View only. Trim and EQ changes need console permission (mixer.processing).", systemImage: "lock.fill")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
        }
        .disabled(loading)
    }

    // MARK: Trim, low cut, EQ switch

    private var inputRow: some View {
        HStack(alignment: .center, spacing: compact ? 14 : 22) {
            let trim = processing?.trim ?? 0
            RotaryKnob(position: X32Processing.trim.normalized(trim), label: "TRIM",
                       valueText: "\(X32Processing.db(trim)) dB", tint: Theme.Palette.text, bipolar: true,
                       reset: 0.5, enabled: editable, size: compact ? 46 : 52) { p, t in
                onSet(.trim, nil, X32Processing.trim.value(p), t)
            }
            if hasLowCut {
                VStack(spacing: 6) {
                    ConsoleToggle("LOW CUT", on: hpfOn, enabled: editable) { onSet(.hpfOn, nil, $0 ? 1 : 0, false) }
                    RotaryKnob(position: X32Processing.hpf.normalized(hpfFreq), label: "FREQ",
                               valueText: "\(X32Processing.hz(hpfFreq)) Hz", tint: Theme.Palette.accent,
                               reset: X32Processing.hpf.normalized(80), enabled: editable && hpfOn, size: compact ? 38 : 42) { p, t in
                        onSet(.hpfFreq, nil, X32Processing.hpf.value(p), t)
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                ConsoleToggle("EQ", on: eqOn, enabled: editable) { onSet(.eqOn, nil, $0 ? 1 : 0, false) }
                if editable && eqOn {
                    Button("Flatten") { for b in 1...4 where bands[b - 1].type.usesGain { onSet(.eqGain, b, 0, false) } }
                        .buttonStyle(.plain)
                        .font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                }
            }
        }
    }

    // MARK: Bands

    private var bandPicker: some View {
        HStack(spacing: 6) {
            ForEach(1...4, id: \.self) { b in
                let sel = b == band
                Button { band = b } label: {
                    VStack(spacing: 1) {
                        Text("BAND \(b)").font(.system(size: 10, weight: .bold)).kerning(0.5)
                        Text(bands[b - 1].type.short).font(.system(size: 9, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(sel ? Theme.Palette.canvas : ConsoleTone.band(b))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(sel ? ConsoleTone.band(b) : ConsoleTone.band(b).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(sel ? .isSelected : [])
            }
        }
    }

    private func bandControls(_ b: Int) -> some View {
        let e = bands[b - 1]
        let tint = ConsoleTone.band(b)
        return VStack(spacing: 10) {
            HStack {
                if !compact {
                    Text("BAND \(b)").font(.system(size: 10, weight: .bold)).kerning(0.6).foregroundStyle(tint)
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(EQBandType.allCases) { t in
                        Button { onSet(.eqType, b, Double(t.rawValue), false) } label: {
                            if t == e.type { Label(t.short, systemImage: "checkmark") } else { Text(t.short) }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(e.type.short).font(.system(size: 11, weight: .bold, design: .monospaced))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(tint.opacity(0.12), in: Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(!editable)
            }
            HStack(spacing: compact ? 18 : 8) {
                RotaryKnob(position: X32Processing.eqFreq.normalized(e.freq), label: "FREQ",
                           valueText: X32Processing.hz(e.freq), tint: tint, enabled: editable, size: compact ? 46 : 38) { p, t in
                    onSet(.eqFreq, b, X32Processing.eqFreq.value(p), t)
                }
                RotaryKnob(position: X32Processing.eqGain.normalized(e.gain), label: "GAIN",
                           valueText: X32Processing.db(e.gain), tint: tint, bipolar: true, reset: 0.5,
                           enabled: editable && e.type.usesGain, size: compact ? 46 : 38) { p, t in
                    onSet(.eqGain, b, X32Processing.eqGain.value(p), t)
                }
                RotaryKnob(position: X32Processing.eqQ.normalized(e.q), label: "Q",
                           valueText: String(format: "%.1f", e.q), tint: tint,
                           reset: X32Processing.eqQ.normalized(2), enabled: editable && e.type.usesQ,
                           size: compact ? 46 : 38) { p, t in
                    onSet(.eqQ, b, X32Processing.eqQ.value(p), t)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Lit push-button switch ("EQ", "LOW CUT"). Accent when on.
public struct ConsoleToggle: View {
    let title: String
    let on: Bool
    let enabled: Bool
    let action: (Bool) -> Void
    public init(_ title: String, on: Bool, enabled: Bool = true, action: @escaping (Bool) -> Void) {
        self.title = title; self.on = on; self.enabled = enabled; self.action = action
    }
    public var body: some View {
        Button { action(!on) } label: {
            HStack(spacing: 5) {
                Circle().fill(on ? Theme.Palette.accent : Theme.Palette.surface3).frame(width: 6, height: 6)
                    .shadow(color: on ? Theme.Palette.accent : .clear, radius: 3)
                Text(title).font(.system(size: 10, weight: .bold)).kerning(0.6)
            }
            .foregroundStyle(on ? Theme.Palette.text : Theme.Palette.text2)
            .padding(.horizontal, 10).frame(minHeight: 28)
            .background(on ? Theme.Palette.accentSoft : Theme.Palette.surface2, in: Capsule())
            .overlay(Capsule().stroke(on ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// Tiny response preview for a strip (no handles, no interaction).
public struct EQThumbnail: View {
    let processing: MixerProcessing?
    let hasLowCut: Bool
    public init(processing: MixerProcessing?, hasLowCut: Bool) { self.processing = processing; self.hasLowCut = hasLowCut }
    public var body: some View {
        EQCurveView(bands: processing?.bands ?? EQBand.defaults, eqOn: processing?.eqOn ?? false,
                    hpfOn: hasLowCut && (processing?.hpfOn ?? false), hpfFreq: processing?.hpfFreq ?? 80, showHandles: false)
    }
}

// MARK: Live slide screen

/// A 16:9 "program screen" for the live ProPresenter slide: the real image when there is one, else the slide text
/// on black, with a LIVE tag. `image` is the decoded thumbnail.
public struct SlideScreen: View {
    let image: Image?
    let text: String?
    let caption: String?
    let live: Bool
    public init(image: Image?, text: String?, caption: String? = nil, live: Bool = true) {
        self.image = image; self.text = text; self.caption = caption; self.live = live
    }
    public var body: some View {
        ZStack {
            Color.black
            if let image {
                image.resizable().aspectRatio(contentMode: .fit)
            } else if let text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .padding(14)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "rectangle.on.rectangle.slash").font(.system(size: 22))
                    Text("No slide").font(Theme.Font.footnote)
                }
                .foregroundStyle(Theme.Palette.text3)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if live {
                Text("LIVE")
                    .font(.system(size: 9, weight: .heavy)).kerning(0.8)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.Palette.live, in: RoundedRectangle(cornerRadius: 4))
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let caption {
                Text(caption).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(live ? Theme.Palette.live.opacity(0.55) : Theme.Palette.hairlineStrong, lineWidth: live ? 1.5 : 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(live ? "Live slide" : "Slide")
        .accessibilityValue(text ?? (image == nil ? "None" : "Image"))
    }
}
