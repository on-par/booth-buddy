// On PAR booth design tokens (Pixel's mockups). Shared by the iPhone app and the Brain app.
// Colour means state: red = on air only, green = ready/open, amber = muted/issue, accent = you-are-here/comms.
import SwiftUI

public enum Theme {
    public enum Palette {
        public static let canvas = Color(hex: 0x0A0B0D)
        public static let surface = Color(hex: 0x14161A)
        public static let surface2 = Color(hex: 0x1C1F24)
        public static let surface3 = Color(hex: 0x252930)
        public static let hairline = Color.white.opacity(0.07)
        public static let hairlineStrong = Color.white.opacity(0.12)
        public static let text = Color(hex: 0xF3F4F6)
        public static let text2 = Color(hex: 0xA3A9B3)
        public static let text3 = Color(hex: 0x6C727C)
        public static let accent = Color(hex: 0x8AA6FF)
        public static let accentSoft = Color(hex: 0x8AA6FF).opacity(0.14)
        public static let accentLine = Color(hex: 0x8AA6FF).opacity(0.45)
        public static let live = Color(hex: 0xFF453A)
        public static let ready = Color(hex: 0x30D158)
        public static let warning = Color(hex: 0xFFB340)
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
        public static let card: CGFloat = 20
        public static let tile: CGFloat = 14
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
