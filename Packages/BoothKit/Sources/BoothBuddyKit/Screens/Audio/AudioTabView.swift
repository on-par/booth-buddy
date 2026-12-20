// Audio tab. Header: eyebrow (service label, connection dot), large title, icon-only Refresh Names. Under it the
// Quick | Mixer toggle (persisted per phone) and the Main LR pill.
// Quick: Listen In source, the configured channels (meter, S solo, mute with a confirm), inline rename, the locked
// talkback strip (only while talkback is on), then the Talkback card.
// Mixer: banked strips (see MixerSurface.swift). Portrait pages four strips under an inline Listen In / Hold to Talk
// row; landscape shows all eight with a compact top row and its own compact tab row and comms.
// The Clear Solo bar shows on this tab only (portrait under the surface row, landscape in the bottom row).
// Switching surfaces, banks or pages never changes solo, Listen In or talkback. Refresh Names only reads.
import SwiftUI
import BoothDesign
import BoothProtocol

struct AudioTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var vSize

    private var landscape: Bool { vSize == .compact }
    private var landscapeMixer: Bool { landscape && model.audioSurface == .mixer }

    var body: some View {
        Group {
            if landscapeMixer {
                LandscapeMixerView()
            } else {
                VStack(spacing: 0) {
                    AudioHeader()
                    SurfaceRow()
                    if !model.solos.isEmpty {
                        ClearSoloBar().padding(.horizontal, Theme.Space.gutter).padding(.bottom, Theme.Space.xxs)
                    }
                    if model.audioSurface == .quick {
                        QuickAudioList()
                    } else {
                        PortraitMixerView()
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .boothCanvas()
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(landscapeMixer ? .hidden : .visible, for: .tabBar)
        .onAppear { sync() }
        .onDisappear {
            model.setMixerVisible(false)
            model.audioLandscapeMixer = false
        }
        .onChange(of: landscapeMixer) { _, _ in sync() }
        .onChange(of: model.audioSurface) { _, _ in sync() }
    }

    private func sync() {
        model.audioLandscapeMixer = landscapeMixer
        model.setMixerVisible(model.audioSurface == .mixer)
    }
}

// MARK: Header

/// Eyebrow (service label + connection dot), large "Audio" title, icon-only Refresh Names (44 x 44).
private struct AudioHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                StatusDot(dotColor)
                Text(eyebrow).font(Theme.Font.label).kerning(1.0).foregroundStyle(Theme.Palette.text3).lineLimit(1)
            }
            HStack(alignment: .center) {
                Text("Audio").font(Theme.Font.largeTitle).foregroundStyle(Theme.Palette.text)
                Spacer(minLength: Theme.Space.xs)
                RefreshNamesButton()
            }
        }
        .padding(.horizontal, Theme.Space.gutter)
        .padding(.top, Theme.Space.xs)
    }

    private var eyebrow: String {
        let label = model.snapshot.pco.serviceLabel.trimmingCharacters(in: .whitespaces)
        return (label.isEmpty ? model.brainName : label).uppercased()
    }

    private var dotColor: Color {
        if !model.isConnected { return Theme.Palette.text3 }
        return model.mixerOnline ? Theme.Palette.ready : Theme.Palette.warning
    }
}

/// Icon-only arrow.clockwise in a 44 x 44 hit area. Reads names from the console; never writes.
struct RefreshNamesButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.refreshNames() } label: {
            ZStack {
                if model.namesRefresh == .refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise").font(.system(size: 17, weight: .semibold))
                }
            }
            .foregroundStyle(Theme.Palette.accent)
            .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.mixerOnline || !model.isConnected || model.namesRefresh == .refreshing)
        .accessibilityLabel("Refresh Names")
    }
}

/// Quick | Mixer (left) and the Main LR pill (right), then the names status line when there is one.
private struct SurfaceRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Theme.Space.xs) {
                SurfacePicker().frame(maxWidth: 190)
                Spacer(minLength: Theme.Space.xs)
                MainLRPill()
            }
            if model.namesRefresh != .idle || !model.mixerOnline { NamesStatus() }
        }
        .padding(.horizontal, Theme.Space.gutter)
        .padding(.vertical, Theme.Space.xxs)
    }
}

