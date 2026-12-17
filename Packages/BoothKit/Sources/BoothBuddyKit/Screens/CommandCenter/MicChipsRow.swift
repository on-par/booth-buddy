// Audio · Mics: up to four chips, tap to toggle mute.
import SwiftUI
import BoothProtocol
import BoothDesign

struct MicChipsRow: View {
    @Environment(AppModel.self) private var model
    @State private var pendingMute: MixerChannel?

    private var mics: [MixerChannel] { Array(model.snapshot.mixer.channels.prefix(4)) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            NavigationLink(value: Route.audio) {
                SectionHeader("Audio · Mics", trailing: "Tap to mute or open", chevron: true)
                    .frame(minHeight: Theme.Size.minTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if mics.isEmpty {
                Text("No mics reported yet")
                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                    .padding(.horizontal, Theme.Space.xxs)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Space.xs),
                                    GridItem(.flexible(), spacing: Theme.Space.xs)],
                          spacing: Theme.Space.xs) {
                    ForEach(mics) { ch in chip(ch) }
                }
            }
        }
        .confirmationDialog(pendingMute.map { "Mute \($0.name)?" } ?? "Mute mic?",
                            isPresented: Binding(get: { pendingMute != nil }, set: { if !$0 { pendingMute = nil } }),
                            titleVisibility: .visible) {
            Button("Mute", role: .destructive) {
                if let ch = pendingMute { model.toggleMute(channel: ch.id) }
                pendingMute = nil
            }
            Button("Cancel", role: .cancel) { pendingMute = nil }
        }
    }

    private func chip(_ ch: MixerChannel) -> some View {
        let color = ch.muted ? Theme.Palette.warning : Theme.Palette.ready
        return Button {
            if ch.muted { model.toggleMute(channel: ch.id) } else { pendingMute = ch }
        } label: {
            HStack(spacing: 8) {
                StatusDot(color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ch.name).font(Theme.Font.callout.weight(.semibold))
                        .foregroundStyle(Theme.Palette.text).lineLimit(1)
                    Text(ch.muted ? "Muted" : "Open").font(Theme.Font.footnote).foregroundStyle(color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.s - 4)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Theme.Palette.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .stroke(ch.muted ? Theme.Palette.warning.opacity(0.4) : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(ch.name), \(ch.muted ? "muted" : "open")")
        .accessibilityHint(ch.muted ? "Double tap to open" : "Double tap to mute")
    }
}
