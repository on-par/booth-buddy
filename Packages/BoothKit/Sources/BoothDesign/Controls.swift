// State-free controls shared by the Mac console and the phone. They take values and closures; they own no model.
// Colour rules: red only for on-air / program tally, green = ok/preview, amber = degraded/attention, grey = off.
import SwiftUI

/// Health words a chip can show. Mirrors the wire DeviceHealth plus `sim`.
public enum HealthTone: String, Sendable, CaseIterable {
    case ok, degraded, offline, unconfirmed, disabled, sim

    public var color: Color {
        switch self {
        case .ok: return Theme.Palette.ready
        case .degraded, .unconfirmed: return Theme.Palette.warning
        case .offline: return Theme.Palette.text3
        case .disabled: return Theme.Palette.text3.opacity(0.6)
        case .sim: return Theme.Palette.accent
        }
    }
}

/// Small device health chip: dot + name (+ SIM tag).
public struct HealthChip: View {
    let label: String
    let tone: HealthTone
    let sim: Bool
    public init(_ label: String, tone: HealthTone, sim: Bool = false) { self.label = label; self.tone = tone; self.sim = sim }
    public var body: some View {
        HStack(spacing: 6) {
            StatusDot(tone.color)
            Text(label).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
            if sim { Text("SIM").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.Palette.accent) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Theme.Palette.surface2))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(tone.rawValue)\(sim ? " simulated" : "")")
    }
}

/// Vertical level meter, 0...1. Green to amber; never red (red is reserved for on-air).
public struct VerticalMeter: View {
    let level: Double
    let width: CGFloat
    public init(level: Double, width: CGFloat = 6) { self.level = level; self.width = width }
    public var body: some View {
        GeometryReader { g in
            let h = g.size.height * CGFloat(max(0, min(1, level)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.Palette.surface3)
                RoundedRectangle(cornerRadius: 2)
                    .fill(level > 0.85 ? Theme.Palette.warning : Theme.Palette.ready)
                    .frame(height: h)
            }
        }
        .frame(width: width)
        .accessibilityHidden(true)
    }
}

/// Vertical fader 0...1. Reports every drag value with touch=true and the final value with touch=false.
public struct FaderSlider: View {
    let value: Double
    let disabled: Bool
    let onChange: (_ value: Double, _ touch: Bool) -> Void
    @GestureState private var dragging = false

    public init(value: Double, disabled: Bool = false, onChange: @escaping (_ value: Double, _ touch: Bool) -> Void) {
        self.value = value; self.disabled = disabled; self.onChange = onChange
    }

    public var body: some View {
        GeometryReader { g in
            let h = max(1, g.size.height - 16)
            let y = (1 - CGFloat(max(0, min(1, value)))) * h
            ZStack(alignment: .top) {
                Capsule().fill(Theme.Palette.surface3).frame(width: 4).frame(maxWidth: .infinity)
                RoundedRectangle(cornerRadius: 3)
                    .fill(disabled ? Theme.Palette.surface3 : Theme.Palette.text)
                    .frame(width: 28, height: 16)
                    .offset(y: y)
            }
            .contentShape(Rectangle())
            .gesture(disabled ? nil : DragGesture(minimumDistance: 0)
                .updating($dragging) { _, s, _ in s = true }
                .onChanged { v in onChange(Self.value(at: v.location.y, height: h), true) }
                .onEnded { v in onChange(Self.value(at: v.location.y, height: h), false) })
        }
        .frame(width: 36)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityElement()
        .accessibilityLabel("Fader")
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { dir in
            guard !disabled else { return }
            let step = dir == .increment ? 0.05 : -0.05
            onChange(max(0, min(1, value + step)), false)
        }
    }

    static func value(at y: CGFloat, height: CGFloat) -> Double { Double(max(0, min(1, 1 - (y - 8) / height))) }
}

public enum Tally: Sendable { case none, preview, program }

/// Switcher input tile. Program = red (on air), preview = green.
public struct TallyTile: View {
    let title: String
    let subtitle: String?
    let tally: Tally
    let disabled: Bool
    let action: () -> Void
    public init(_ title: String, subtitle: String? = nil, tally: Tally, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.subtitle = subtitle; self.tally = tally; self.disabled = disabled; self.action = action
    }
    private var color: Color {
        switch tally { case .program: return Theme.Palette.live; case .preview: return Theme.Palette.ready; case .none: return Theme.Palette.hairlineStrong }
    }
    public var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                if let subtitle { Text(subtitle).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile).fill(Theme.Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile).stroke(color, lineWidth: tally == .none ? 1 : 3))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel("\(title)\(tally == .program ? ", on program" : tally == .preview ? ", on preview" : "")")
    }
}

/// Fires only after being held for `seconds`. For stream stop and other hard-to-undo actions.
public struct HoldToConfirmButton: View {
    let title: String
    let seconds: Double
    let disabled: Bool
    let action: () -> Void
    @GestureState private var holding = false
    public init(_ title: String, seconds: Double = 1.5, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.seconds = seconds; self.disabled = disabled; self.action = action
    }
    public var body: some View {
        Text(holding ? "Keep holding…" : "Hold: \(title)")
            .font(Theme.Font.headline)
            .foregroundStyle(Theme.Palette.text)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.tile).fill(Theme.Palette.surface2)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: Theme.Radius.tile).fill(Theme.Palette.warning.opacity(0.35))
                                .frame(width: holding ? g.size.width : 0)
                                .animation(holding ? .linear(duration: seconds) : .none, value: holding)
                        }
                    }
            )
            .opacity(disabled ? 0.5 : 1)
            .gesture(disabled ? nil : LongPressGesture(minimumDuration: seconds)
                .updating($holding) { v, s, _ in s = v }
                .onEnded { _ in action() })
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityHint("Hold to confirm")
            .accessibilityAction { if !disabled { action() } }
    }
}

/// Arm / disarm switch for live control. Armed shows amber, never red.
public struct ArmToggle: View {
    let label: String
    let armed: Bool
    let disabled: Bool
    let onChange: (Bool) -> Void
    public init(_ label: String, armed: Bool, disabled: Bool = false, onChange: @escaping (Bool) -> Void) {
        self.label = label; self.armed = armed; self.disabled = disabled; self.onChange = onChange
    }
    public var body: some View {
        Button { onChange(!armed) } label: {
            HStack(spacing: 6) {
                Image(systemName: armed ? "lock.open.fill" : "lock.fill")
                Text(armed ? "\(label): Armed" : "\(label): Safe")
            }
            .font(Theme.Font.label)
            .foregroundStyle(armed ? Theme.Palette.canvas : Theme.Palette.text2)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(armed ? Theme.Palette.warning : Theme.Palette.surface2))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel("\(label) \(armed ? "armed" : "safe")")
    }
}

/// Lighting cue tile. `sentLabel` is the honest status, e.g. "sent 10:42:07 · unconfirmed".
public struct CueTile: View {
    let name: String
    let subtitle: String?
    let sentLabel: String?
    let disabled: Bool
    let action: () -> Void
    public init(_ name: String, subtitle: String? = nil, sentLabel: String? = nil, disabled: Bool = false,
                action: @escaping () -> Void) {
        self.name = name; self.subtitle = subtitle; self.sentLabel = sentLabel; self.disabled = disabled; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                if let subtitle { Text(subtitle).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2) }
                if let sentLabel { Text(sentLabel).font(Theme.Font.caption).foregroundStyle(Theme.Palette.warning) }
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile).fill(Theme.Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile)
                .stroke(sentLabel == nil ? Theme.Palette.hairline : Theme.Palette.accentLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}