struct SurfacePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        Picker("Audio view", selection: $m.audioSurface) {
            Text("Quick").tag(AudioSurface.quick)
            Text("Mixer").tag(AudioSurface.mixer)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 32)
    }
}

// MARK: Quick

private struct QuickAudioList: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: Int?
    @State private var pendingMute: MixerChannel?
    @State private var customizing = false

    private var channels: [MixerChannel] { model.snapshot.mixer.channels }

    var body: some View {
        List {
            Section { ListenSourceCard() }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                ForEach(channels) { ch in
                    ChannelRow(channel: ch, renaming: $renaming, pendingMute: $pendingMute)
                }
                if let tb = model.talkbackStrip { TalkbackLockedRow(strip: tb) }
            } header: { channelsHeader }
                .listRowSeparatorTint(Theme.Palette.hairline)
                .listRowBackground(Theme.Palette.surface)
            Section { TalkbackCard() }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refreshNamesNow() }
        .confirmationDialog(pendingMute.map { "Mute \($0.name)?" } ?? "Mute mic?",
                            isPresented: Binding(get: { pendingMute != nil }, set: { if !$0 { pendingMute = nil } }),
                            titleVisibility: .visible) {
            Button("Mute", role: .destructive) {
                if let ch = pendingMute { model.toggleMute(channel: ch.id) }
                pendingMute = nil
            }
            Button("Cancel", role: .cancel) { pendingMute = nil }
        } message: {
            Text("This mic is open. Muting it takes it out of the mix.")
        }
        .sheet(isPresented: $customizing) { CustomizeStripsSheet() }
    }

    private var channelsHeader: some View {
        let muted = channels.filter(\.muted).count
        return HStack(spacing: Theme.Space.xs) {
            Text("M32R CHANNELS").font(Theme.Font.label).kerning(1.0).foregroundStyle(Theme.Palette.text3)
            Spacer(minLength: Theme.Space.xs)
            Text("\(channels.count - muted) open · \(muted) muted")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            Button { customizing = true } label: {
                Image(systemName: "rectangle.grid.2x2")
                    .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.Palette.accent)
            .accessibilityLabel("Customize live strips")
            .disabled(!model.isConnected)
        }
        .textCase(nil)
    }
}

// MARK: Mixer (portrait)

private struct PortraitMixerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            MixerBankBar()
            InlineComms().padding(.horizontal, Theme.Space.gutter)
            if showViewOnly { viewOnlyNote }
            Group {
                if model.mixerBank == .muteGroups {
                    MuteGroupGrid(columns: 2)
                } else {
                    // The strips take whatever height is left; short screens switch to the dense strip.
                    GeometryReader { g in MixerBankPager(height: g.size.height) }
                }
            }
            .frame(maxHeight: .infinity)
            .opacity(model.mixerLive ? 1 : 0.45)
            .allowsHitTesting(model.mixerLive)
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Some strips in this bank are read-only for this phone (no mixer.full), while the console is reachable.
    private var showViewOnly: Bool {
        let bank = model.mixerBank
        guard model.mixerLive, !model.mixerFullControl, bank != .muteGroups else { return false }
        return bank.indices.contains { i in
            let s = model.mixerStrip(bank.kind, i)
            return !model.isLockedTalkback(s) && !model.canFader(s)
        }
    }

    private var viewOnlyNote: some View {
        Text("View only on this phone. Full mixer control is set in BoothBrain Devices on Mac.")
            .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            .lineLimit(2).minimumScaleFactor(0.8)
            .padding(.horizontal, Theme.Space.gutter)
    }
}

// MARK: Mixer (landscape)

