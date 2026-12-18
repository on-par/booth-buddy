// Lights tab: cue grid with the honest "sent hh:mm:ss · unconfirmed" label, Next/Previous only when configured,
// a transport badge per cue and the observe-only MIDI monitor line. The console never confirms a cue.
import SwiftUI
import BoothProtocol
import BoothDesign

public struct LightsPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Lights", sim: store.isSim("lighting")) { LightsBody(store: store, simTag: false) }
    }
}

public struct LightsCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View { LightsBody(store: store, simTag: store.isSim("lighting")) }
}

private struct LightsBody: View {
    let store: ConsoleStore
    let simTag: Bool

    var body: some View {
        let l = store.snapshot.lighting
        let allowed = store.can("lighting")
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                if simTag { TagPill("SIM", color: Theme.Palette.accent) }
                if let step = stepLabel(l) {
                    Text(step).font(Theme.Font.caption).foregroundStyle(Theme.Palette.warning)
                }
                Spacer()
                if l.previousConfigured == true {
                    stepButton("Previous", "backward.fill", allowed) { await store.perform(.lightingPrevious) }
                }
                if l.nextConfigured == true {
                    stepButton("Next", "forward.fill", allowed) { await store.perform(.lightingNext) }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: Theme.Space.xs) {
                ForEach(l.cues) { cue in
                    CueTile(cue.name, subtitle: cue.subtitle, sentLabel: sentLabel(l, cue), disabled: !allowed) {
                        Task { await store.fireCue(cue.id) }
                    }
                    .overlay(alignment: .topTrailing) {
                        TagPill(cue.transport == "midi" ? "MIDI" : "OSC", color: Theme.Palette.text3)
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
            }
            if let o = l.observed {
                Text("MIDI in \(clockText(o.ts)): \(o.text) · observe only")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            }
        }
    }

    /// Only the last sent cue gets a label, and only after a direct cue (never after next/previous).
    private func sentLabel(_ l: LightingState, _ cue: LightCue) -> String? {
        guard l.lastCueId == cue.id, l.lastAction == nil || l.lastAction == "cue" else { return nil }
        return "sent \(clockText(l.lastSentMs)) · unconfirmed"
    }

    private func stepLabel(_ l: LightingState) -> String? {
        guard let a = l.lastAction, a == "next" || a == "previous" else { return nil }
        return "\(a) sent \(clockText(l.lastSentMs)) · unconfirmed"
    }

    private func stepButton(_ title: String, _ icon: String, _ allowed: Bool,
                            _ action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: { Pill(title, systemImage: icon) }
            .buttonStyle(.plain)
            .disabled(!allowed)
            .opacity(allowed ? 1 : 0.5)
    }
}
