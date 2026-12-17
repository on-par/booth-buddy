// Audio tab (MIX lane). S0 stub: configured mic channels with mute, meters.
import SwiftUI
import BoothDesign

public struct MixerPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        PanelScaffold("Audio", sim: store.isSim("mixer"), stale: store.isStale("mixer", after: 60)) {
            MixerCompact(store: store)
        }
    }
}

public struct MixerCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let chans = store.snapshot.mixer.channels
        HStack(alignment: .bottom, spacing: Theme.Space.xs) {
            ForEach(Array(chans.enumerated()), id: \.element.id) { i, ch in
                VStack(spacing: 4) {
                    VerticalMeter(level: i < store.meters.count ? store.meters[i] : 0).frame(height: 60)
                    Text(ch.name).font(Theme.Font.caption).lineLimit(1).foregroundStyle(Theme.Palette.text2)
                    Button(ch.muted ? "Muted" : "On") { Task { await store.setMute(channel: ch.id, muted: !ch.muted) } }
                        .buttonStyle(.bordered)
                        .tint(ch.muted ? Theme.Palette.warning : Theme.Palette.ready)
                        .accessibilityLabel("\(ch.name) \(ch.muted ? "muted" : "on")")
                }
                .frame(width: 64)
            }
        }
    }
}
