// Main LR: the pill in the Audio header and its sheet.
// Read-only unless the Brain allows it (mixer.allowMain) AND this session armed it with a 1.5 s hold. The Brain owns
// the arm: 15 s without a Main LR change disarms it, and so do closing the sheet, a disconnect, a few seconds in
// the background, and a relaunch. Muting or unmuting an armed Main LR asks first.
import SwiftUI
import BoothDesign
import BoothProtocol

struct MainLRPill: View {
    @Environment(AppModel.self) private var model
    var showMeter = false
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let armed = model.mainArmed
                HStack(spacing: 6) {
                    Image(systemName: armed ? "lock.open.fill" : "lock.fill")
                        .foregroundStyle(armed ? Theme.Palette.warning : Theme.Palette.text3)
                    Text(text(armed: armed, now: ctx.date))
                        .font(Theme.Font.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(armed ? Theme.Palette.warning : Theme.Palette.text2)
                        .lineLimit(1)
                    if showMeter { MainMiniMeter() }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(armed ? Theme.Palette.warning.opacity(0.16) : Theme.Palette.surface2, in: Capsule())
                .overlay(Capsule().stroke(armed ? Theme.Palette.warning.opacity(0.6) : Theme.Palette.hairline, lineWidth: 1))
                .frame(minHeight: Theme.Size.minTouch)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Main LR, \(X32Taper.label(model.mainStrip.fader)), \(model.mainArmed ? "armed" : "locked")")
        .sheet(isPresented: $open) { MainLRSheet() }
    }

    private func text(armed: Bool, now: Date) -> String {
        let db = X32Taper.label(model.mainStrip.fader)
        guard armed, let until = model.mainArmedUntil else { return "\(db) · Locked" }
        let left = max(0, Int(until.timeIntervalSince(now).rounded(.up)))
        return "\(db) · Armed 0:\(String(format: "%02d", left))"
    }
}

/// Two thin bars, Main L and R (landscape header).
struct MainMiniMeter: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let lr = model.mainLR
        HStack(spacing: 2) {
            bar(lr.l)
            bar(lr.r)
        }
        .frame(width: 10, height: 18)
        .accessibilityHidden(true)
    }

    private func bar(_ v: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.Palette.surface3)
                RoundedRectangle(cornerRadius: 1).fill(v > 0.88 ? Theme.Palette.warning : Theme.Palette.ready)
                    .frame(height: g.size.height * CGFloat(max(0, min(1, v))))
            }
        }
    }
}

struct MainLRSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmMute: Bool?

    var body: some View {
        let main = model.mainStrip
        let armed = model.mainArmed
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                statusCard(armed: armed)
                HStack(alignment: .top, spacing: Theme.Space.s) {
                    HStack(spacing: 6) {
                        MixerFader(value: model.faderValue(main), enabled: model.canFader(main),
                                   onChange: { model.faderChanged(main, to: $0) },
                                   onEnd: { model.faderEnded(main, at: $0) })
                        StripMeter(level: model.mainLR.l, dark: model.levelsStale)
                        StripMeter(level: model.mainLR.r, dark: model.levelsStale)
                    }
                    .frame(width: 110, height: 260)
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(X32Taper.label(model.faderValue(main)))
                            .font(Theme.Font.title.monospacedDigit()).foregroundStyle(Theme.Palette.text)
                        Text(main.muted ? "Main LR is muted" : "Main LR is on")
                            .font(Theme.Font.callout).foregroundStyle(main.muted ? Theme.Palette.warning : Theme.Palette.ready)
                        Spacer(minLength: 0)
                        muteButton(main, armed: armed)
                    }
                    .frame(maxHeight: 260)
                }
                .opacity(model.mixerLive ? 1 : 0.45)
                .allowsHitTesting(model.mixerLive)
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.gutter)
            .boothCanvas()
            .boothNavBar("Main LR")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .onDisappear { model.disarmMain() }   // closing the sheet always disarms
        .confirmationDialog(confirmMute == true ? "Mute Main LR? The room will go silent."
                                                : "Unmute Main LR? The room will hear the mix again.",
                            isPresented: Binding(get: { confirmMute != nil }, set: { if !$0 { confirmMute = nil } }),
                            titleVisibility: .visible) {
            Button(confirmMute == true ? "Mute Main LR" : "Unmute Main LR", role: confirmMute == true ? .destructive : nil) {
                if let m = confirmMute { model.setMainMuted(m) }
                confirmMute = nil
            }
            Button("Cancel", role: .cancel) { confirmMute = nil }
        }
    }

    @ViewBuilder private func statusCard(armed: Bool) -> some View {
        if !model.mainAllowed {
            note("lock.fill", "Enable Main LR control in BoothBrain Devices on Mac", Theme.Palette.text2)
            HoldToConfirmButton("Arm Main LR", seconds: 1.5, disabled: true) {}
        } else if !model.mixerFullControl {
            note("lock.fill", "Main LR needs full mixer control. Turn it on in BoothBrain Devices on Mac", Theme.Palette.text2)
            HoldToConfirmButton("Arm Main LR", seconds: 1.5, disabled: true) {}
        } else if armed {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(0, Int((model.mainArmedUntil ?? ctx.date).timeIntervalSince(ctx.date).rounded(.up)))
                HStack(spacing: Theme.Space.xs) {
                    Image(systemName: "lock.open.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Armed 0:\(String(format: "%02d", left))").font(Theme.Font.headline.monospacedDigit())
                        Text("Disarms after 15 s without a change, or when you close this.").font(Theme.Font.footnote)
                    }
                    Spacer(minLength: 0)
                    Button("Disarm") { model.disarmMain() }
                        .font(Theme.Font.callout.weight(.semibold))
                        .frame(minWidth: Theme.Size.minTouch, minHeight: Theme.Size.minTouch)
                }
                .foregroundStyle(Theme.Palette.warning)
                .padding(12)
                .background(Theme.Palette.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            }
        } else {
            note("lock.fill", "Main LR is locked. Hold to arm it for this session.", Theme.Palette.text2)
            HoldToConfirmButton("Arm Main LR", seconds: 1.5, disabled: !model.mixerLive) { model.armMain() }
        }
    }

    private func note(_ icon: String, _ text: String, _ color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(Theme.Font.callout).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func muteButton(_ main: MixerStrip, armed: Bool) -> some View {
        let enabled = model.canMute(main)
        let color = main.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button { confirmMute = !main.muted } label: {
            Text(main.muted ? "MUTED" : "OPEN")
                .font(Theme.Font.headline).kerning(0.6)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel("Main LR mute")
        .accessibilityValue(main.muted ? "Muted" : "Open")
    }
}
