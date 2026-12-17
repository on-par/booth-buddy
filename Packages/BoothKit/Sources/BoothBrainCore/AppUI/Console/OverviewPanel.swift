// Overview tab (DASH lane). S0 stub: grid of every lane's compact view.
import SwiftUI
import BoothDesign

public struct OverviewPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: Theme.Space.s)], spacing: Theme.Space.s) {
                CompactCard("Service") { ServiceCompact(store: store) }
                CompactCard("Slides") { SlidesCompact(store: store) }
                CompactCard("Audio") { MixerCompact(store: store) }
                CompactCard("Switcher") { SwitcherCompact(store: store) }
                CompactCard("Lights") { LightsCompact(store: store) }
                CompactCard("Comms") { CommsCompact(store: store) }
            }
            .padding(Theme.Space.m)
        }
    }
}
