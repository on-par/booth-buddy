// Status bar (DASH lane). S0 stub: role, connection, health chips, ON AIR pill.
import SwiftUI
import BoothDesign

public struct StatusBar: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        HStack(spacing: Theme.Space.xs) {
            TagPill(store.isLocalHost ? "HOST" : "REMOTE", color: Theme.Palette.accent, filled: true)
            Text(store.brainName).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
            Text(connectionText).font(Theme.Font.caption).foregroundStyle(store.isConnected ? Theme.Palette.text2 : Theme.Palette.warning)
            if store.isLocalHost { Text("Code \(BrainRuntime.shared.pairingCode)").font(Theme.Font.caption.monospacedDigit()).foregroundStyle(Theme.Palette.text2) }
            Spacer()
            ForEach(store.devices) { d in
                HealthChip(d.id, tone: HealthTone(rawValue: d.state.rawValue) ?? .offline, sim: d.mode == .sim)
            }
            if store.onAir { TagPill("ON AIR", color: Theme.Palette.live, filled: true) }
        }
        .padding(.horizontal, Theme.Space.s).padding(.vertical, Theme.Space.xs)
        .background(Theme.Palette.surface)
    }

    private var connectionText: String {
        switch store.connection {
        case .live: return "connected"
        case .connecting: return "connecting…"
        case .disconnected(let r): return "disconnected (\(r))"
        case .rejected(let r): return "rejected (\(r.rawValue))"
        }
    }
}
