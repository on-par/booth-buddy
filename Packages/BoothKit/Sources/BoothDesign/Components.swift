// Shared booth components. Keep these small and state-free.
import SwiftUI

/// Grouped surface card (radius 20, hairline border).
public struct Card<Content: View>: View {
    private let padding: CGFloat
    private let content: Content
    public init(padding: CGFloat = Theme.Space.s, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Palette.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .stroke(Theme.Palette.hairline, lineWidth: 1))
    }
}

/// Small uppercase label on the left, optional trailing text and chevron.
public struct SectionHeader: View {
    let title: String
    let trailing: String?
    let chevron: Bool
    public init(_ title: String, trailing: String? = nil, chevron: Bool = false) {
        self.title = title; self.trailing = trailing; self.chevron = chevron
    }
    public var body: some View {
        HStack(spacing: Theme.Space.xxs) {
            Text(title.uppercased())
                .font(Theme.Font.label)
                .kerning(1.0)
                .foregroundStyle(Theme.Palette.text3)
            Spacer(minLength: Theme.Space.xs)
            if let trailing {
                Text(trailing).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.Palette.text3)
            }
        }
        .padding(.horizontal, Theme.Space.xxs)
    }
}

public struct StatusDot: View {
    let color: Color
    let size: CGFloat
    public init(_ color: Color, size: CGFloat = 8) { self.color = color; self.size = size }
    public var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

/// Neutral capsule pill (selectable).
public struct Pill: View {
    let title: String
    let systemImage: String?
    let selected: Bool
    public init(_ title: String, systemImage: String? = nil, selected: Bool = false) {
        self.title = title; self.systemImage = systemImage; self.selected = selected
    }
    public var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title).lineLimit(1)
        }
        .font(Theme.Font.callout.weight(.medium))
        .foregroundStyle(selected ? Theme.Palette.accent : Theme.Palette.text)
        .padding(.horizontal, Theme.Space.s)
        .frame(minHeight: Theme.Size.minTouch)
        .background(selected ? Theme.Palette.accentSoft : Theme.Palette.surface2, in: Capsule())
        .overlay(Capsule().stroke(selected ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
    }
}

/// Small coloured tag such as ISSUE, MOMENT, STREAM, REC.
public struct TagPill: View {
    let text: String
    let color: Color
    let filled: Bool
    public init(_ text: String, color: Color, filled: Bool = false) {
        self.text = text; self.color = color; self.filled = filled
    }
    public var body: some View {
        Text(text.uppercased())
            .font(Theme.Font.caption)
            .kerning(0.6)
            .foregroundStyle(filled ? (color == Theme.Palette.live ? Color.white : Theme.Palette.onAccent) : color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(filled ? color : color.opacity(0.16), in: Capsule())
    }
}

/// Segmented level meter (green / amber / red). `level` is 0...1.
public struct MeterBar: View {
    let level: Double
    let segments: Int
    public init(level: Double, segments: Int = 16) { self.level = level; self.segments = segments }
    public var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let lit = Double(i) < level * Double(segments)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(lit ? color(for: i) : Theme.Palette.surface3)
                    .frame(minWidth: 2, idealWidth: 5, maxWidth: 6, minHeight: 16, maxHeight: 16)
            }
        }
        .accessibilityLabel("Level \(Int(level * 100)) percent")
    }
    private func color(for i: Int) -> Color {
        let f = Double(i) / Double(segments)
        if f >= 0.88 { return Theme.Palette.live }
        if f >= 0.7 { return Theme.Palette.warning }
        return Theme.Palette.ready
    }
}

/// Gold primary action pill (Advance, Hold to Talk, Log Moment).
public struct PrimaryPillButton: View {
    let title: String
    let systemImage: String?
    let fullWidth: Bool
    let action: () -> Void
    public init(_ title: String, systemImage: String? = nil, fullWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.fullWidth = fullWidth; self.action = action
    }
    public var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.xs) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(Theme.Font.headline)
            .foregroundStyle(Theme.Palette.onAccent)
            .padding(.horizontal, Theme.Space.m)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: Theme.Size.advance)
            .background(Theme.Palette.accent, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Gold main button for the Mac's forms and sheets, where the system's prominent style would put white text on gold.
public struct ProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.label)
            .foregroundStyle(Theme.Palette.onAccent)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Theme.Palette.accent, in: RoundedRectangle(cornerRadius: BuddyTokens.radiusSm, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// Booth canvas background modifier.
public extension View {
    func boothCanvas() -> some View {
        self.background(Theme.Palette.canvas.ignoresSafeArea())
    }
}
