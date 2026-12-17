// Hero card: current PCO Live item, 64 pt countdown, Advance.
import SwiftUI
import BoothProtocol
import BoothDesign

struct NowPlayingCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmAdvance = false

    var body: some View {
        Card(padding: Theme.Space.s) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                NavigationLink(value: Route.serviceFlow) { content }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens Service Flow")
                actionRow
            }
        }
        .confirmationDialog("Advance PCO Live? This moves the service for everyone.",
                            isPresented: $confirmAdvance, titleVisibility: .visible) {
            Button("Advance") { model.advancePCO() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: 6) {
                StatusDot(Theme.Palette.live)
                Text("NOW · PCO LIVE").font(Theme.Font.label).kerning(1.0).foregroundStyle(Theme.Palette.live)
                Spacer(minLength: Theme.Space.xs)
                if let i = model.snapshot.pco.currentIndex {
                    Text("Item \(i + 1) of \(model.snapshot.pco.items.count)")
                        .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            }
            if let item = model.currentItem {
                Text(item.title)
                    .font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
                    .lineLimit(2)
                Text(subtitle(item))
                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                countdown(item)
                if model.snapshot.pco.controllerIsMe == true {
                    Text("You control PCO Live").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                } else if let name = model.snapshot.pco.controllerName, !name.isEmpty {
                    Text("Controlled by \(name)").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            } else {
                Text("Nothing live").font(Theme.Font.title).foregroundStyle(Theme.Palette.text2)
                Text("Service Flow shows the full plan.")
                    .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func subtitle(_ item: PlanItem) -> String {
        if let d = item.detail, !d.isEmpty { return d }
        return item.kind.rawValue.capitalized
    }

    private func countdown(_ item: PlanItem) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let remaining = model.remainingSec()
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                if let remaining {
                    if remaining < 0 {
                        Text("+\(CCFormat.clock(-remaining)) over")
                            .font(Theme.Font.hero).foregroundStyle(Theme.Palette.warning)
                            .minimumScaleFactor(0.5).lineLimit(1)
                    } else {
                        Text(CCFormat.clock(remaining))
                            .font(Theme.Font.hero).foregroundStyle(Theme.Palette.text)
                            .minimumScaleFactor(0.5).lineLimit(1)
                    }
                    Text(remaining < 0 ? "over · ends \(endsText(item))" : "remaining · ends \(endsText(item))")
                        .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                    progressBar(item: item, remaining: remaining)
                } else {
                    Text("--:--").font(Theme.Font.hero).foregroundStyle(Theme.Palette.text3)
                    Text("Waiting for the service to start")
                        .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                }
            }
        }
    }

    private func endsText(_ item: PlanItem) -> String {
        guard let start = model.snapshot.pco.liveStartMs else { return "--" }
        let localMs = start + Int64(item.lengthSec) * 1000 - model.clockOffsetMs
        let date = Date(timeIntervalSince1970: Double(localMs) / 1000)
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func progressBar(item: PlanItem, remaining: Int) -> some View {
        let total = max(1, item.lengthSec)
        let frac = min(1, max(0, Double(total - remaining) / Double(total)))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.surface3)
                Capsule().fill(Theme.Palette.accent).frame(width: geo.size.width * frac)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var actionRow: some View {
        HStack {
            PrimaryPillButton("Advance", systemImage: "forward.fill", fullWidth: true) {
                confirmAdvance = true
            }
            .disabled(model.currentItem == nil || model.snapshot.pco.canControl == false)
            .opacity(model.currentItem == nil || model.snapshot.pco.canControl == false ? 0.4 : 1)
        }
    }
}
