// Devices tab (CFG lane). S0 stub: read-only device health list.
import SwiftUI
import BoothDesign

public struct DevicesPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Devices") { DevicesCompact(store: store) }
    }
}

public struct DevicesCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        ForEach(store.devices) { d in
            HStack {
                HealthChip(d.id, tone: HealthTone(rawValue: d.state.rawValue) ?? .offline, sim: d.mode == .sim)
                Text(d.detail ?? "").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                Spacer()
                Text(d.mode.rawValue).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
            }
        }
    }
}
