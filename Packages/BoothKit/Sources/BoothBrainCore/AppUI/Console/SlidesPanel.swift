// Slides tab: the live slide as ProPresenter renders it (image, text fallback), next slide, slide grid (jump), previous/next, stage message, ProPresenter timers.
import SwiftUI
import BoothDesign
import BoothProtocol

public struct SlidesPanel: View {
    let store: ConsoleStore
    @State private var stage = ""
    @State private var notice: String?
    public init(store: ConsoleStore) { self.store = store }

    public var body: some View {
        let pp = store.snapshot.pp
        PanelScaffold("Slides", sim: store.isSim("propresenter"), stale: store.isStale("pp", after: 60)) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        SectionHeader(pp.presentationName ?? "No presentation", trailing: positionText(pp))
                        HStack(alignment: .top, spacing: Theme.Space.s) {
                            SlideScreen(image: liveSlideImage(store), text: pp.current?.text, caption: pp.presentationName)
                                .frame(maxWidth: 520)
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text("NEXT").font(Theme.Font.caption).kerning(0.8).foregroundStyle(Theme.Palette.text3)
                                Text(pp.next?.text ?? "none").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                                    .lineLimit(4)
                                Spacer(minLength: 0)
                                HStack {
                                    Button { Task { await store.slide(.previous) } } label: { Label("Previous", systemImage: "chevron.left") }
                                    Button { Task { await store.slide(.next) } } label: { Label("Next", systemImage: "chevron.right") }
                                }
                                .controlSize(.large)
                                .disabled(!store.can("pp.basic"))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                grid(pp)
                stageCard(pp)
                timersCard(pp.timers ?? [])
            }
        }
    }

    private func positionText(_ pp: PPState) -> String? {
        guard let i = pp.slideIndex else { return nil }
        return "Slide \(i + 1) of \(pp.slideCount.map(String.init) ?? "?")"
    }

    @ViewBuilder private func grid(_ pp: PPState) -> some View {
        let slides = pp.slides ?? []
        let canJump = store.can("pp.jump")
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Slides", trailing: canJump ? nil : "jump not permitted")
            if let notice { Text(notice).font(Theme.Font.caption).foregroundStyle(Theme.Palette.warning) }
            if slides.isEmpty {
                Text("No slide list").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Theme.Space.xs)], spacing: Theme.Space.xs) {
                ForEach(slides) { s in
                    SlideTile(slide: s, current: s.index == pp.slideIndex, disabled: !canJump) {
                        jump(s.index, pp.presentationUUID)
                    }
                }
            }
        }
    }

    private func jump(_ index: Int, _ uuid: String?) {
        notice = nil
        Task {
            let ack = await store.perform(.ppTriggerIndex(PPTriggerIndex(index: index, presentationUUID: uuid)))
            if ack.code == AckCode.staleState.rawValue { notice = "Presentation changed. Check the slide list and try again" }
        }
    }

    private func stageCard(_ pp: PPState) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Stage message")
                HStack {
                    TextField("Stage message", text: $stage).textFieldStyle(.roundedBorder)
                    Button("Send") { Task { await store.stageMessage(stage) } }.disabled(stage.isEmpty)
                    Button("Clear") { stage = ""; Task { await store.stageMessage("") } }.disabled(pp.stageMessage.isEmpty)
                }
                .disabled(!store.can("pp.basic"))
                Text(stageLine(pp)).font(Theme.Font.caption)
                    .foregroundStyle(pp.stageMessage.isEmpty ? Theme.Palette.text3 : Theme.Palette.accent)
            }
        }
    }

    private func timersCard(_ timers: [PPTimerState]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Timers")
                if timers.isEmpty {
                    Text("No timers").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
                ForEach(timers) { t in
                    HStack {
                        Text(t.name).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
                        Spacer()
                        Text(t.state).font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                        Text(t.display).font(Theme.Font.headline.monospacedDigit()).foregroundStyle(Theme.Palette.text)
                        Button("Start") { timer(t.id, .start) }.disabled(timerRunning(t.state))
                        Button("Stop") { timer(t.id, .stop) }.disabled(!timerRunning(t.state))
                        Button("Reset") { timer(t.id, .reset) }
                    }
                    .disabled(!store.can("pp.basic"))
                }
            }
        }
    }

    private func timer(_ id: String, _ op: TimerOp) {
        Task { await store.perform(.ppTimer(PPTimer(timerId: id, op: op))) }
    }
}

private func timerRunning(_ state: String) -> Bool { state == "running" || state == "overrunning" }

private func stageLine(_ pp: PPState) -> String {
    if pp.stageMessage.isEmpty { return "No stage message" }
    return "Stage: \(pp.stageMessage)" + (pp.stageMessageFrom.map { " (from \($0))" } ?? "")
}

private struct SlideTile: View {
    let slide: PPSlide
    let current: Bool
    let disabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(["\(slide.index + 1)", slide.group, slide.label].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.Font.caption).foregroundStyle(current ? Theme.Palette.accent : Theme.Palette.text3)
                Text(slide.text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text).lineLimit(3)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile).fill(current ? Theme.Palette.accentSoft : Theme.Palette.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile)
                .stroke(current ? Theme.Palette.accentLine : Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

public struct SlidesCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let pp = store.snapshot.pp
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack {
                Text(pp.presentationName ?? "No presentation").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                Spacer()
                if store.isSim("propresenter") { TagPill("SIM", color: Theme.Palette.accent) }
            }
            SlideScreen(image: liveSlideImage(store), text: pp.current?.text)
            HStack {
                Text("Slide \((pp.slideIndex ?? -1) + 1) of \(pp.slideCount ?? 0)").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text2)
                Spacer()
                Button("Previous") { Task { await store.slide(.previous) } }
                Button("Next") { Task { await store.slide(.next) } }.keyboardShortcut(.rightArrow, modifiers: [])
            }
            .disabled(!store.can("pp.basic"))
            Text(stageLine(pp)).font(Theme.Font.caption).lineLimit(1)
                .foregroundStyle(pp.stageMessage.isEmpty ? Theme.Palette.text3 : Theme.Palette.accent)
        }
    }
}

/// The live slide image for the current slide, decoded once per thumbnail.
@MainActor private var slideImageCache: (key: Int64, image: Image)?

@MainActor func liveSlideImage(_ store: ConsoleStore) -> Image? {
    let pp = store.snapshot.pp
    guard let t = store.snapshot.ppThumbnail, t.slideIndex == pp.slideIndex, t.presentationUUID == pp.presentationUUID else {
        return nil
    }
    if let c = slideImageCache, c.key == t.capturedMs { return c.image }
    guard let d = t.imageData, let ns = NSImage(data: d) else { return nil }
    let img = Image(nsImage: ns)
    slideImageCache = (t.capturedMs, img)
    return img
}
