// Audio tab: every console strip by group with meters, faders and mutes. The talkback strip is a read-only row;
// Main LR stays disabled ("disarmed") until the Host allows it, and then every change needs a confirm.
import SwiftUI
import BoothDesign

public struct MixerPanel: View {
    let store: ConsoleStore
    /// Fader positions while dragging (and until the console's value comes back).
    @State private var drag: [String: Double] = [:]
    @State private var pendingMain: SetStrip?
    public init(store: ConsoleStore) { self.store = store }

    private static let groups: [(title: String, kind: StripKind)] = [
        ("Inputs", .ch), ("Aux in", .auxin), ("Buses", .bus), ("DCAs", .dca), ("Main", .main), ("Mute groups", .mutegroup),
    ]

    public var body: some View {
        PanelScaffold("Audio", sim: store.isSim("mixer"), stale: store.isStale("meters", after: 3)) {
            if store.strips.isEmpty {
                MixerCompact(store: store)
            } else {
                if let tb = store.strips.first(where: isTalkback) { talkbackRow(tb) }
                ForEach(Self.groups, id: \.kind) { group in
                    let list = store.strips.filter { $0.kind == group.kind && !isTalkback($0) }
                    if !list.isEmpty {
                        SectionHeader(group.title)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .bottom, spacing: Theme.Space.xs) {
                                ForEach(list) { column($0) }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { store.subscribeLevels(true) }
        .onDisappear { store.subscribeLevels(false) }
        .confirmationDialog("Change Main LR?", isPresented: Binding(get: { pendingMain != nil }, set: { if !$0 { pendingMain = nil } }),
                            presenting: pendingMain) { cmd in
            Button("Change Main LR") { confirmMain(cmd) }
            Button("Cancel", role: .cancel) { pendingMain = nil }
        } message: { _ in
            Text("This changes what the room hears.")
        }
    }

    // MARK: Rows

    private func isTalkback(_ s: MixerStrip) -> Bool { s.locked == true && s.kind != .main }

    private func talkbackRow(_ s: MixerStrip) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.Palette.text3)
            Text("Talkback strip · \(s.name)").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
            Spacer()
            Text(store.onAir ? "On air" : (s.muted ? "Closed" : "Open"))
                .font(Theme.Font.footnote)
                .foregroundStyle(store.onAir ? Theme.Palette.live : Theme.Palette.text2)
            Text("Controlled by Booth Brain").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
        }
        .padding(Theme.Space.xs)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.Palette.surface2))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Talkback strip \(s.name), locked, controlled by Booth Brain")
    }

    private func column(_ s: MixerStrip) -> some View {
        let disarmed = s.locked == true
        let writable = !disarmed && canWrite(s)
        return VStack(spacing: 6) {
            if s.kind != .mutegroup {
                HStack(alignment: .bottom, spacing: 4) {
                    if let l = level(s) { VerticalMeter(level: l) }
                    FaderSlider(value: drag[s.id] ?? s.fader, disabled: !writable) { v, touch in fader(s, v, touch) }
                }
                .frame(height: 140)
            }
            Text(s.name).font(Theme.Font.caption).lineLimit(1).foregroundStyle(Theme.Palette.text2)
            if disarmed {
                Text("disarmed").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
                    .frame(height: 28)
            } else {
                Button(muteLabel(s)) { mute(s) }
                    .buttonStyle(.bordered)
                    .tint(s.muted ? Theme.Palette.warning : Theme.Palette.ready)
                    .disabled(!writable)
                    .accessibilityLabel("\(s.name) \(s.muted ? "muted" : "on")")
            }
        }
        .frame(width: 72)
        .opacity(writable ? 1 : 0.6)
    }

    private func muteLabel(_ s: MixerStrip) -> String {
        s.kind == .mutegroup ? (s.muted ? "Engaged" : "Off") : (s.muted ? "Muted" : "On")
    }

    private func level(_ s: MixerStrip) -> Double? {
        let l = store.levels
        switch s.kind {
        case .ch: return l.ch.indices.contains(s.index - 1) ? l.ch[s.index - 1] : 0
        case .bus: return l.bus.indices.contains(s.index - 1) ? l.bus[s.index - 1] : 0
        case .main: return l.main.max() ?? 0
        case .auxin, .dca, .mutegroup: return nil
        }
    }

    /// Mirrors the Host's permission split: configured mic channels are mixer.mics, everything else mixer.full.
    private func canWrite(_ s: MixerStrip) -> Bool {
        let mics = Set(store.snapshot.mixer.channels.map(\.id))
        return s.kind == .ch && mics.contains(s.index) ? store.can("mixer.mics") : store.can("mixer.full")
    }

    // MARK: Commands

    private func fader(_ s: MixerStrip, _ v: Double, _ touch: Bool) {
        drag[s.id] = v
        if touch {
            // Main is never streamed: it is sent once, on release, behind a confirm.
            if s.kind != .main { store.send(.mixerSetStrip(SetStrip(kind: s.kind, index: s.index, fader: v, touch: true))) }
            return
        }
        Task {
            await run(SetStrip(kind: s.kind, index: s.index, fader: v, touch: false))
            try? await Task.sleep(nanoseconds: 150_000_000) // let the console's value arrive before letting go
            drag[s.id] = nil
        }
    }

    private func mute(_ s: MixerStrip) {
        Task { await run(SetStrip(kind: s.kind, index: s.index, muted: !s.muted)) }
    }

    /// confirm_required (Main LR) asks first; the confirmed resend carries a fresh atMs.
    private func run(_ cmd: SetStrip) async {
        var c = cmd
        if c.kind == .main { c.atMs = store.brainNowMs() }
        let ack = await store.perform(.mixerSetStrip(c))
        if ack.code == AckCode.confirmRequired.rawValue { pendingMain = cmd }
    }

    private func confirmMain(_ cmd: SetStrip) {
        pendingMain = nil
        var c = cmd
        c.confirmed = true
        c.atMs = store.brainNowMs()
        Task { await store.perform(.mixerSetStrip(c)) }
    }
}

/// Overview card: the configured mic channels with meters and mute.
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
                        .disabled(!store.can("mixer.mics"))
                        .accessibilityLabel("\(ch.name) \(ch.muted ? "muted" : "on")")
                }
                .frame(width: 64)
            }
        }
    }
}
