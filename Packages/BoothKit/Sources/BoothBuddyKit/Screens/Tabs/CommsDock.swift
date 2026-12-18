// Floating comms dock on every tab: amber Clear Solo bar (while any console solo is on), then Listen In (~53%) and
// Hold to Talk (~47%) in one 60 pt row with 8 pt padding, 12 pt side insets, 8 pt above the tab bar.
// The landscape Mixer draws its own slim dock in its bottom row, so this one steps aside there.
import SwiftUI
import BoothProtocol
import BoothDesign

struct CommsDock: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.audioLandscapeMixer && model.selectedTab == .audio {
            EmptyView()
        } else {
            dock
        }
    }

    private var dock: some View {
        VStack(spacing: Theme.Space.xs) {
            if !model.solos.isEmpty { ClearSoloBar() }
            GeometryReader { g in
                let w = max(0, g.size.width - Theme.Space.xs)
                HStack(spacing: Theme.Space.xs) {
                    ListenPill().frame(width: w * 0.53)
                    TalkPill().frame(width: w * 0.47)
                }
            }
            .frame(height: Theme.Size.commsBar)
        }
        .padding(Theme.Space.xs)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(Theme.Palette.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.Palette.hairline, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, Theme.Space.xs)
        .animation(.easeInOut(duration: 0.2), value: model.solos.isEmpty)
    }
}

// MARK: Clear Solo

/// 44 pt amber bar. Disabled (with "· reconnect to clear") while the socket is down.
struct ClearSoloBar: View {
    @Environment(AppModel.self) private var model
    static let ink = Color(hex: 0x1A1204)

    private var title: String {
        let s = model.solos
        if s.count == 1, let i = s.first {
            let name = model.soloName(i), label = X32Solo.label(i)
            return name == label ? "Soloing: \(label)" : "Soloing: \(name) (\(label))"
        }
        return "Soloing: \(s.count) channels"
    }