/// Compact top row (title, Quick | Mixer, bank pills, Main LR pill with mini meter, Refresh Names), all eight strips,
/// then a compact bottom row: the four tabs on the left, the slim dock (Clear Solo, Listen In, Hold to Talk) right.
private struct LandscapeMixerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: Theme.Space.xs) {
                Text("Audio").font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
                SurfacePicker().frame(width: 150)
                MixerBankBar(compact: true)
                MainLRPill(showMeter: true)
                RefreshNamesButton()
            }
            .frame(height: Theme.Size.minTouch)
            Group {
                if model.mixerBank == .muteGroups {
                    MuteGroupGrid(columns: 3)
                } else {
                    MixerBankRow()
                }
            }
            .frame(maxHeight: .infinity)
            .opacity(model.mixerLive ? 1 : 0.45)
            .allowsHitTesting(model.mixerLive)
            LandscapeBottomRow()
        }
        .padding(.horizontal, Theme.Space.xs)
        .padding(.top, 4)
    }
}

/// Tab items (left) and the slim comms dock (right) in one 44 pt row.
private struct LandscapeBottomRow: View {
    @Environment(AppModel.self) private var model

    private static let tabs: [(BoothTab, String, String)] = [
        (.live, "Live", "dot.radiowaves.left.and.right"), (.audio, "Audio", "slider.vertical.3"),
        (.room, "Room", "lightbulb"), (.booth, "Booth", "person.2"),
        (.chat, "Chat", "bubble.left.and.bubble.right"),
    ]

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(Self.tabs, id: \.0) { tab, title, icon in
                let selected = model.selectedTab == tab
                Button { model.selectedTab = tab } label: {
                    VStack(spacing: 1) {
                        Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                        Text(title).font(Theme.Font.caption)
                    }
                    .foregroundStyle(selected ? Theme.Palette.accent : Theme.Palette.text3)
                    .frame(width: 56, height: Theme.Size.minTouch)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: Theme.Space.xs)
            if !model.solos.isEmpty {
                Button { model.clearSolo() } label: {
                    Label("Clear Solo", systemImage: "headphones")
                        .font(Theme.Font.footnote.weight(.bold))
                        .foregroundStyle(ClearSoloBar.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(Theme.Palette.warning, in: Capsule())
                        .frame(minHeight: Theme.Size.minTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.isConnected)
                .accessibilityHint("Turns every console solo off")
            }
            ListenPill().frame(minWidth: 130, maxWidth: 190).frame(height: 40)
            if model.talkbackConfigured { TalkPill().frame(minWidth: 120, maxWidth: 170).frame(height: 40) }
        }
        .frame(height: Theme.Size.minTouch)
        .animation(.easeInOut(duration: 0.2), value: model.solos.isEmpty)
    }
}

/// "Refreshing…", "Names synced HH:MM:SS" (green for 5 s, then text-3) or the amber failure line.
struct NamesStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.namesRefresh {
        case .idle:
            if !model.mixerOnline {
                Text("M32R offline").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
        case .refreshing:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Refreshing…").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
            }
        case .synced(let at):
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let fresh = ctx.date.timeIntervalSince(at) < 5
                Label("Names synced \(CCFormat.time(at))", systemImage: "checkmark.circle.fill")
                    .font(Theme.Font.footnote.monospacedDigit())
                    .foregroundStyle(fresh ? Theme.Palette.ready : Theme.Palette.text3)
                    .animation(.easeOut(duration: 0.6), value: fresh)
            }
        case .failed:
            Label("Couldn't read names from the M32R. Last names kept.", systemImage: "exclamationmark.triangle.fill")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
                .lineLimit(2).minimumScaleFactor(0.8)
        }
    }
}

// MARK: Listen In source

