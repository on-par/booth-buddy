// The Brain app window: pairing code, address, clients, integration links, talkback, alerts, flight log.
import SwiftUI
import AppKit
import BoothDesign

public struct BrainStatusView: View {
    @State private var model = BrainAppModel()
    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                header
                pairingCard
                clientsCard
                linksCard
                talkbackCard
                alertsCard
                flightCard
                HStack {
                    Spacer()
                    Button("Reveal logs in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([BrainConfig.supportDirectory])
                    }
                }
            }
            .padding(Theme.Space.m)
        }
        .frame(minWidth: 560, minHeight: 640)
        .boothCanvas()
        .preferredColorScheme(.dark)
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(model.config.brainName).font(Theme.Font.largeTitle).foregroundStyle(Theme.Palette.text)
            if model.simMode { TagPill("Sim", color: Theme.Palette.accent) }
            Spacer()
            StatusDot(model.isRunning ? Theme.Palette.ready : Theme.Palette.warning)
            Text(model.isRunning ? "Running" : "Starting").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
        }
    }

    private var pairingCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Pairing code")
                Text(model.pairingCode)
                    .font(Theme.Font.hero).kerning(6)
                    .foregroundStyle(Theme.Palette.text)
                    .textSelection(.enabled)
                Text("\(model.lanAddress ?? "No network"):\(model.config.port)")
                    .font(Theme.Font.callout.monospacedDigit()).foregroundStyle(Theme.Palette.text2)
                    .textSelection(.enabled)
            }
        }
    }

    private var clientsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Connected", trailing: "\(model.clientCount) client\(model.clientCount == 1 ? "" : "s")")
                if model.snapshot.presence.isEmpty {
                    Text("Nobody connected").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                }
                ForEach(model.snapshot.presence) { peer in
                    HStack(spacing: Theme.Space.xs) {
                        StatusDot(peer.online ? Theme.Palette.ready : Theme.Palette.text3)
                        Text(peer.name).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
                        Text(peer.role).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                        Spacer()
                    }
                }
            }
        }
    }

    private var linksCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Integrations")
                ForEach(model.snapshot.links, id: \.id) { link in
                    HStack(spacing: Theme.Space.xs) {
                        StatusDot(Self.color(for: link.status))
                        Text(Self.title(for: link.id)).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
                        Spacer()
                        Text(link.detail ?? link.status.rawValue.capitalized)
                            .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                    }
                }
            }
        }
    }

    private var talkbackCard: some View {
        Card {
            HStack(spacing: Theme.Space.xs) {
                SectionHeader("Talkback")
                if model.onAir {
                    TagPill("On air", color: Theme.Palette.live, filled: true)
                    if let name = model.talkback.holderName {
                        Text(name).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
                    }
                } else {
                    Text(model.talkback.state.rawValue.capitalized)
                        .font(Theme.Font.callout)
                        .foregroundStyle(model.talkback.state == .fault ? Theme.Palette.warning : Theme.Palette.text2)
                }
                Spacer()
                Text(model.config.talkbackEffectivelyArmed ? "Armed" : "Disarmed")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
        }
    }

    private var alertsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Recent alerts")
                if model.alerts.isEmpty {
                    Text("None").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                }
                ForEach(model.alerts) { a in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        StatusDot(Theme.Palette.warning, size: 6)
                        Text(a.time, format: .dateTime.hour().minute().second())
                            .font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                        Text("\(a.category): \(a.text)")
                            .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(2)
                    }
                }
            }
        }
    }

    private var flightCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SectionHeader("Flight recorder", trailing: "latest 10")
                if model.flight.isEmpty {
                    Text("No entries yet").font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                }
                ForEach(model.flight) { e in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        Text(Date(timeIntervalSince1970: Double(e.ts) / 1000), format: .dateTime.hour().minute().second())
                            .font(Theme.Font.footnote.monospacedDigit()).foregroundStyle(Theme.Palette.text3)
                        TagPill(e.kind.rawValue, color: e.kind == .issue ? Theme.Palette.warning : Theme.Palette.accent)
                        Text(e.text).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    // MARK: Helpers (red is reserved for on-air)

    static func color(for state: LinkState) -> Color {
        switch state {
        case .connected, .sim: return Theme.Palette.ready
        case .connecting, .offline: return Theme.Palette.warning
        case .disabled: return Theme.Palette.text3
        }
    }

    static func title(for id: LinkID) -> String {
        switch id {
        case .mixer: return "Mixer (X32)"
        case .propresenter: return "ProPresenter"
        case .pco: return "Planning Center"
        case .atem: return "ATEM"
        case .lighting: return "Lighting"
        case .audio: return "Audio"
        }
    }
}
