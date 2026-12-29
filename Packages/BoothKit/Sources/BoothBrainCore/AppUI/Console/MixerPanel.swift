// Audio tab: a digital-console surface. A bank bar (Inputs 1-16 / 17-32, Aux in, Buses, DCAs, Mute groups) picks
// the strips; each strip has a scribble strip, EQ preview and trim, a fader with a dB scale beside an LED meter, a
// dB readout, Solo and Mute. Main LR is pinned on the right as the master section. Selecting a channel or aux input
// opens the channel inspector below (trim, low cut, 4-band EQ; writes need mixer.processing).
// The talkback strip is a read-only row with no S; Main LR stays disabled ("disarmed") until the Host allows it, and
// then every change needs a confirm. Refresh Names re-reads every input and DCA scribble strip from the console.
import SwiftUI
import AppKit
import BoothDesign

public struct MixerPanel: View {
    let store: ConsoleStore
    /// Fader positions while dragging (and until the console's value comes back).
    @State private var drag: [String: Double] = [:]
    @State private var pendingMain: SetStrip?
    @State private var names: NamesRefresh = .idle
    @State private var bank: Bank = .inputs1
    @State private var selected: String? = "ch/1"
    public init(store: ConsoleStore) { self.store = store }

    enum NamesRefresh: Equatable { case idle, refreshing, synced(Date), failed }

    enum Bank: String, CaseIterable, Identifiable {
        case inputs1, inputs2, aux, buses, dca, muteGroups
        var id: String { rawValue }
        var title: String {
            switch self {
            case .inputs1: return "Inputs 1-16"
            case .inputs2: return "Inputs 17-32"
            case .aux: return "Aux in"
            case .buses: return "Buses"
            case .dca: return "DCAs"
            case .muteGroups: return "Mute groups"
            }
        }
        func contains(_ s: MixerStrip) -> Bool {
            switch self {
            case .inputs1: return s.kind == .ch && s.index <= 16
            case .inputs2: return s.kind == .ch && s.index > 16
            case .aux: return s.kind == .auxin
            case .buses: return s.kind == .bus
            case .dca: return s.kind == .dca
            case .muteGroups: return s.kind == .mutegroup
            }
        }
    }

    private var solos: [Int] { store.snapshot.mixer.solos ?? [] }
    private var mixerOnline: Bool {
        guard let d = store.devices.first(where: { $0.id == "mixer" }) else { return store.isConnected }
        return d.state == .ok || d.state == .degraded
    }
    private var bankStrips: [MixerStrip] { store.strips.filter { bank.contains($0) && !isTalkback($0) } }
    private var selectedStrip: MixerStrip? {
        store.strips.first { $0.id == selected && X32Processing.supports($0.kind) && !isTalkback($0) }
    }

    public var body: some View {
        PanelScaffold("Audio", sim: store.isSim("mixer"), stale: store.isStale("meters", after: 3)) {
            toolsRow
            if store.strips.isEmpty {
                MixerCompact(store: store)
            } else {
                if let tb = store.strips.first(where: isTalkback) { talkbackRow(tb) }
                bankBar
                surface
                inspector
            }
        }
        .onAppear { subscribe(); store.inspect(selectedStrip) }
        .onDisappear { store.subscribeLevels(false, focus: []); store.inspect(nil) }
        .onChange(of: bank) { _, _ in subscribe() }
        // Strips arrive after the panel appears (and again after a reconnect): resend focus and the inspected strip.
        .onChange(of: store.strips.isEmpty) { _, empty in
            guard !empty else { return }
            subscribe()
            store.inspect(selectedStrip)
        }
        .onChange(of: selected) { _, _ in store.inspect(selectedStrip) }
        .confirmationDialog("Change Main LR?", isPresented: Binding(get: { pendingMain != nil }, set: { if !$0 { pendingMain = nil } }),
                            presenting: pendingMain) { cmd in
            Button("Change Main LR") { confirmMain(cmd) }
            Button("Cancel", role: .cancel) { pendingMain = nil }
        } message: { _ in
            Text("This changes what the room hears.")
        }
    }

