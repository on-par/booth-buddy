// Lights tab (LX lane). S0 stub: cue tiles with the honest "sent, unconfirmed" label.
import SwiftUI
import BoothDesign

public struct LightsPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Lights", sim: store.isSim("lighting")) { LightsCompact(store: store) }
    }
}

public struct LightsCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let l = store.snapshot.lighting
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: Theme.Space.xs) {
            ForEach(l.cues) { cue in
                CueTile(cue.name, subtitle: cue.subtitle,
                        sentLabel: l.lastCueId == cue.id ? "sent \(clockText(l.lastSentMs)) · unconfirmed" : nil) {
                    Task { await store.fireCue(cue.id) }
                }
            }
        }
    }
}
