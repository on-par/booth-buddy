// Audio tab, Mixer surface: bank bar, strips (4 per page in portrait with swipe paging, all 8 across in landscape),
// mute group pads, and the strip itself (header, scribble name, fader + meter, dB, S and M).
// Switching banks or pages never touches solo, Listen In or talkback. While disconnected or with the console offline
// the strips dim to 45% and ignore touches. The locked talkback strip (talkback on) stays in place, dimmed, with a
// dashed border, LOCKED and no controls; its meter stays live.
import SwiftUI
import BoothDesign
import BoothProtocol

// MARK: Bank bar

struct MixerBankBar: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(MixerBank.allCases) { bank in
                        let selected = bank == model.mixerBank
                        Button { model.selectBank(bank) } label: {
                            HStack(spacing: 5) {
                                Text(bank.title).lineLimit(1)
                                if bank == .muteGroups && model.anyMuteGroupEngaged {
                                    Circle().fill(Theme.Palette.warning).frame(width: 7, height: 7)
                                        .accessibilityLabel("A mute group is muted")
                                }
                            }
                            .font((compact ? Theme.Font.footnote : Theme.Font.callout).weight(.semibold))
                            .foregroundStyle(selected ? Theme.Palette.text : Theme.Palette.text2)
                            .padding(.horizontal, compact ? 10 : 14)
                            .frame(minHeight: Theme.Size.minTouch)
                            .background(selected ? Theme.Palette.surface3 : Theme.Palette.surface2, in: Capsule())
                            .overlay(Capsule().stroke(selected ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(bank)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, compact ? 0 : 12)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.mixerBank, initial: true) { _, b in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(b, anchor: .center) }
            }
        }
        .frame(height: Theme.Size.minTouch)
    }
}

// MARK: Portrait bank (two pages of four)

struct MixerBankPager: View {
    @Environment(AppModel.self) private var model
    @State private var page: Int?
    /// Height available for strips and pager pills. A horizontal ScrollView would otherwise reach under the dock.
    let height: CGFloat
    /// Short screens (iPhone SE class): S and M side by side so the fader keeps usable travel.
    private var dense: Bool { height < 430 }
    private var pillHeight: CGFloat { dense ? 36 : Theme.Size.minTouch }

    private var bank: MixerBank { model.mixerBank }

    private func pageIndices(_ p: Int) -> [Int] { Array(bank.indices.dropFirst(p * 4).prefix(4)) }

    private func pageLabel(_ p: Int) -> String {
        let i = pageIndices(p)
        guard let a = i.first, let b = i.last else { return "" }
        return "\(a)-\(b)"
    }