/// Submix pills (one per configured listen mix, Solo Bus included when configured), output route and the toggle.
struct ListenSourceCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSpeaker = false

    private var delayText: String {
        guard let ms = model.listenDelayMs else { return "≈0.3 s behind live" }
        let s = (Double(ms) / 100).rounded() / 10
        return "≈\(String(format: "%.1f", s)) s behind live · via \(model.brainName)"
    }

    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("LISTEN IN SOURCE").font(Theme.Font.label).kerning(1.0).foregroundStyle(Theme.Palette.text3)
                if !model.config.listenMixes.isEmpty { mixPills }
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: model.outputRouteOK ? "headphones" : "speaker.wave.2")
                        .font(.system(size: 20))
                        .foregroundStyle(model.outputRouteOK ? Theme.Palette.accent : Theme.Palette.warning)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.outputRouteOK ? model.outputRouteName : "iPhone Speaker")
                            .font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
                        Text(model.outputRouteOK || model.listeningOnSpeaker ? delayText : "Connect headphones / IEMs to listen")
                            .font(Theme.Font.footnote)
                            .foregroundStyle(model.outputRouteOK ? Theme.Palette.text2 : Theme.Palette.warning)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: Theme.Space.xs)
                    RoutePickerButton(tint: Theme.Palette.text2)
                        .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
                        .accessibilityLabel("Choose audio output")
                    Toggle("Listen In", isOn: Binding(get: { model.listen.active }, set: { on in
                        if !on { model.setListen(false) }
                        else if model.outputRouteOK { model.setListen(true) }
                        else { confirmSpeaker = true }
                    }))
                    .labelsHidden()
                    .tint(Theme.Palette.ready)
                    .disabled(!model.isConnected)
                }
                .frame(minHeight: Theme.Size.minTouch)
            }
        }
        .listenSpeakerConfirm(isPresented: $confirmSpeaker)
    }

    /// Segmented 44 pt pills. Switching while listening restarts on the new mix.
    private var mixPills: some View {
        HStack(spacing: 2) {
            ForEach(model.config.listenMixes) { mix in
                let selected = mix.id == model.selectedMixId
                let solo = AppModel.isSoloBus(mix)
                Button { model.selectMix(mix.id) } label: {
                    HStack(spacing: 4) {
                        if solo { Image(systemName: "s.circle.fill").foregroundStyle(Theme.Palette.warning) }
                        Text(mix.name).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .font(Theme.Font.callout.weight(.medium))
                    .foregroundStyle(selected ? Theme.Palette.text : Theme.Palette.text2)
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                    .background(selected ? Theme.Palette.surface3 : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.Palette.surface2, in: Capsule())
        .overlay(Capsule().stroke(Theme.Palette.hairline, lineWidth: 1))
    }
}

// MARK: Channel row

private struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    let channel: MixerChannel
    @Binding var renaming: Int?
    @Binding var pendingMute: MixerChannel?

    private var editing: Bool { renaming == channel.id }
    private var soloIndex: Int? { X32Solo.index(.ch, channel.id) }
    private var soloed: Bool { soloIndex.map(model.solos.contains) ?? false }

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    Text(subtitle).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3).lineLimit(1)
                }
                .frame(minWidth: 88, alignment: .leading)
                .layoutPriority(1)
                Spacer(minLength: Theme.Space.xxs)
                MeterBar(level: channel.muted ? 0 : model.level(for: channel.id), segments: 10)
                soloButton
                muteButton
            }
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.5) { startRename() }
            if editing {
                RenameEditor(channel: channel) { renaming = nil }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .animation(.easeInOut(duration: 0.2), value: editing)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { startRename() } label: { Label("Rename", systemImage: "pencil") }
                .tint(Theme.Palette.accent)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Rename") { startRename() }
    }

    private var subtitle: String {
        let ch = String(format: "Ch %02d", channel.id)
        if let role = channel.role, !role.isEmpty { return "\(role) · \(ch)" }
        return ch
    }

    private func startRename() {
        guard model.isConnected, model.mixerOnline else { return }
        Haptics.light()
        renaming = channel.id
    }

    private var soloButton: some View {
        Button {
            if let i = soloIndex { model.toggleSolo(i) }
        } label: {
            Text("S")
                .font(Theme.Font.headline)
                .foregroundStyle(soloed ? ClearSoloBar.ink : Theme.Palette.text2)
                .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
                .background(soloed ? Theme.Palette.warning : Theme.Palette.surface2,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(soloed ? Color.clear : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.borderless)
        .disabled(!model.isConnected || soloIndex == nil)
        .accessibilityLabel("Solo \(channel.name)")
        .accessibilityValue(soloed ? "On" : "Off")
    }

    private var muteButton: some View {
        let color = channel.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button {
            if channel.muted { model.toggleMute(channel: channel.id) } else { pendingMute = channel }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: channel.muted ? "mic.slash" : "mic")
                Text(channel.muted ? "MUTED" : "OPEN")
            }
            .font(Theme.Font.caption.weight(.bold))
            .kerning(0.6)
            .foregroundStyle(color)
            .frame(width: 80, height: Theme.Size.minTouch)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.4), lineWidth: 1))
        }
        .buttonStyle(.borderless)
        .disabled(!model.isConnected)
        .accessibilityLabel("\(channel.name), \(channel.muted ? "muted" : "open")")
        .accessibilityHint(channel.muted ? "Opens the mic" : "Mutes the mic")
    }
}

