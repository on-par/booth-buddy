// Slides tab (PP lane). S0 stub: current/next slide, next/previous, stage message.
import SwiftUI
import BoothDesign

public struct SlidesPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Slides", sim: store.isSim("propresenter"), stale: store.isStale("pp", after: 60)) {
            SlidesCompact(store: store)
        }
    }
}

public struct SlidesCompact: View {
    let store: ConsoleStore
    @State private var stage = ""
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let pp = store.snapshot.pp
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(pp.presentationName ?? "No presentation").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
            Text(pp.current?.text ?? "—").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(3)
            Text("Slide \((pp.slideIndex ?? -1) + 1) of \(pp.slideCount ?? 0)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
            HStack {
                Button("Previous") { Task { await store.slide(.previous) } }
                Button("Next") { Task { await store.slide(.next) } }.keyboardShortcut(.rightArrow, modifiers: [])
            }
            HStack {
                TextField("Stage message", text: $stage).textFieldStyle(.roundedBorder)
                Button("Send") { Task { await store.stageMessage(stage) } }
                Button("Clear") { stage = ""; Task { await store.stageMessage("") } }
            }
            if !pp.stageMessage.isEmpty {
                Text("Stage: \(pp.stageMessage)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.accent)
            }
        }
    }
}
