// Lane K. Haptic feedback helpers, UIKit only.
import Foundation
#if canImport(UIKit)
import UIKit
#endif

public enum Haptics {
    public static func light() {
        #if canImport(UIKit) && !os(watchOS)
        onMain { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        #endif
    }

    public static func heavy() {
        #if canImport(UIKit) && !os(watchOS)
        onMain { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
        #endif
    }

    public static func error() {
        #if canImport(UIKit) && !os(watchOS)
        onMain { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        #endif
    }

    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
