// LANE L2: Mic list with meters and mute buttons.
import SwiftUI
import BoothDesign
import BoothProtocol

struct MicListSection: View {
    @Environment(AppModel.self) private var model
    @State private var pendingMute: MixerChannel?

    private var channels: [MixerChannel] { model.snapshot.mixer.channels }

    var body: some View {
        let muted = channels.filter(\.muted).count
        VStack(spacing: Theme.Space.xs) {
            SectionHeader("Mics", trailing: "\(channels.count - muted) open · \(muted) muted")
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { idx, ch in
                        if idx > 0 { Divider().overlay(Theme.Palette.hairline) }
                        row(ch)
                    }
                }
            }
        }
        .confirmationDialog(
            pendingMute.map { "Mute \($0.name)?" } ?? "Mute mic?",
            isPresented: Binding(get: { pendingMute != nil }, set: { if !$0 { pendingMute = nil } }),
            titleVisibility: .visible
        ) {
            Button("Mute", role: .destructive) {
                if let ch = pendingMute { model.toggleMute(channel: ch.id) }
                pendingMute = nil
            }
            Button("Cancel", role: .cancel) { pendingMute = nil }
        } message: {
            Text("This mic is open. Muting it takes it out of the mix.")
        }
    }

    private func row(_ ch: MixerChannel) -> some View {
        HStack(spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ch.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
                Text(subtitle(ch)).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3).lineLimit(1)
            }
            .frame(minWidth: 96, alignment: .leading)
            .layoutPriority(1)
            Spacer(minLength: Theme.Space.xxs)
            MeterBar(level: ch.muted ? 0 : model.level(for: ch.id), segments: 16)
            muteButton(ch)
        }
        .padding(.horizontal, Theme.Space.s)
        .padding(.vertical, Theme.Space.xs)
        .frame(minHeight: 60)
    }

    private func subtitle(_ ch: MixerChannel) -> String {
        if let role = ch.role, !role.isEmpty { return "\(role) · Ch \(ch.id)" }
        return "Ch \(ch.id)"
    }

    private func muteButton(_ ch: MixerChannel) -> some View {
        let color = ch.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button {
            if ch.muted { model.toggleMute(channel: ch.id) } else { pendingMute = ch }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: ch.muted ? "mic.slash" : "mic")
                Text(ch.muted ? "MUTED" : "OPEN")
            }
            .font(Theme.Font.caption.weight(.bold))
            .kerning(0.6)
            .foregroundStyle(color)
            .frame(width: 84, height: Theme.Size.minTouch)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(ch.name), \(ch.muted ? "muted" : "open")")
        .accessibilityHint(ch.muted ? "Opens the mic" : "Mutes the mic")
    }
}
