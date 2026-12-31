// ProPresenter. Live tab (.live): the live slide as ProPresenter shows it (image, text fallback), NEXT slide text, Next slide, Stage Message. Room tab (.full): adds
// Previous, the slide list (jump needs pp.jump) and timers.
import SwiftUI
import UIKit
import BoothProtocol
import BoothDesign

struct SlidesCard: View {
    enum Mode { case live, full }
    @Environment(AppModel.self) private var model
    var mode: Mode = .live
    @State private var stageSheet = false

    private var pp: PPState { model.snapshot.pp }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("ProPresenter", trailing: slideCounter)
            SlideScreen(image: Self.liveImage(model.snapshot.ppThumbnail, pp), text: pp.current?.text,
                        caption: pp.presentationName)
            slideTile(label: "NEXT", text: pp.next?.text, live: false)
            HStack(spacing: Theme.Space.xs) {
                if mode == .full { stepButton("Previous", system: "chevron.left") { model.triggerSlide(.previous) } }
                stepButton("Next slide", system: "chevron.right") { model.triggerSlide(.next) }
                stepButton("Stage Message", system: "text.bubble") { stageSheet = true }
            }
            if !pp.stageMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "text.bubble.fill").font(Theme.Font.footnote)
                    (Text("Stage note: \(pp.stageMessage)")
                        + Text(pp.stageMessageFrom.map { " · from \($0)" } ?? ""))
                        .font(Theme.Font.footnote)
                }
                .foregroundStyle(Theme.Palette.warning)
                .padding(.horizontal, Theme.Space.xxs)
            }
            if mode == .full {
                if let slides = pp.slides, !slides.isEmpty, model.can("pp.jump") { slideList(slides) }
                if let timers = pp.timers, !timers.isEmpty {
                    Card(padding: 12) {
                        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                            Text("TIMERS").font(Theme.Font.caption).kerning(0.6).foregroundStyle(Theme.Palette.text3)
                            ForEach(timers) { timerRow($0) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $stageSheet) { StageMessageSheet() }
    }

    private func slideList(_ slides: [PPSlide]) -> some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(slides) { s in
                    let live = s.index == pp.slideIndex
                    Button { model.triggerSlide(index: s.index) } label: {
                        HStack(spacing: Theme.Space.xs) {
                            Text("\(s.index + 1)").font(Theme.Font.footnote.monospacedDigit())
                                .foregroundStyle(live ? Theme.Palette.live : Theme.Palette.text3).frame(width: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                if let g = s.group, !g.isEmpty {
                                    Text(g.uppercased()).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3)
                                }
                                Text(s.text.isEmpty ? (s.label ?? "Slide") : s.text)
                                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if live { TagPill("Live", color: Theme.Palette.live, filled: true) }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: Theme.Size.minTouch + 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Slide \(s.index + 1)\(live ? ", live" : "")")
                    if s.id != slides.last?.id { Divider().overlay(Theme.Palette.hairline) }
                }
            }
        }
    }

    private func timerRow(_ t: PPTimerState) -> some View {
        let running = t.state == "running"
        return HStack(spacing: Theme.Space.xs) {
            VStack(alignment: .leading, spacing: 1) {
                Text(t.name).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(1)
                Text(t.state).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.xxs)
            Text(t.display)
                .font(Theme.Font.headline.monospacedDigit())
                .foregroundStyle(t.state == "overrun" ? Theme.Palette.warning : Theme.Palette.text)
                .lineLimit(1)
            timerButton(running ? "stop.fill" : "play.fill", label: "\(running ? "Stop" : "Start") \(t.name)") {
                model.timer(t.id, running ? .stop : .start)
            }
            timerButton("arrow.counterclockwise", label: "Reset \(t.name)") { model.timer(t.id, .reset) }
        }
        .accessibilityElement(children: .contain)
    }

    private func timerButton(_ system: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(Theme.Font.callout.weight(.semibold))
                .foregroundStyle(Theme.Palette.text)
                .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
                .background(Theme.Palette.surface2, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var slideCounter: String? {
        guard let i = pp.slideIndex, let n = pp.slideCount else { return nil }
        return "Slide \(i + 1) of \(n)"
    }

    /// The live slide image, decoded once per thumbnail (the snapshot redraws this card often).
    @MainActor private static var imageCache: (key: Int64, image: Image)?

    @MainActor static func liveImage(_ t: PPThumbnail?, _ pp: PPState) -> Image? {
        guard let t, t.slideIndex == pp.slideIndex, t.presentationUUID == pp.presentationUUID else { return nil }
        if let c = imageCache, c.key == t.capturedMs { return c.image }
        guard let d = t.imageData, let ui = UIImage(data: d) else { return nil }
        let img = Image(uiImage: ui)
        imageCache = (t.capturedMs, img)
        return img
    }

    private func slideTile(label: String, text: String?, live: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [Theme.Palette.surface3, Theme.Palette.surface],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(text?.isEmpty == false ? text! : "No slide")
                .font(Theme.Font.callout.weight(.semibold))
                .foregroundStyle(Theme.Palette.text)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, Theme.Space.xs)
                .padding(.top, Theme.Space.s)
        }
        .frame(maxWidth: .infinity, minHeight: live ? 96 : 60)
        .overlay(alignment: .topLeading) {
            Text(label)
                .font(Theme.Font.caption).kerning(0.8)
                .foregroundStyle(live ? Theme.Palette.live : Theme.Palette.text2)
                .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
            .stroke(live ? Theme.Palette.live : Theme.Palette.hairline, lineWidth: live ? 2 : 1))
        .opacity(live ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }

    private func stepButton(_ title: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: system)
                .font(Theme.Font.callout.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Theme.Palette.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                .background(Theme.Palette.surface2, in: Capsule())
                .overlay(Capsule().stroke(Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// Send or clear the ProPresenter stage message.
struct StageMessageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if !model.snapshot.pp.stageMessage.isEmpty {
                    Text("On stage now: \(model.snapshot.pp.stageMessage)")
                        .font(Theme.Font.callout).foregroundStyle(Theme.Palette.warning)
                }
                TextField("Message for the stage display", text: $text, axis: .vertical)
                    .font(Theme.Font.body)
                    .lineLimit(2...4)
                    .padding(Theme.Space.s)
                    .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                PrimaryPillButton("Send to stage", systemImage: "paperplane.fill", fullWidth: true) {
                    model.sendStageMessage(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                if !model.snapshot.pp.stageMessage.isEmpty {
                    Button("Clear stage message", role: .destructive) { model.clearStageMessage(); dismiss() }
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                }
                Spacer()
            }
            .padding(Theme.Space.gutter)
            .boothCanvas()
            .boothNavBar("Stage Message")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }
}
