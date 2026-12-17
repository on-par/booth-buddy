import SwiftUI
import BoothDesign
import BoothProtocol

struct FlightRecorderSection: View {
    @Environment(AppModel.self) private var model

    private enum ExportState: Equatable { case idle, loading, ready(URL), failed }
    @State private var export: ExportState = .idle

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    private var entries: [FlightEntry] {
        Array(model.flight.sorted { $0.ts > $1.ts }.prefix(20))
    }

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xxs) {
                Text("FLIGHT RECORDER").font(Theme.Font.label).kerning(1.0).foregroundStyle(Theme.Palette.text3)
                Spacer()
                Text("\(model.flight.count) today ·").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                exportControl
            }
            .padding(.horizontal, Theme.Space.xxs)

            Card(padding: Theme.Space.xs) {
                VStack(spacing: 0) {
                    if entries.isEmpty {
                        Text("Nothing logged yet").font(Theme.Font.callout)
                            .foregroundStyle(Theme.Palette.text3).padding(Theme.Space.s)
                    }
                    ForEach(entries) { row($0) }
                }
            }
        }
    }

    @ViewBuilder private var exportControl: some View {
        switch export {
        case .idle:
            Button("Export") { Task { await runExport() } }
                .font(Theme.Font.footnote.weight(.semibold)).foregroundStyle(Theme.Palette.accent)
                .frame(minHeight: Theme.Size.minTouch)
        case .loading:
            ProgressView().controlSize(.small).frame(minHeight: Theme.Size.minTouch)
        case .ready(let url):
            ShareLink(item: url) { Text("Share").font(Theme.Font.footnote.weight(.semibold)) }
                .foregroundStyle(Theme.Palette.accent)
                .frame(minHeight: Theme.Size.minTouch)
        case .failed:
            Button("Export failed · retry") { Task { await runExport() } }
                .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.warning)
                .frame(minHeight: Theme.Size.minTouch)
        }
    }

    private func runExport() async {
        export = .loading
        if let url = await model.exportFlight() { export = .ready(url) } else { export = .failed }
    }

    private func row(_ e: FlightEntry) -> some View {
        let color: Color = e.kind == .issue ? Theme.Palette.warning : (e.kind == .moment ? Theme.Palette.accent : Theme.Palette.text3)
        return HStack(spacing: Theme.Space.xs) {
            Text(Self.timeFmt.string(from: Date(timeIntervalSince1970: Double(e.ts) / 1000)))
                .font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
            StatusDot(color)
            Text(e.text).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text).lineLimit(2)
            Spacer(minLength: Theme.Space.xxs)
            TagPill(e.kind == .auto ? "Auto" : e.kind.rawValue, color: color)
        }
        .padding(.horizontal, Theme.Space.xs)
        .frame(minHeight: Theme.Size.minTouch)
        .accessibilityElement(children: .combine)
    }
}