    var body: some View {
        let connected = model.isConnected
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: "headphones").font(Theme.Font.callout.weight(.bold))
            VStack(alignment: .leading, spacing: 0) {
                Text(title + (connected ? "" : " · reconnect to clear"))
                    .font(Theme.Font.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                if !model.hasSoloBus {
                    Text("Solo Bus not patched on Booth Brain").font(Theme.Font.caption).lineLimit(1).opacity(0.75)
                }
            }
            Spacer(minLength: Theme.Space.xxs)
            Button { model.clearSolo() } label: {
                Text("Clear Solo")
                    .font(Theme.Font.footnote.weight(.bold))
                    .foregroundStyle(Theme.Palette.warning)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(Self.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!connected)
            .opacity(connected ? 1 : 0.5)
            .accessibilityHint("Turns every console solo off")
        }
        .foregroundStyle(Self.ink)
        .padding(.leading, Theme.Space.s - 4)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
        .background(Theme.Palette.warning, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Listen In

/// Tap toggles Listen In; the trailing button (after a hairline) picks the output route. Amber "iPhone Speaker" when
/// no headphones / IEMs are connected: tapping then asks before playing on the speaker.
struct ListenPill: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSpeaker = false

    var body: some View {
        let on = model.listen.active
        let routeOK = model.outputRouteOK || model.listeningOnSpeaker
        let speaker = !model.outputRouteOK
        let mix = model.selectedMix?.name ?? model.listen.mixId ?? "mix"
        let tint: Color = speaker ? Theme.Palette.warning : (on ? Theme.Palette.accent : Theme.Palette.text2)
        HStack(spacing: 0) {
            Button {
                if on { model.setListen(false) }
                else if model.outputRouteOK { model.setListen(true) }
                else { confirmSpeaker = true }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: speaker ? "speaker.wave.2" : "headphones").foregroundStyle(tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Listen In").font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text)
                        Text(subtitle(on: on, speaker: speaker, mix: mix))
                            .font(Theme.Font.footnote)
                            .foregroundStyle(speaker ? Theme.Palette.warning : (on ? Theme.Palette.accent : Theme.Palette.text2))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Theme.Space.s - 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Listen In, \(on ? "on" : "off")\(speaker ? ", iPhone speaker" : "")")
            Rectangle().fill(Theme.Palette.hairlineStrong).frame(width: 1).padding(.vertical, 14)
            RoutePickerButton(tint: speaker ? Theme.Palette.warning : Theme.Palette.text2)
                .frame(width: 40)
                .padding(.trailing, 4)
                .accessibilityLabel("Choose audio output")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(speaker ? Theme.Palette.warning.opacity(0.14) : (on && routeOK ? Theme.Palette.accentSoft : Theme.Palette.surface2),
                    in: Capsule())
        .overlay(Capsule().stroke(speaker ? Theme.Palette.warning.opacity(0.5)
                                  : (on && routeOK ? Theme.Palette.accentLine : Theme.Palette.hairline), lineWidth: 1))
        .listenSpeakerConfirm(isPresented: $confirmSpeaker)
    }

    private func subtitle(on: Bool, speaker: Bool, mix: String) -> String {
        if on { return model.listeningOnSpeaker ? "On · \(mix) · Speaker" : "On · \(mix)" }
        if speaker { return "iPhone Speaker" }
        return model.outputRouteName.isEmpty ? "Off" : "Off · \(model.outputRouteName)"
    }
}

extension View {
    /// "Play Listen In on the iPhone speaker?" with Connect Headphones / IEMs, Play on Speaker, Cancel.
    func listenSpeakerConfirm(isPresented: Binding<Bool>) -> some View {
        modifier(ListenSpeakerConfirm(isPresented: isPresented))
    }
}

private struct ListenSpeakerConfirm: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Play Listen In on the iPhone speaker?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Connect Headphones / IEMs") { RoutePickerButton.presentPicker() }
            Button("Play on Speaker") { model.setListen(true, allowSpeaker: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Audio may be audible in the room.")
        }
    }
}

// MARK: Hold to Talk

struct TalkPill: View {
    @Environment(AppModel.self) private var model
    @State private var pressing = false

    private var armed: Bool { model.config.talkbackArmed }

    var body: some View {
        if model.talkbackConfigured { talk } else { notSetUp }
    }

    /// Talkback is off on the Brain (opt-in, no strip). Tapping explains where to set it up.
    private var notSetUp: some View {
        Button { model.showTalkbackSetup() } label: {
            HStack(spacing: 8) {
                Image(systemName: "mic.slash")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Talkback off").font(Theme.Font.callout.weight(.bold)).lineLimit(1).minimumScaleFactor(0.75)
                    Text("Not set up").font(Theme.Font.footnote).lineLimit(1).opacity(0.75)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.Palette.text2)
            .padding(.horizontal, Theme.Space.s - 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Theme.Palette.surface2, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.Palette.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Talkback not set up")
        .accessibilityHint("Set up a talkback channel in BoothBrain Devices on Mac")
    }

    private var talk: some View {
        let ui = model.pttUI
        let onAir = ui == .onAir
        let target = model.selectedTarget?.name ?? "Talk"
        let title: String
        let subtitle: String?
        switch ui {
        case .idle: title = "Hold to Talk"; subtitle = target
        case .opening: title = "Opening…"; subtitle = target
        case .onAir: title = "ON AIR · \(target)"; subtitle = nil
        case .closing: title = "Closing…"; subtitle = target
        case .denied(let r): title = r.plainText; subtitle = nil
        }
        return HStack(spacing: 8) {
            Image(systemName: onAir ? "waveform" : "mic.fill")
            VStack(alignment: .leading, spacing: 1) {
                Text(armed ? title : "Not armed")
                    .font(Theme.Font.callout.weight(.bold)).lineLimit(2).minimumScaleFactor(0.75)
                if armed, let subtitle {
                    Text(subtitle).font(Theme.Font.footnote).lineLimit(1).opacity(0.7)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(onAir ? Color.white : Theme.Palette.canvas)
        .padding(.horizontal, Theme.Space.s - 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(onAir ? Theme.Palette.live : Color.white, in: Capsule())
        .opacity(armed && model.isConnected ? 1 : 0.4)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard armed, !pressing else { return }
                    pressing = true
                    model.pttPress()
                }
                .onEnded { _ in
                    guard pressing else { return }
                    pressing = false
                    model.pttRelease()
                }
        )
        .allowsHitTesting(armed)
        .onDisappear { if pressing { pressing = false; model.pttRelease() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(armed ? title : "Talkback not armed")
        .accessibilityHint("Press and hold to talk")
    }
}
