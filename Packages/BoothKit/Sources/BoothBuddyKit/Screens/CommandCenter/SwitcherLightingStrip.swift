// Bottom strip: ATEM (left) and Lighting (right).
import SwiftUI
import BoothProtocol
import BoothDesign

struct SwitcherLightingStrip: View {
    @Environment(AppModel.self) private var model
    @State private var showCues = false
    @State private var showPreview = false
    @State private var confirmCut = false
    /// Program/preview as shown when Cut was tapped; the confirmed cut expects exactly these (stale_state otherwise).
    @State private var cutSeen: (program: Int?, preview: Int?)?

    private var atem: ATEMState { model.snapshot.atem }
    private var atemOffline: Bool {
        guard let s = model.link(.atem)?.status else { return false }
        return s == .offline || s == .disabled
    }
    private var lighting: LightingState { model.snapshot.lighting }
    private var lastCue: LightCue? { lighting.cues.first { $0.id == lighting.lastCueId } }
    /// A Brain that predates controlArmed sends nil; only an explicit false disarms.
    private var atemDisarmed: Bool { atem.controlArmed == false }
    private var canPreview: Bool { model.can("atem.preview") && !atemDisarmed && !atem.inputs.isEmpty }
    private var canCut: Bool { model.can("atem.cut") && !atemDisarmed }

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
        .confirmationDialog("Set preview", isPresented: $showPreview, titleVisibility: .visible) {
            ForEach(atem.inputs) { input in
                Button(input.longName.isEmpty ? input.shortName : input.longName) { model.setPreview(input.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Cut \(inputName(cutSeen?.preview ?? atem.previewInput)) to program? It goes on air.",
                            isPresented: $confirmCut, titleVisibility: .visible) {
            Button("Cut") {
                if let seen = cutSeen { model.cut(expectProgram: seen.program, expectPreview: seen.preview) }
                cutSeen = nil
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
                    if canPreview {
                        Button { showPreview = true } label: { inputTile("PVW", input: atem.previewInput, ring: Theme.Palette.ready) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Preview \(inputName(atem.previewInput))")
                            .accessibilityHint("Choose the preview input")
                    } else {
                        inputTile("PVW", input: atem.previewInput, ring: Theme.Palette.ready)
                    }
                }
                if atemDisarmed {
                    Text("Switcher control disarmed on the Brain")
                        .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                        .fixedSize(horizontal: false, vertical: true)
                } else if canCut {
                    Button {
                        cutSeen = (atem.programInput, atem.previewInput)
                        confirmCut = true
                    } label: {
                        Label("Cut", systemImage: "scissors")
                            .font(Theme.Font.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Palette.text)
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                            .background(Theme.Palette.surface2, in: Capsule())
                            .overlay(Capsule().stroke(Theme.Palette.hairlineStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(atem.previewInput == nil || atem.inTransition == true)
                    .accessibilityLabel("Cut preview to program")
                    .accessibilityHint("Asks to confirm first")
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

    private func inputName(_ input: Int?) -> String {
        atem.inputs.first { $0.id == input }?.shortName ?? (input.map { "\($0)" } ?? "--")
    }

    private func inputTile(_ label: String, input: Int?, ring: Color) -> some View {
        let name = inputName(input)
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
                    Text(lastTitle)
                        .font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text).lineLimit(1)
                    if let sub = lastCue?.subtitle, !sub.isEmpty {
                        Text(sub).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                    }
                    if let sent = sentText {
                        Text(sent).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(lighting.cues.isEmpty)
            .accessibilityHint("Choose a lighting cue to send")
            if showNext || showPrevious {
                HStack(spacing: Theme.Space.xs) {
                    if showPrevious {
                        stepButton(showNext ? nil : "Previous cue", label: "Previous cue", system: "backward.end.fill") {
                            model.previousCue()
                        }
                    }
                    if showNext {
                        stepButton(showPrevious ? nil : "Next cue", label: "Next cue", system: "forward.end.fill") {
                            model.nextCue()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Older Brains send no nextConfigured: keep Next as before. Previous needs an explicit true.
    private var showNext: Bool { lighting.nextConfigured ?? true }
    private var showPrevious: Bool { lighting.previousConfigured == true }

    /// After next / previous the Brain clears lastCueId: no cue is named, only the step that was sent.
    private var stepAction: String? {
        guard lighting.lastCueId == nil, let a = lighting.lastAction, a == "next" || a == "previous" else { return nil }
        return a
    }

    private var lastTitle: String {
        if let lastCue { return lastCue.name }
        if let stepAction { return stepAction == "next" ? "Next" : "Previous" }
        return "No cue sent"
    }

    /// Lighting is send-only: never shown as confirmed.
    private var sentText: String? {
        guard let ms = lighting.lastSentMs, lastCue != nil || stepAction != nil else { return nil }
        let time = Self.clock.string(from: Date(timeIntervalSince1970: Double(ms - model.clockOffsetMs) / 1000))
        return "\(stepAction.map { "\($0) " } ?? "")sent \(time) · unconfirmed"
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    /// Title nil = icon only (both buttons share a half-width card).
    private func stepButton(_ title: String?, label: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let title { Label(title, systemImage: system) } else { Image(systemName: system) }
            }
            .font(Theme.Font.footnote.weight(.semibold))
            .foregroundStyle(Theme.Palette.accent)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
            .background(Theme.Palette.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
