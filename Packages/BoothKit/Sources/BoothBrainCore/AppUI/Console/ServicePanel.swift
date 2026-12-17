// Service tab (PCO lane). S0 stub: rundown with current item, advance next/previous.
import SwiftUI
import BoothDesign

public struct ServicePanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Service", sim: store.isSim("pco"), stale: store.isStale("pco", after: 120)) {
            ServiceCompact(store: store)
            ForEach(store.snapshot.pco.items) { item in
                HStack {
                    Text(item.title).foregroundStyle(item.status == .current ? Theme.Palette.accent : Theme.Palette.text)
                    Spacer()
                    Text(item.status.rawValue).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
                }
            }
        }
    }
}

public struct ServiceCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let pco = store.snapshot.pco
        let current = pco.items.first { $0.id == pco.currentItemId }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(pco.serviceLabel).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
            Text(current?.title ?? "—").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
            HStack {
                Button("Previous item") { Task { await store.advancePlan(.previous) } }
                Button("Next item") { Task { await store.advancePlan(.next) } }
            }
        }
    }
}
