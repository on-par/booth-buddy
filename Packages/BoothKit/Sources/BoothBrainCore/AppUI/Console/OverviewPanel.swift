// Overview tab: every lane's compact view on one adaptive grid. Cards dim when their area goes stale.
import SwiftUI
import BoothDesign

public struct OverviewPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        ScrollView {
            // Re-checks staleness once a second (it depends on time passing, not only on new messages).
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let offline = !store.isConnected
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: Theme.Space.s)], spacing: Theme.Space.s) {
                    CompactCard("Service", stale: offline) { ServiceCompact(store: store) }
                    CompactCard("Slides", stale: offline) { SlidesCompact(store: store) }
                    CompactCard("Audio", stale: store.isStale("meters", after: 5)) { MixerCompact(store: store) }
                    CompactCard("Switcher", stale: store.isStale("atem", after: 10)) { SwitcherCompact(store: store) }
                    CompactCard("Lights", stale: offline) { LightsCompact(store: store) }
                    CompactCard("Comms", stale: offline) { CommsCompact(store: store) }
                    CompactCard("Devices", stale: offline) { DevicesCompact(store: store) }
                }
            }
            .padding(Theme.Space.m)
        }
    }
}