    /// Levels on, with the visible bank and Main LR as the Brain's focus (read first, EQ previews read once).
    private func subscribe() {
        let ids = store.strips.filter { bank.contains($0) }.map(\.id) + ["main/1"]
        store.subscribeLevels(true, focus: ids)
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
                Text(soloText).font(Theme.Font.footnote.weight(.semibold)).foregroundStyle(ConsoleTone.ink)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.Palette.warning, in: Capsule())
                Button("Clear Solo") { Task { await store.perform(.mixerClearSolo) } }
                    .disabled(!store.can("mixer.solo"))
            }
        }
    }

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

    private var bankBar: some View {
        HStack(spacing: 6) {
            ForEach(Bank.allCases) { b in
                let sel = b == bank
                Button { bank = b } label: {
                    HStack(spacing: 5) {
                        Text(b.title)
                        if b == .muteGroups && store.strips.contains(where: { $0.kind == .mutegroup && $0.muted }) {
                            Circle().fill(Theme.Palette.warning).frame(width: 6, height: 6)
                        }
                    }
                    .font(Theme.Font.footnote.weight(.semibold))
                    .foregroundStyle(sel ? Theme.Palette.text : Theme.Palette.text2)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(sel ? Theme.Palette.surface3 : Theme.Palette.surface2, in: Capsule())
                    .overlay(Capsule().stroke(sel ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(sel ? .isSelected : [])
            }
            Spacer()
        }
    }

    // MARK: Surface

    private var surface: some View {
        HStack(alignment: .top, spacing: 10) {
            if bank == .muteGroups {
                muteGroups.frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(bankStrips) { column($0) }
                    }
                    .padding(.bottom, 6)
                }
            }
            if let main = store.strips.first(where: { $0.kind == .main }) {
                Rectangle().fill(Theme.Palette.hairline).frame(width: 1, height: Self.stripHeight)
                column(main, master: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.Palette.canvas))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Palette.hairline, lineWidth: 1))
    }

    static let stripHeight: CGFloat = 470

    private func column(_ s: MixerStrip, master: Bool = false) -> some View {
        let disarmed = s.locked == true
        let writable = !disarmed && canWrite(s)
        let soloIdx = X32Solo.index(s.kind, s.index)
        let soloed = soloIdx.map { solos.contains($0) } ?? false
        let isSel = s.id == selected && X32Processing.supports(s.kind)
        let hasProc = X32Processing.supports(s.kind)
        return VStack(spacing: 6) {
            ScribbleStrip(header: MixerBank.header(s.kind, s.index), name: s.name,
                          tint: soloed ? Theme.Palette.warning : Self.tint(s.kind), lines: 2)
                .frame(height: 46)
                .contentShape(Rectangle())
                .onTapGesture { if hasProc { selected = s.id } }
            Group {
                if hasProc {
                    let p = store.processing(s.kind, s.index)
                    Button { selected = s.id } label: {
                        VStack(spacing: 2) {
                            EQThumbnail(processing: p, hasLowCut: s.kind == .ch).frame(height: 28).opacity(p == nil ? 0.35 : 1)
                            Text(p?.trim.map { "TRIM \(X32Processing.db($0))" } ?? "TRIM --")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.Palette.text3)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Trim and EQ")
                } else {
                    Text(master ? "MASTER" : " ").font(.system(size: 9, weight: .bold)).kerning(0.8)
                        .foregroundStyle(Theme.Palette.text3)
                }
            }
            .frame(height: 44)
            HStack(alignment: .center, spacing: 3) {
                ConsoleFader(value: drag[s.id] ?? s.fader, enabled: writable) { v, touch in fader(s, v, touch) }
                meter(s)
            }
            .frame(maxHeight: .infinity)
            LCDReadout(disarmed && s.kind == .main ? "SAFE" : X32Taper.label(drag[s.id] ?? s.fader, unit: false),
                       dim: !writable || s.muted, size: 12)
            HStack(spacing: 4) {
                Button {
                    guard let soloIdx else { return }
                    Task { await store.perform(.mixerSetSolo(MixerSetSolo(index: soloIdx, on: !soloed))) }
                } label: { ConsoleKey(title: "S", lit: soloed, color: Theme.Palette.warning, height: 28) }
                .buttonStyle(.plain)
                .disabled(soloIdx == nil || !store.can("mixer.solo"))
                .opacity(soloIdx == nil ? 0.35 : 1)
                .accessibilityLabel("Solo \(s.name), \(soloed ? "on" : "off")")
                Button { mute(s) } label: {
                    ConsoleKey(title: "M", lit: s.muted, color: Theme.Palette.warning, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(!writable)
                .accessibilityLabel("\(s.name) \(s.muted ? "muted" : "on")")
            }
            if disarmed {
                Text("disarmed").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
            }
        }
        .padding(6)
        .frame(width: master ? 96 : 84, height: Self.stripHeight)
        .background(ConsoleTone.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(isSel ? Theme.Palette.accent : (soloed ? Theme.Palette.warning.opacity(0.7) : Theme.Palette.hairline),
                    lineWidth: isSel ? 1.5 : 1))
        .opacity(writable ? 1 : 0.7)
    }

    @ViewBuilder private func meter(_ s: MixerStrip) -> some View {
        if s.kind == .main {
            let l = store.levels.main
            HStack(spacing: 2) {
                LEDMeter(level: l.count > 0 ? l[0] : 0, dark: store.isStale("levels", after: 3), width: 5, segments: 30)
                LEDMeter(level: l.count > 1 ? l[1] : 0, dark: store.isStale("levels", after: 3), width: 5, segments: 30)
            }
            .padding(.vertical, 18)
        } else if let lv = level(s) {
            LEDMeter(level: lv, dark: store.isStale("levels", after: 3), width: 5, segments: 30)
                .padding(.vertical, 18)
        }
    }

    static func tint(_ kind: StripKind) -> Color {
        switch kind {
        case .ch: return Theme.Palette.accent
        case .auxin: return Color(hex: 0x64D2C8)
        case .bus: return Color(hex: 0xC69BFF)
        case .dca, .main: return Theme.Palette.text
        case .mutegroup: return Theme.Palette.warning
        }
    }

    private var muteGroups: some View {
        let groups = store.strips.filter { $0.kind == .mutegroup }
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(160), spacing: 10), count: 3), alignment: .leading, spacing: 10) {
            ForEach(groups) { g in
                let color = g.muted ? Theme.Palette.warning : Theme.Palette.ready
                Button { mute(g) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MG \(g.index)").font(Theme.Font.caption.monospacedDigit()).kerning(0.6).foregroundStyle(Theme.Palette.text2)
                        Text(g.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
                        Text(g.muted ? "MUTED" : "ACTIVE").font(Theme.Font.callout.weight(.bold)).kerning(0.6).foregroundStyle(color)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                    .background(color.opacity(g.muted ? 0.2 : 0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.tile))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile).stroke(color.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!canWrite(g))
                .accessibilityLabel("Mute group \(g.index), \(g.muted ? "muted" : "active")")
            }
        }
    }

    // MARK: Inspector

    @ViewBuilder private var inspector: some View {
        if bank != .muteGroups, bank != .buses, bank != .dca {
            if let s = selectedStrip {
                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        HStack(spacing: Theme.Space.xs) {
                            Text(MixerBank.header(s.kind, s.index)).font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(Self.tint(s.kind))
                            Text(s.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                            if s.muted { TagPill("Muted", color: Theme.Palette.warning, filled: true) }
                            Spacer()
                            LCDReadout(X32Taper.label(drag[s.id] ?? s.fader), size: 13).frame(width: 96)
                        }
                        ProcessingEditor(processing: store.processing(s.kind, s.index), hasLowCut: s.kind == .ch,
                                         editable: store.can("mixer.processing") && mixerOnline, compact: false) { c, b, v, t in
                            store.setProcessing(MixerSetProcessing(kind: s.kind, index: s.index, control: c, band: b,
                                                                   value: v, touch: t ? true : nil))
                        }
                    }
                }
            } else {
                Text("Select an input or aux strip to see its trim, low cut and EQ.")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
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

/// Mouse fader: the cap moves relative to where it was grabbed (clicking the empty slot never jumps it); hold Option
/// for fine (1/4) movement. dB scale on the left. Reports drag values with touch = true and the release with false.
struct ConsoleFader: View {
    let value: Double
    let enabled: Bool
    let onChange: (_ value: Double, _ touch: Bool) -> Void
    @State private var grab: (value: Double, y: CGFloat)?

    static let cap: CGFloat = 36

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let travel = max(1, h - Self.cap)
            let y = Self.cap / 2 + (1 - CGFloat(min(1, max(0, value)))) * travel
            HStack(spacing: 2) {
                FaderScale(inset: Self.cap / 2)
                ZStack(alignment: .top) {
                    Capsule().fill(ConsoleTone.glass)
                        .overlay(Capsule().stroke(Color.white.opacity(0.06), lineWidth: 1))
                        .frame(width: 6)
                        .padding(.vertical, Self.cap / 2 - 4)
                    FaderCap(enabled: enabled, width: 30, height: Self.cap)
                        .offset(y: y - Self.cap / 2)
                }
                .frame(width: 34)
                .contentShape(Rectangle())
                .gesture(enabled ? DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        if grab == nil {
                            // Only a press on the cap starts a drag.
                            guard abs(v.startLocation.y - y) <= Self.cap / 2 + 4 else { return }
                            grab = (value, v.startLocation.y)
                        }
                        guard let gr = grab else { return }
                        let scale = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1.0
                        onChange(min(1, max(0, gr.value - Double((v.location.y - gr.y) / travel) * scale)), true)
                    }
                    .onEnded { v in
                        guard let gr = grab else { return }
                        grab = nil
                        let scale = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1.0
                        onChange(min(1, max(0, gr.value - Double((v.location.y - gr.y) / travel) * scale)), false)
                    } : nil)
            }
        }
        .frame(width: 56)
        .opacity(enabled ? 1 : 0.6)
        .accessibilityElement()
        .accessibilityLabel("Fader")
        .accessibilityValue(X32Taper.label(value))
        .accessibilityAdjustableAction { dir in
            guard enabled else { return }
            let d = X32Taper.db(value)
            onChange(X32Taper.position(db: (d.isFinite ? d : -90) + (dir == .increment ? 1 : -1)), false)
        }
    }
}

/// Overview card: the configured mic channels with meters and mute.
public struct MixerCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let chans = store.snapshot.mixer.channels
        // Wraps to more rows when the card is narrow, so the strips never push past the Overview grid's column.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 80), spacing: Theme.Space.xs)],
                  alignment: .leading, spacing: Theme.Space.s) {
            ForEach(Array(chans.enumerated()), id: \.element.id) { i, ch in
                VStack(spacing: 6) {
                    LEDMeter(level: i < store.meters.count ? store.meters[i] : 0, width: 6, segments: 16).frame(height: 64)
                    Text(ch.name).font(Theme.Font.caption).lineLimit(1).foregroundStyle(Theme.Palette.text2)
                    Button { Task { await store.setMute(channel: ch.id, muted: !ch.muted) } } label: {
                        ConsoleKey(title: ch.muted ? "MUTED" : "ON", lit: ch.muted, color: Theme.Palette.warning, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.can("mixer.mics"))
                    .accessibilityLabel("\(ch.name) \(ch.muted ? "muted" : "on")")
                }
            }
        }
    }
}
