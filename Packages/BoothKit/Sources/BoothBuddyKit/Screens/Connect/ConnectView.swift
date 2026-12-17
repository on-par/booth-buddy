// Connect screen: discovered Brains, manual host and port, pairing code entry.
import SwiftUI
import BoothDesign

public struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = "7777"
    @State private var code = ""

    public init() {}

    private var statusText: String {
        switch model.connection {
        case .searching: return "Looking for Booth Brain…"
        case .connecting: return "Connecting…"
        case .connected(let name): return "Connected to \(name)"
        case .needsPairing: return "Enter the pairing code shown on Booth Brain"
        case .offline(let reason): return reason
        }
    }

    private var statusColor: Color {
        switch model.connection {
        case .connected: return Theme.Palette.ready
        case .offline: return Theme.Palette.warning
        case .needsPairing: return Theme.Palette.accent
        default: return Theme.Palette.text3
        }
    }

    private var isNeedsPairing: Bool { if case .needsPairing = model.connection { return true }; return false }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Booth Buddy").font(Theme.Font.largeTitle).foregroundStyle(Theme.Palette.text)
                    HStack(spacing: Theme.Space.xs) {
                        StatusDot(statusColor)
                        Text(statusText).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)
                    }
                }
                .padding(.top, Theme.Space.xl)

                if isNeedsPairing { pairingCard }

                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    SectionHeader("Booth Brains on this network")
                    Card(padding: 0) {
                        if model.discovered.isEmpty {
                            Text("None found yet")
                                .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text3)
                                .padding(Theme.Space.s)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(model.discovered) { brain in
                                    Button { model.connect(to: brain) } label: {
                                        HStack {
                                            Image(systemName: "desktopcomputer").foregroundStyle(Theme.Palette.accent)
                                            Text(brain.name).font(Theme.Font.body).foregroundStyle(Theme.Palette.text)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(Theme.Palette.text3)
                                        }
                                        .padding(.horizontal, Theme.Space.s)
                                        .frame(minHeight: Theme.Size.minTouch + 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    if brain.id != model.discovered.last?.id {
                                        Divider().overlay(Theme.Palette.hairline)
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    SectionHeader("Connect manually")
                    Card {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            field("Host or IP address", text: $host, numeric: false)
                            field("Port", text: $port, numeric: true)
                            PrimaryPillButton("Connect", fullWidth: true) {
                                model.connectManual(host: host, port: UInt16(port) ?? 7777)
                            }
                            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                            .opacity(host.trimmingCharacters(in: .whitespaces).isEmpty ? 0.4 : 1)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Space.gutter)
            .padding(.bottom, Theme.Space.xl)
        }
        .boothCanvas()
    }

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Pairing code")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    field("6-digit code", text: $code, numeric: true)
                        .onChange(of: code) { _, v in
                            let digits = v.filter(\.isNumber)
                            let trimmed = String(digits.prefix(6))
                            if trimmed != v { code = trimmed }
                        }
                    PrimaryPillButton("Pair", fullWidth: true) { model.submitPairingCode(code) }
                        .disabled(code.count != 6)
                        .opacity(code.count == 6 ? 1 : 0.4)
                }
            }
        }
    }

    @ViewBuilder
    private func field(_ title: String, text: Binding<String>, numeric: Bool) -> some View {
        let f = TextField(title, text: text)
            .font(Theme.Font.body)
            .foregroundStyle(Theme.Palette.text)
            .padding(.horizontal, Theme.Space.s)
            .frame(minHeight: Theme.Size.minTouch)
            .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            .autocorrectionDisabled()
        #if os(iOS)
        f.keyboardType(numeric ? .numberPad : .URL).textInputAutocapitalization(.never)
        #else
        f
        #endif
    }
}