    var body: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { p in
                        HStack(spacing: 6) {
                            ForEach(pageIndices(p), id: \.self) { i in
                                MixerStripView(strip: model.mixerStrip(bank.kind, i), dense: dense)
                            }
                        }
                        .padding(.horizontal, 12)
                        .containerRelativeFrame(.horizontal)
                        .id(p)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $page)
            .frame(height: max(120, height - pillHeight - 6))
            .id(bank)   // a new bank starts on its first page
            pager
        }
        .onAppear { page = model.mixerPage }
        .onChange(of: page) { _, p in if let p, p != model.mixerPage { model.mixerPage = p } }
        .onChange(of: model.mixerPage) { _, p in if page != p { withAnimation(.easeInOut(duration: 0.25)) { page = p } } }
    }

    /// Tappable labelled pager pills: "1-4" / "5-8", "25-28" / "29-32".
    private var pager: some View {
        HStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { p in
                let selected = (page ?? model.mixerPage) == p
                Button { model.mixerPage = p } label: {
                    Text(pageLabel(p))
                        .font(Theme.Font.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(selected ? Theme.Palette.canvas : Theme.Palette.text2)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 64, minHeight: 28)
                        .background(selected ? Theme.Palette.text : Theme.Palette.surface2, in: Capsule())
                        .frame(minHeight: dense ? 36 : Theme.Size.minTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Strips \(pageLabel(p))")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

// MARK: Landscape bank (all eight across)

struct MixerBankRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let bank = model.mixerBank
        HStack(spacing: 6) {
            ForEach(bank.indices, id: \.self) { i in
                MixerStripView(strip: model.mixerStrip(bank.kind, i), landscape: true)
            }
        }
    }
}

// MARK: Strip

struct MixerStripView: View {
    @Environment(AppModel.self) private var model
    let strip: MixerStrip
    var landscape = false
    /// Short portrait screens: one-line name, S and M side by side.
    var dense = false
    @State private var renaming = false

    /// Side-by-side S / M and one-line names.
    private var tight: Bool { landscape || dense }

    private var locked: Bool { model.isLockedTalkback(strip) }
    private var meter: Double? { model.meterLevel(strip) }
    private var canRename: Bool {
        strip.kind == .ch && !locked && model.mixerLive && model.can("mixer.names")
    }

    var body: some View {
        let soloed = model.isSoloed(strip)
        VStack(spacing: landscape ? 3 : 5) {
            header(soloed: soloed)
            nameLabel
            HStack(alignment: .center, spacing: 4) {
                MixerFader(value: model.faderValue(strip), enabled: model.canFader(strip), compact: landscape,
                           onChange: { model.faderChanged(strip, to: $0) },
                           onEnd: { model.faderEnded(strip, at: $0) })
                if MixerBank.hasMeter(strip.kind), let level = meter {
                    StripMeter(level: level, dark: model.levelsStale)
                }
            }
            .frame(maxHeight: .infinity)
            Text(X32Taper.label(model.faderValue(strip), unit: false))
                .font(Theme.Font.caption.monospacedDigit())
                .foregroundStyle(Theme.Palette.text2)
                .lineLimit(1)
                .accessibilityHidden(true)
            buttons(soloed: soloed)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(locked ? Theme.Palette.surface.opacity(0.5) : Theme.Palette.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .strokeBorder(locked ? Theme.Palette.text3 : (soloed ? Theme.Palette.warning.opacity(0.6) : Theme.Palette.hairline),
                              style: StrokeStyle(lineWidth: 1, dash: locked ? [5, 4] : []))
        }
        .opacity(locked ? 0.6 : 1)
        .sheet(isPresented: $renaming) { StripRenameSheet(strip: strip) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(locked ? "Talkback strip \(strip.name), locked, controlled by Booth Brain"
                                   : "\(MixerBank.header(strip.kind, strip.index)), \(strip.name)")
    }

    private func header(soloed: Bool) -> some View {
        HStack(spacing: 4) {
            if locked { Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold)) }
            Text(MixerBank.header(strip.kind, strip.index))
                .font(Theme.Font.caption.monospacedDigit()).kerning(0.6)
            if soloed {
                Circle().fill(Theme.Palette.warning).frame(width: 7, height: 7).accessibilityLabel("Soloed")
            }
        }
        .foregroundStyle(locked ? Theme.Palette.text3 : Theme.Palette.text2)
        .frame(height: 14)
    }

    /// Two lines max. Long-press (0.5 s) renames input channels (not the talkback strip).
    private var nameLabel: some View {
        VStack(spacing: 1) {
            Text(strip.name)
                .font((landscape ? Theme.Font.caption : Theme.Font.footnote).weight(.semibold))
                .foregroundStyle(locked ? Theme.Palette.text2 : Theme.Palette.text)
                .multilineTextAlignment(.center)
                .lineLimit(locked || tight ? 1 : 2)
                .minimumScaleFactor(0.8)
            if locked {
                Text("LOCKED").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
            }
        }
            .frame(maxWidth: .infinity)
            .frame(height: tight ? 28 : 34)   // fixed, so every fader in a bank lines up (LOCKED included)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.5) {
                guard canRename else { return }
                Haptics.light()
                renaming = true
            }
            .accessibilityAction(named: "Rename") { if canRename { renaming = true } }
    }

    @ViewBuilder private func buttons(soloed: Bool) -> some View {
        if tight {
            HStack(spacing: 4) { soloButton(soloed); muteButton }
        } else {
            VStack(spacing: 5) { soloButton(soloed); muteButton }
        }
    }

    private func soloButton(_ soloed: Bool) -> some View {
        let enabled = model.canSolo(strip)
        return Button { model.toggleStripSolo(strip) } label: {
            Text("S")
                .font(Theme.Font.headline)
                .foregroundStyle(soloed ? ClearSoloBar.ink : Theme.Palette.text2)
                .frame(maxWidth: .infinity, minHeight: landscape ? 38 : Theme.Size.minTouch)
                .background(soloed ? Theme.Palette.warning : Theme.Palette.surface2,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(soloed ? Color.clear : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || soloed ? 1 : 0.45)
        .accessibilityLabel("Solo \(strip.name)")
        .accessibilityValue(soloed ? "On" : "Off")
    }

    private var muteButton: some View {
        let enabled = model.canMute(strip)
        let color = strip.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button { model.toggleStripMute(strip) } label: {
            Text(tight ? "M" : (strip.muted ? "MUTED" : "OPEN"))
                .font((tight ? Theme.Font.headline : Theme.Font.caption.weight(.bold)))
                .kerning(tight ? 0 : 0.5)
                .foregroundStyle(locked ? Theme.Palette.text3 : color)
                .frame(maxWidth: .infinity, minHeight: landscape ? 38 : Theme.Size.minTouch)
                .background((locked ? Theme.Palette.surface3 : color).opacity(strip.muted ? 0.22 : 0.12),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke((locked ? Theme.Palette.text3 : color).opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityLabel("Mute \(strip.name)")
        .accessibilityValue(strip.muted ? "Muted" : "Open")
    }
}

/// Slim vertical meter. Dark (no fill) when stale.
struct StripMeter: View {
    let level: Double
    var dark = false
    var width: CGFloat = 6

    var body: some View {
        GeometryReader { g in
            let h = g.size.height * CGFloat(dark ? 0 : max(0, min(1, level)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(dark ? Theme.Palette.surface2 : Theme.Palette.surface3)
                RoundedRectangle(cornerRadius: 2)
                    .fill(level > 0.88 ? Theme.Palette.warning : Theme.Palette.ready)
                    .frame(height: h)
            }
        }
        .frame(width: width)
        .padding(.vertical, MixerFader.thumb / 2)
        .accessibilityHidden(true)
    }
}

// MARK: Rename

/// The existing 12-character scribble-strip editor in a sheet (input channels only).
struct StripRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let strip: MixerStrip

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                RenameEditor(channel: MixerChannel(id: strip.index, name: strip.name, muted: strip.muted, fader: strip.fader)) {
                    dismiss()
                }
                Spacer()
            }
            .padding(Theme.Space.gutter)
            .boothCanvas()
            .boothNavBar("Rename \(MixerBank.header(strip.kind, strip.index))")
        }
        .presentationDetents([.height(260)])
        .preferredColorScheme(.dark)
    }
}

// MARK: Mute groups

/// MG 1-6 pads: 2 x 3 in portrait, 3 x 2 in landscape. Normal groups toggle with a tap; critical groups engage only
/// after a 1 s hold and release with a tap. The Brain refuses a group that holds the talkback strip.
struct MuteGroupGrid: View {
    @Environment(AppModel.self) private var model
    var columns = 2

    var body: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: columns)
        ScrollView {
            VStack(spacing: 8) {
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(1...6, id: \.self) { i in MuteGroupPad(index: i) }
                }
                if !model.mixerFullControl {
                    Text("Mute groups are view only on this phone.")
                        .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct MuteGroupPad: View {
    @Environment(AppModel.self) private var model
    let index: Int
    @GestureState private var holding = false

    var body: some View {
        let s = model.mixerStrip(.mutegroup, index)
        let critical = model.isCriticalMuteGroup(index)
        let enabled = model.canMute(s)
        let color = s.muted ? Theme.Palette.warning : Theme.Palette.ready
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("MG \(index)").font(Theme.Font.caption.monospacedDigit()).kerning(0.6).foregroundStyle(Theme.Palette.text2)
                Spacer(minLength: 0)
                if critical {
                    Text(s.muted ? "CRITICAL" : "HOLD 1 S").font(Theme.Font.caption).foregroundStyle(Theme.Palette.warning)
                }
            }
            Text(s.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1).minimumScaleFactor(0.8)
            Text(s.muted ? "MUTED" : "ACTIVE").font(Theme.Font.callout.weight(.bold)).kerning(0.6).foregroundStyle(color)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(color.opacity(s.muted ? 0.2 : 0.08))
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                            .fill(Theme.Palette.warning.opacity(0.35))
                            .frame(width: holding ? g.size.width : 0)
                            .animation(holding ? .linear(duration: 1) : .none, value: holding)
                    }
                }
        )
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).stroke(color.opacity(0.5), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .opacity(enabled ? 1 : 0.55)
        .gesture(gesture(s, critical: critical, enabled: enabled))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mute group \(index), \(s.muted ? "muted" : "active")\(critical ? ", critical" : "")")
        .accessibilityHint(critical && !s.muted ? "Hold for one second to mute" : "Tap to \(s.muted ? "release" : "mute")")
        .accessibilityAction { if enabled { model.setMuteGroup(index, engaged: !s.muted) } }
    }

    private func gesture(_ s: MixerStrip, critical: Bool, enabled: Bool) -> AnyGesture<Void> {
        guard enabled else { return AnyGesture(TapGesture().map { _ in () }) }
        if critical && !s.muted {
            // Critical: engage only after a 1 s hold.
            return AnyGesture(LongPressGesture(minimumDuration: 1)
                .updating($holding) { v, st, _ in st = v }
                .onEnded { _ in model.setMuteGroup(index, engaged: true) }
                .map { _ in () })
        }
        return AnyGesture(TapGesture().onEnded { model.setMuteGroup(index, engaged: !s.muted) })
    }
}
