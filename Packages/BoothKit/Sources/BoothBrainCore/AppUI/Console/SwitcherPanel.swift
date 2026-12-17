// Switcher tab (ATEM lane). S0 stub: read-only program/preview tally.
import SwiftUI
import BoothDesign

public struct SwitcherPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Switcher", sim: store.isSim("atem"), stale: store.isStale("atem", after: 10)) { SwitcherCompact(store: store) }
    }
}

public struct SwitcherCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let a = store.snapshot.atem
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: Theme.Space.xs) {
            ForEach(a.inputs) { input in
                TallyTile(input.shortName, subtitle: input.longName,
                          tally: a.programInput == input.id ? .program : (a.previewInput == input.id ? .preview : .none),
                          disabled: true) {}
            }
        }
    }
}
