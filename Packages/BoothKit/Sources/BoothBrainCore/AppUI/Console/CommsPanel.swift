// Comms tab (DASH lane). S0 stub: talkback status + Kill talkback, recent chat.
import SwiftUI
import BoothDesign

public struct CommsPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Comms") { CommsCompact(store: store) }
    }
}

public struct CommsCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let ptt = store.snapshot.ptt
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack {
                Text(store.onAir ? "ON AIR: \(ptt.holderName ?? "?") → \(ptt.targetId ?? "?")" : "Talkback \(ptt.state.rawValue)")
                    .font(Theme.Font.headline)
                    .foregroundStyle(store.onAir ? Theme.Palette.live : Theme.Palette.text)
                Spacer()
                Button("Kill talkback") { Task { await store.killTalkback() } }
                    .disabled(ptt.state == .idle)
            }
            ForEach((store.chats["booth"] ?? []).suffix(4)) { m in
                Text("\(m.fromName): \(m.text)").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            }
        }
    }
}
