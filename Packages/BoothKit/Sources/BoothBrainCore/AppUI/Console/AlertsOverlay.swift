// Alerts overlay (DASH lane). S0 stub: newest three alerts, dismissable.
import SwiftUI
import BoothDesign

public struct AlertsOverlay: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(store.alerts.prefix(3)) { a in
                HStack {
                    Text(a.text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text)
                    Button { store.dismissAlert(a.id) } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(a.level == .critical ? Theme.Palette.live.opacity(0.85) : Theme.Palette.surface3))
            }
        }
        .padding(Theme.Space.s)
        .frame(maxWidth: 420, alignment: .trailing)
    }
}
