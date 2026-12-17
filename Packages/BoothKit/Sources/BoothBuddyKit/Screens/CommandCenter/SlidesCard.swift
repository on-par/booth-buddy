// ProPresenter: LIVE and NEXT slide text, stage note.
import SwiftUI
import BoothProtocol
import BoothDesign

struct SlidesCard: View {
    @Environment(AppModel.self) private var model

    private var pp: PPState { model.snapshot.pp }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("ProPresenter", trailing: slideCounter)
            HStack(spacing: Theme.Space.xs) {
                slideTile(label: "LIVE", text: pp.current?.text, live: true)
                slideTile(label: "NEXT", text: pp.next?.text, live: false)
            }
            HStack(spacing: Theme.Space.xs) {
                stepButton("Previous", system: "chevron.left", action: .previous)
                stepButton("Next slide", system: "chevron.right", action: .next)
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
        }
    }

    private var slideCounter: String? {
        guard let i = pp.slideIndex, let n = pp.slideCount else { return nil }
        return "Slide \(i + 1) of \(n)"
    }

    private func slideTile(label: String, text: String?, live: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x1B2347), Color(hex: 0x2E1F4D)],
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
        .frame(maxWidth: .infinity, minHeight: 96)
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

    private func stepButton(_ title: String, system: String, action: SlideAction) -> some View {
        Button { model.triggerSlide(action) } label: {
            Label(title, systemImage: system)
                .font(Theme.Font.callout.weight(.medium))
                .foregroundStyle(Theme.Palette.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
                .background(Theme.Palette.surface2, in: Capsule())
                .overlay(Capsule().stroke(Theme.Palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
