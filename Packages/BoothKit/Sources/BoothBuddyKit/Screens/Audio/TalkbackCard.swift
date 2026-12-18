// LANE L2: Talkback card (hold to talk) and target pills.
import SwiftUI
import BoothDesign
import BoothProtocol

struct TalkbackCard: View {
    @Environment(AppModel.self) private var model
    @State private var pressing = false

    private var onAir: Bool { model.pttUI == .onAir }
    private var armed: Bool { model.config.talkbackArmed }
    private var micDenied: Bool { model.micPermission == .denied }
    private var enabled: Bool { armed && !micDenied }
    private var target: TalkTarget? { model.selectedTarget }
    private var targetName: String { target?.name ?? "No target" }

    private var statusText: String {
        switch model.pttUI {
        case .idle: return "Hold to talk"
        case .opening: return "Opening…"
        case .onAir: return "Talking…"
        case .closing: return "Closing…"
        case .denied(let reason): return reason.plainText
        }
    }

    private var blockedText: String? {
        if !armed { return "Talkback not armed on Booth Brain" }
        if micDenied { return "Microphone access is off in Settings" }
        return nil
    }

    private var targets: [TalkTarget] {
        model.config.talkTargets + [TalkTarget(id: "all", name: "All")]
    }

    var body: some View {
        if model.talkbackConfigured { configured } else { notSetUpCard }
    }

    /// Talkback is off on the Brain (opt-in). Nothing to hold; tapping says where to turn it on.
    private var notSetUpCard: some View {
        Button { model.showTalkbackSetup() } label: {
            VStack(spacing: Theme.Space.xs) {
                Image(systemName: "mic.slash").font(.system(size: 34, weight: .semibold)).foregroundStyle(Theme.Palette.text3)
                Text("Talkback is not set up").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                Text("Set up a talkback channel in BoothBrain Devices on Mac")
                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2).multilineTextAlignment(.center)
            }
            .padding(Theme.Space.s)
            .frame(maxWidth: .infinity)
            .background(Theme.Palette.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.Palette.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Talkback is not set up")
    }

    private var configured: some View {
        VStack(spacing: Theme.Space.s) {
            card
            if model.otherOnAir && model.can("ptt.kill") { endTalkbackRow }
            HStack(spacing: Theme.Space.xs) {
                ForEach(targets) { t in
                    Button { model.selectTarget(t.id) } label: {
                        Pill(t.name, selected: t.id == model.selectedTargetId)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(t.id == model.selectedTargetId ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            if model.micPermission == .undetermined { model.requestMicPermission() }
        }
    }

    private var card: some View {
        VStack(spacing: Theme.Space.s) {
            HStack(spacing: 6) {
                Spacer()
                if onAir { StatusDot(Theme.Palette.accent) }
                Text("ON AIR TO \(targetName.uppercased())")
                    .font(Theme.Font.caption).kerning(0.8)
                    .foregroundStyle(onAir ? Theme.Palette.accent : Theme.Palette.text3)
            }
            holdButton
            Text(blockedText ?? statusText)
                .font(Theme.Font.headline)
                .foregroundStyle(blockedText != nil ? Theme.Palette.warning : Theme.Palette.text)
                .multilineTextAlignment(.center)
            Text(talkingLine)
                .font(Theme.Font.callout)
                .foregroundStyle(onAir ? Theme.Palette.accent : Theme.Palette.text2)
                .multilineTextAlignment(.center)
        }
        .padding(Theme.Space.s)
        .frame(maxWidth: .infinity)
        .background(onAir ? Theme.Palette.accentSoft : Theme.Palette.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            .stroke(onAir ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
        .animation(.easeInOut(duration: 0.2), value: onAir)
    }

    /// Someone else holds talkback. Ending it only ever closes, so no confirm.
    private var endTalkbackRow: some View {
        let who = model.ptt.holderName ?? "Someone"
        return HStack(spacing: Theme.Space.xs) {
            StatusDot(model.ptt.state == .open ? Theme.Palette.live : Theme.Palette.warning)
            Text(model.ptt.state == .open ? "\(who) is on air" : "\(who) is opening talkback").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(1)
            Spacer(minLength: Theme.Space.xs)
            Button { model.killTalkback() } label: {
                Label("End talkback", systemImage: "mic.slash.fill")
                    .font(Theme.Font.callout.weight(.semibold))
                    .foregroundStyle(Theme.Palette.text)
                    .padding(.horizontal, Theme.Space.s)
                    .frame(minHeight: Theme.Size.minTouch)
                    .background(Theme.Palette.surface2, in: Capsule())
                    .overlay(Capsule().stroke(Theme.Palette.hairlineStrong, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End talkback for \(who)")
        }
        .padding(.horizontal, Theme.Space.xxs)
    }

    private var talkingLine: String {
        var s = "Talking to \(targetName)"
        if let d = target?.detail, !d.isEmpty { s += " · \(d)" }
        return s
    }

    private var holdButton: some View {
        let size: CGFloat = 150
        return ZStack {
            if onAir {
                Circle().fill(Theme.Palette.accent.opacity(0.10)).frame(width: size + 70, height: size + 70)
                Circle().fill(Theme.Palette.accent.opacity(0.18)).frame(width: size + 36, height: size + 36)
                Circle().stroke(Theme.Palette.accentLine, lineWidth: 1).frame(width: size + 14, height: size + 14)
            }
            Circle()
                .fill(onAir ? Theme.Palette.accent : Theme.Palette.surface3)
                .frame(width: size, height: size)
                .overlay(Circle().stroke(Theme.Palette.hairlineStrong, lineWidth: 1))
                .shadow(color: onAir ? Theme.Palette.accent.opacity(0.5) : .clear, radius: 24)
            Image(systemName: "waveform")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(onAir ? Theme.Palette.canvas : Theme.Palette.text)
        }
        .frame(height: size + 76)
        .contentShape(Circle())
        .opacity(enabled ? 1 : 0.4)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard enabled, !pressing else { return }
                    pressing = true
                    model.pttPress()
                }
                .onEnded { _ in
                    guard pressing else { return }
                    pressing = false
                    model.pttRelease()
                }
        )
        .allowsHitTesting(enabled)
        .onChange(of: enabled) { _, now in
            if !now && pressing { pressing = false; model.pttRelease() }
        }
        .accessibilityElement()
        .accessibilityLabel("Hold to talk")
        .accessibilityHint("Press and hold to talk to \(targetName)")
        .accessibilityAddTraits(.isButton)
    }
}
