// Room tab: Lightkey (last sent, pinned scenes, All Scenes), ATEM controls (respects controlArmed; Cut asks first)
// and the full ProPresenter controls (slides, stage message, timers).
import SwiftUI
import BoothProtocol
import BoothDesign

struct RoomTabView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                LightkeyCard()
                ATEMCard()
                SlidesCard(mode: .full)
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.vertical, Theme.Space.s)
        }
        .scrollIndicators(.hidden)
        .boothCanvas()
        .boothNavBar("Room")
    }
}

// MARK: ATEM

struct ATEMCard: View {
    @Environment(AppModel.self) private var model
    @State private var showPreview = false
    @State private var confirmCut = false
    /// Program/preview as shown when Cut was tapped; the confirmed cut expects exactly these (stale_state otherwise).
    @State private var cutSeen: (program: Int?, preview: Int?)?

    private var atem: ATEMState { model.snapshot.atem }
    private var offline: Bool {
        guard let s = model.link(.atem)?.status else { return false }
        return s == .offline || s == .disabled
    }
    /// A Brain that predates controlArmed sends nil; only an explicit false disarms.
    private var disarmed: Bool { atem.controlArmed == false }
    private var canPreview: Bool { model.can("atem.preview") && !disarmed && !atem.inputs.isEmpty }
    private var canCut: Bool { model.can("atem.cut") && !disarmed }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader(atem.model ?? "ATEM", trailing: offline ? "offline" : nil)
            Card(padding: 12) {
                if offline {
                    HStack(spacing: 6) {
                        StatusDot(Theme.Palette.text3)
                        Text("ATEM offline").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                } else {
                    content
                }
            }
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
            Button("Cancel", role: .cancel) { cutSeen = nil }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: 6) {
                TagPill("Stream", color: atem.streaming ? Theme.Palette.live : Theme.Palette.text3, filled: atem.streaming)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    TagPill(atem.recording ? "REC \(CCFormat.clock(recordSec))" : "REC off",
                            color: atem.recording ? Theme.Palette.live : Theme.Palette.text3)
                }
                Spacer()
            }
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
            if canPreview, !atem.inputs.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: Theme.Space.xs)], spacing: Theme.Space.xs) {
                    ForEach(atem.inputs) { input in
                        let pvw = input.id == atem.previewInput, pgm = input.id == atem.programInput
                        Button { model.setPreview(input.id) } label: {
                            Text(input.shortName)
                                .font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                                .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(pgm ? Theme.Palette.live : (pvw ? Theme.Palette.ready : Theme.Palette.hairline),
                                            lineWidth: pgm || pvw ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Preview \(input.longName.isEmpty ? input.shortName : input.longName)")
                    }
                }
            }
            if disarmed {
                Text("Switcher control disarmed on the Brain")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                    .fixedSize(horizontal: false, vertical: true)
            } else if canCut {
                Button {
                    cutSeen = (atem.programInput, atem.previewInput)
                    confirmCut = true
                } label: {
                    Label("Cut", systemImage: "scissors")
                        .font(Theme.Font.callout.weight(.semibold))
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
        VStack(spacing: 2) {
            Text(label).font(Theme.Font.caption).foregroundStyle(ring)
            Text(inputName(input)).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ring, lineWidth: 2))
        .accessibilityElement(children: .combine)
    }
}
