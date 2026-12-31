// Native output route picker (AVRoutePickerView): wired 3.5 mm / USB-C / Lightning headphones and IEMs, Bluetooth
// headphones and IEMs, or the iPhone. Audio only (prioritizesVideoDevices = false).
import SwiftUI
import BoothDesign
import BoothSupport
#if os(iOS)
import AVKit
import UIKit

struct RoutePickerButton: UIViewRepresentable {
    var tint: Color

    /// The most recently shown picker, so a confirmation dialog can open it ("Connect Headphones / IEMs").
    nonisolated(unsafe) private static weak var current: AVRoutePickerView?

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.backgroundColor = .clear
        apply(v)
        Self.current = v
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {
        apply(v)
        Self.current = v
    }

    private func apply(_ v: AVRoutePickerView) {
        let c = UIColor(tint)
        v.tintColor = c
        v.activeTintColor = UIColor(Theme.Palette.accent)
    }

    /// Opens the system route list by tapping the picker's own button. Logs and does nothing if it is not on screen.
    static func presentPicker() {
        guard let v = current, v.window != nil else {
            Log("RoutePicker").debug("route picker present skipped reason=not_on_screen")
            return
        }
        guard let b = v.subviews.compactMap({ $0 as? UIButton }).first else {
            Log("RoutePicker").debug("route picker present skipped reason=no_button")
            return
        }
        b.sendActions(for: .touchUpInside)
    }
}
#else
struct RoutePickerButton: View {
    var tint: Color
    var body: some View { EmptyView() }
    static func presentPicker() {}
}
#endif