/// Inline rename: 1-12 printable ASCII characters, written to the console and read back before it closes.
/// Also used by the Mixer surface's rename sheet (long-press a channel's scribble name).
struct RenameEditor: View {
    @Environment(AppModel.self) private var model
    let channel: MixerChannel
    let done: () -> Void
    @State private var text = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
    private var talkbackBusy: Bool { [.opening, .open, .closing].contains(model.ptt.state) }
    private var canSave: Bool {
        !trimmed.isEmpty && text != channel.name && !saving && model.isConnected && model.mixerOnline && !talkbackBusy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("\(String(format: "%02d", channel.id)) · Rename on the M32R · was \"\(channel.name)\"")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1).minimumScaleFactor(0.8)
            TextField("Name", text: $text)
                .font(Theme.Font.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused($focused)
                .padding(.horizontal, 12)
                .frame(height: Theme.Size.minTouch)
                .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.Palette.accentLine, lineWidth: 1))
                .onChange(of: text) { _, v in
                    let clean = ScribbleName.sanitize(v)
                    if clean != v { text = clean }
                    error = nil
                }
                .onSubmit { if canSave { save() } }
                .accessibilityLabel("New name for channel \(channel.id)")
            HStack(spacing: Theme.Space.xs) {
                Text("\(text.count)/\(ScribbleName.maxLength)")
                    .font(Theme.Font.footnote.monospacedDigit())
                    .foregroundStyle(text.count >= ScribbleName.maxLength ? Theme.Palette.warning : Theme.Palette.text3)
                    .accessibilityLabel("\(text.count) of \(ScribbleName.maxLength) characters")
                if talkbackBusy {
                    Text("Talkback is open").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
                }
                Spacer()
                Button("Cancel") { done() }
                    .buttonStyle(.borderless)
                    .frame(minWidth: Theme.Size.minTouch, minHeight: Theme.Size.minTouch)
                Button { save() } label: {
                    if saving { ProgressView().controlSize(.small) } else { Text("Save").font(Theme.Font.callout.weight(.semibold)) }
                }
                .buttonStyle(.borderless)
                .frame(minWidth: Theme.Size.minTouch, minHeight: Theme.Size.minTouch)
                .disabled(!canSave)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Theme.Palette.canvas.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .onAppear {
            text = ScribbleName.sanitize(channel.name)
            focused = true
        }
    }

    private func save() {
        let name = ScribbleName.sanitize(text)
        guard ScribbleName.isValid(name) else { error = "Use 1-12 letters, numbers or symbols."; return }
        saving = true
        Task { @MainActor in
            let e = await model.rename(channel: channel.id, to: name)
            saving = false
            if let e { error = e } else { done() }
        }
    }
}

// MARK: Talkback strip

/// Last row: dimmed, no S, no mute, no rename, no long-press.
private struct TalkbackLockedRow: View {
    let strip: MixerStrip

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.Palette.text3).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("Talkback strip · \(strip.name)").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                Text("\(strip.kind == .ch ? "Ch" : "Aux") \(String(format: "%02d", strip.index)) · locked, controlled by Booth Brain")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: Theme.Space.xs)
            TagPill("Locked", color: Theme.Palette.text3)
        }
        .frame(minHeight: 60)
        .opacity(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Talkback strip \(strip.name), locked, controlled by Booth Brain")
    }
}
