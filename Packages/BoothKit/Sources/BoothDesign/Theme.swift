// Booth design tokens. Shared by the iPhone app and the Brain app. Colours and corners come from BuddyTokens, the look
// all the Buddy apps share; add colours there or in this module, never in a screen (scripts/check-design.sh).
// Colour means state: red = on air only, green = ready/open, orange = muted/issue, gold = you-are-here/comms/main action.
import SwiftUI

public enum Theme {
    public enum Palette {
        public static let canvas = Color(hex: BuddyTokens.bgApp)
        public static let surface = Color(hex: BuddyTokens.bgPanel2)
        public static let surface2 = Color(hex: BuddyTokens.surface)
        public static let surface3 = Color(hex: BuddyTokens.surfaceRaised)
        public static let hairline = Color.white.opacity(0.07)
        public static let hairlineStrong = Color.white.opacity(0.12)
        public static let text = Color(hex: BuddyTokens.textPrimary)
        public static let text2 = Color(hex: BuddyTokens.textSecondary)
        public static let text3 = Color(hex: BuddyTokens.textTertiary)
        public static let accent = Color(hex: BuddyTokens.accent)
        public static let accentSoft = accent.opacity(BuddyTokens.goldTintOpacity)
        public static let accentLine = accent.opacity(BuddyTokens.goldLineOpacity)
        /// Dark ink on anything filled with accent or warning.
        public static let onAccent = Color(hex: BuddyTokens.textOnAccent)
        public static let live = Color(hex: BuddyTokens.issue500)
        public static let ready = Color(hex: BuddyTokens.good500)
        public static let warning = Color(hex: BuddyTokens.check500)
    }

    public enum Space {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 16
        public static let m: CGFloat = 24
        public static let l: CGFloat = 32
        public static let xl: CGFloat = 40
        public static let xxl: CGFloat = 48
        public static let gutter: CGFloat = 16
    }

    public enum Radius {
        public static let card: CGFloat = BuddyTokens.radiusXl
        public static let tile: CGFloat = BuddyTokens.radiusLg
    }

    public enum Size {
        public static let minTouch: CGFloat = 44
        public static let advance: CGFloat = 50
        public static let commsBar: CGFloat = 60
    }

    public enum Font {
        public static let hero = SwiftUI.Font.system(size: 64, weight: .bold).monospacedDigit()
        public static let largeTitle = SwiftUI.Font.system(size: 34, weight: .bold)
        public static let title = SwiftUI.Font.system(size: 22, weight: .bold)
        public static let headline = SwiftUI.Font.system(size: 17, weight: .semibold)
        public static let body = SwiftUI.Font.system(size: 17)
        public static let callout = SwiftUI.Font.system(size: 15)
        public static let footnote = SwiftUI.Font.system(size: 13)
        public static let caption = SwiftUI.Font.system(size: 11, weight: .semibold)
        /// Small uppercase section labels.
        public static let label = SwiftUI.Font.system(size: 13, weight: .semibold)
    }
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}
