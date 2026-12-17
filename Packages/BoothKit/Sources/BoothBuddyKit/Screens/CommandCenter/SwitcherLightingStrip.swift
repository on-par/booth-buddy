// Bottom strip: ATEM (left) and Lighting (right).
import SwiftUI
import BoothProtocol
import BoothDesign

struct SwitcherLightingStrip: View {
    @Environment(AppModel.self) private var model
    @State private var showCues = false

    private var atem: ATEMState { model.snapshot.atem }
    private var atemOffline: Bool {
        guard let s = model.link(.atem)?.status else { return false }
        return s == .offline || s == .disabled
    }
    private var lighting: LightingState { model.snapshot.lighting }
    private var lastCue: LightCue? { lighting.cues.first { $0.id == lighting.lastCueId } }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.xs) {
            Card(padding: 12) { atemContent }
            Card(padding: 12) { lightingContent }
        }
        .confirmationDialog("Send lighting cue", isPresented: $showCues, titleVisibility: .visible) {
            ForEach(lighting.cues) { cue in
                Button(cue.name) { model.triggerCue(cue.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: ATEM

    private var atemContent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("ATEM MINI PRO ISO").font(Theme.Font.caption).kerning(0.6)
                .foregroundStyle(Theme.Palette.text3).lineLimit(1).minimumScaleFactor(0.7)
            if atemOffline {
                HStack(spacing: 6) {
                    StatusDot(Theme.Palette.text3)
                    Text("ATEM offline").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                }
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            } else {
                badges
                HStack(spacing: Theme.Space.xs) {
                    inputTile("PGM", input: atem.programInput, ring: Theme.Palette.live)
                    inputTile("PVW", input: atem.previewInput, ring: Theme.Palette.ready)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var badges: some View {
        if atem.streaming || atem.recording {
            HStack(spacing: 6) {
                if atem.streaming { TagPill("Stream", color: Theme.Palette.live, filled: true) }
                if atem.recording {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        TagPill("REC \(CCFormat.clock(recordSec))", color: Theme.Palette.live)
                    }
                }
            }
        }
    }

    private var recordSec: Int {
        let base = atem.recordDurationSec ?? 0
        guard atem.asOfMs > 0 else { return base }
        return base + max(0, Int((model.brainNowMs - atem.asOfMs) / 1000))
    }

    private func inputTile(_ label: String, input: Int?, ring: Color) -> some View {
        let name = atem.inputs.first { $0.id == input }?.shortName ?? (input.map { "\($0)" } ?? "--")
        return VStack(spacing: 2) {
            Text(label).font(Theme.Font.caption).foregroundStyle(ring)
            Text(name).font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ring, lineWidth: 2))
        .accessibilityElement(children: .combine)
    }

    // MARK: Lighting

    private var lightingContent: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("LIGHTING").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
            Button { showCues = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(lastCue?.name ?? "No cue sent")
                        .font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    if let sub = lastCue?.subtitle, !sub.isEmpty {
                        Text(sub).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                    }
                    Text("last sent").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(lighting.cues.isEmpty)
            Button { model.nextCue() } label: {
                Label("Next cue", systemImage: "forward.end.fill")
                    .font(Theme.Font.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Palette.accent)
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                    .background(Theme.Palette.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
