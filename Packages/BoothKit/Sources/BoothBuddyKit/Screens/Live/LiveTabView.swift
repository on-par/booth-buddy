// Live tab (default): service / connection eyebrow, NOW · PCO LIVE hero, ProPresenter LIVE / NEXT, a compact status
// strip (ATEM program / preview, Stream / REC, Lightkey last sent) and the LIVE STRIPS row.
import SwiftUI
import BoothProtocol
import BoothDesign

struct LiveTabView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                eyebrow
                DevicesHealthRow()
                InlineComms()
                NowPlayingCard()
                SlidesCard(mode: .live)
                LiveStatusStrip()
                LiveStripsRow()
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.top, Theme.Space.xs)
            // Generous clearance so the Live Strips row scrolls fully clear of the tab bar.
            .padding(.bottom, Theme.Space.xxl)
        }
        .scrollIndicators(.hidden)
        .boothCanvas()
        .navigationTitle("Live")
        .toolbar(.hidden, for: .navigationBar)
    }

    private var eyebrow: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(model.snapshot.pco.serviceLabel.isEmpty ? "Booth Buddy" : model.snapshot.pco.serviceLabel)
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Palette.text2)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.xs)
            StatusDot(model.isConnected ? Theme.Palette.ready : Theme.Palette.warning)
            Text(model.isConnected ? "\(model.brainName) connected" : "Reconnecting…")
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Palette.text2)
                .lineLimit(1)
            if model.simMode { TagPill("Sim", color: Theme.Palette.accent) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two compact read-only cards. Tapping either opens the Room tab with the full controls.
struct LiveStatusStrip: View {
    @Environment(AppModel.self) private var model

    private var atem: ATEMState { model.snapshot.atem }
    private var lighting: LightingState { model.snapshot.lighting }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.xs) {
            Button { model.selectedTab = .room } label: { Card(padding: 12) { atemContent } }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the Room tab")
            Button { model.selectedTab = .room } label: { Card(padding: 12) { lightContent } }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the Room tab")
        }
    }

    private func inputName(_ input: Int?) -> String {
        atem.inputs.first { $0.id == input }?.shortName ?? (input.map { "\($0)" } ?? "--")
    }

    private var atemOffline: Bool {
        guard let s = model.link(.atem)?.status else { return false }
        return s == .offline || s == .disabled
    }

    private var atemContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ATEM").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
            if atemOffline {
                Text("Offline").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
            } else {
                HStack(spacing: 6) {
                    tally("PGM", inputName(atem.programInput), Theme.Palette.live)
                    tally("PVW", inputName(atem.previewInput), Theme.Palette.ready)
                }
                HStack(spacing: 4) {
                    TagPill("Stream", color: atem.streaming ? Theme.Palette.live : Theme.Palette.text3, filled: atem.streaming)
                    TagPill("REC", color: atem.recording ? Theme.Palette.live : Theme.Palette.text3)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func tally(_ label: String, _ name: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(Theme.Font.caption).foregroundStyle(color)
            Text(name).font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lightContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("LIGHTKEY").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
            Text(LightingText.lastTitle(lighting))
                .font(Theme.Font.callout.weight(.semibold)).foregroundStyle(Theme.Palette.text).lineLimit(1)
            if let sent = LightingText.sentLine(lighting, offsetMs: model.clockOffsetMs) {
                Text(sent).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

/// Honest lighting wording: the console never confirms a cue, so it is only ever "last sent · unconfirmed".
enum LightingText {
    static func lastCue(_ l: LightingState) -> LightCue? { l.cues.first { $0.id == l.lastCueId } }

    /// After next / previous the Brain clears lastCueId: only the step that was sent is named.
    static func stepAction(_ l: LightingState) -> String? {
        guard l.lastCueId == nil, let a = l.lastAction, a == "next" || a == "previous" else { return nil }
        return a
    }

    static func lastTitle(_ l: LightingState) -> String {
        if let c = lastCue(l) { return c.name }
        if let s = stepAction(l) { return s == "next" ? "Next" : "Previous" }
        return "No cue sent"
    }

    static func sentLine(_ l: LightingState, offsetMs: Int64) -> String? {
        guard let ms = l.lastSentMs, lastCue(l) != nil || stepAction(l) != nil else { return nil }
        return "last sent \(CCFormat.time(brainMs: ms, offsetMs: offsetMs)) · unconfirmed"
    }
}
