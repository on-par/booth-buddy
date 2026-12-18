// Audio tab: every console strip by group with meters, faders, mutes and solo (S). The talkback strip is a read-only
// row with no S; Main LR stays disabled ("disarmed") until the Host allows it, and then every change needs a confirm.
// Refresh Names re-reads every input and DCA scribble strip from the console (read-only).
import SwiftUI
import BoothDesign

public struct MixerPanel: View {
    let store: ConsoleStore
    /// Fader positions while dragging (and until the console's value comes back).
    @State private var drag: [String: Double] = [:]
    @State private var pendingMain: SetStrip?
    @State private var names: NamesRefresh = .idle
    public init(store: ConsoleStore) { self.store = store }

    enum NamesRefresh: Equatable { case idle, refreshing, synced(Date), failed }

    private var solos: [Int] { store.snapshot.mixer.solos ?? [] }
    private var mixerOnline: Bool {
        guard let d = store.devices.first(where: { $0.id == "mixer" }) else { return store.isConnected }
        return d.state == .ok || d.state == .degraded
    }

    private static let groups: [(title: String, kind: StripKind)] = [
        ("Inputs", .ch), ("Aux in", .auxin), ("Buses", .bus), ("DCAs", .dca), ("Main", .main), ("Mute groups", .mutegroup),
    ]

    public var body: some View {
        PanelScaffold("Audio", sim: store.isSim("mixer"), stale: store.isStale("meters", after: 3)) {
            toolsRow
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

    // MARK: Tools

    private var toolsRow: some View {
        HStack(spacing: Theme.Space.xs) {
            Button { refreshNames() } label: { Label("Refresh Names", systemImage: "arrow.clockwise") }
                .disabled(!mixerOnline || names == .refreshing)
                .help("Read every input and DCA name from the console")
            switch names {
            case .idle: EmptyView()
            case .refreshing:
                ProgressView().controlSize(.small)
                Text("Refreshing…").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            case .synced(let at):
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let fresh = ctx.date.timeIntervalSince(at) < 5
                    Label("Names synced \(at.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)))",
                          systemImage: "checkmark.circle.fill")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(fresh ? Theme.Palette.ready : Theme.Palette.text3)
                }
            case .failed:
                Label("Couldn't read names from the M32R. Last names kept.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
            }
            Spacer()
            if !solos.isEmpty {
                Text(soloText).font(Theme.Font.footnote.weight(.semibold)).foregroundStyle(Self.soloInk)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.Palette.warning, in: Capsule())
                Button("Clear Solo") { Task { await store.perform(.mixerClearSolo) } }
                    .disabled(!store.can("mixer.solo"))
            }
        }
    }

    private static let soloInk = Color(hex: 0x1A1204)

    private var soloText: String {
        guard solos.count == 1, let i = solos.first else { return "Soloing: \(solos.count) channels" }
        if let (k, n) = X32Solo.strip(i), let s = store.strips.first(where: { $0.kind == k && $0.index == n }) {
            return "Soloing: \(s.name) (\(X32Solo.label(i)))"
        }
        return "Soloing: \(X32Solo.label(i))"
    }

    private func refreshNames() {
        names = .refreshing
        Task {
            let ack = await store.perform(.mixerRefreshNames)
            names = ack.ok ? .synced(Date()) : .failed
        }
    }

    private func soloButton(_ s: MixerStrip) -> some View {
        let idx = X32Solo.index(s.kind, s.index)
        let on = idx.map { solos.contains($0) } ?? false
        return Button {
            guard let idx else { return }
            Task { await store.perform(.mixerSetSolo(MixerSetSolo(index: idx, on: !on))) }
        } label: {
            Text("S").font(Theme.Font.caption.weight(.bold))
                .foregroundStyle(on ? Self.soloInk : Theme.Palette.text2)
                .frame(width: 28, height: 22)
                .background(on ? Theme.Palette.warning : Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(idx == nil || !store.can("mixer.solo"))
        .accessibilityLabel("Solo \(s.name), \(on ? "on" : "off")")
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
            if s.kind != .mutegroup && !isTalkback(s) { soloButton(s) }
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
        case .auxin:
            guard let aux = l.aux else { return nil }
            return aux.indices.contains(s.index - 1) ? aux[s.index - 1] : 0
        case .dca, .mutegroup: return nil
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

    /// The confirm also arms Main LR for this console session (the Brain requires mixer.armMain), then writes.
    private func confirmMain(_ cmd: SetStrip) {
        pendingMain = nil
        Task {
            let arm = await store.perform(.mixerArmMain(MixerArmMain(armed: true)))
            guard arm.ok else { return }
            var c = cmd
            c.confirmed = true
            c.atMs = store.brainNowMs()
            await store.perform(.mixerSetStrip(c))
        }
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
