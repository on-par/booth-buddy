// Alerts overlay: newest first, top-right. Critical stays until dismissed; info/warn leave after 8 s.
// Critical uses strong amber, never red (red is reserved for on-air).
import SwiftUI
import BoothDesign

public struct AlertsOverlay: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    private static let autoDismissSec: TimeInterval = 8

    public var body: some View {
        VStack(alignment: .trailing, spacing: Theme.Space.xxs) {
            ForEach(store.alerts.prefix(4)) { a in
                row(a)
                    .task(id: a.id) {
                        guard a.level != .critical else { return }
                        let wait = max(0, Self.autoDismissSec - Date().timeIntervalSince(a.at))
                        try? await Task.sleep(for: .seconds(wait))
                        if Task.isCancelled { return }   // row left the screen; it is re-armed if it comes back
                        store.dismissAlert(a.id)
                    }
            }
        }
        .padding(Theme.Space.s)
        .padding(.top, Theme.Space.xl)   // clear the status bar so ON AIR is never covered
        .frame(maxWidth: 440, alignment: .trailing)
    }

    private func row(_ a: ConsoleAlert) -> some View {
        let critical = a.level == .critical
        let fg = critical ? Theme.Palette.canvas : Theme.Palette.text
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Image(systemName: critical ? "exclamationmark.octagon.fill" : a.level == .warn ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(critical ? fg : a.level == .warn ? Theme.Palette.warning : Theme.Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.text).font(critical ? Theme.Font.label : Theme.Font.footnote).foregroundStyle(fg)
                Text(a.at, format: .dateTime.hour().minute().second())
                    .font(Theme.Font.caption.monospacedDigit()).foregroundStyle(fg.opacity(0.7))
            }
            Button { store.dismissAlert(a.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(fg)
                .help("Dismiss")
                .accessibilityLabel("Dismiss alert")
        }
        .padding(Theme.Space.xs)
        .background(RoundedRectangle(cornerRadius: 8).fill(critical ? Theme.Palette.warning : Theme.Palette.surface3))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(a.level == .warn ? Theme.Palette.warning.opacity(0.6) : Theme.Palette.hairlineStrong))
    }
}
