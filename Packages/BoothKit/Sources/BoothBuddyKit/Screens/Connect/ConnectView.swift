// Connect screen: Scan QR Code (primary), discovered Brains, manual host / port / code, pairing code entry.
import SwiftUI
import BoothDesign
import BoothProtocol
import BoothSupport

public struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = "7777"
    @State private var code = ""
    @State private var manualCode = ""
    @State private var scanning = false
    @FocusState private var hostFocused: Bool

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

                scanButton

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
                                .focused($hostFocused)
                            field("Port", text: $port, numeric: true)
                            field("Pairing code (optional)", text: $manualCode, numeric: true)
                                .onChange(of: manualCode) { _, v in
                                    let trimmed = String(v.filter(\.isNumber).prefix(6))
                                    if trimmed != v { manualCode = trimmed }
                                }
                            PrimaryPillButton("Connect", fullWidth: true) {
                                let p: UInt16
                                if let v = UInt16(port), v > 0 { p = v } else {
                                    Log("Connect").debug("manual port invalid length=\(port.count); using 7777")
                                    p = 7777
                                }
                                let h = host.trimmingCharacters(in: .whitespaces)
                                if manualCode.count == 6 {
                                    model.connectPaired(PairingLink(host: h, port: p, code: manualCode))
                                } else {
                                    model.connectManual(host: h, port: p)
                                }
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

    /// Primary gold pill. Opens the full-screen scanner.
    private var scanButton: some View {
        Button { scanning = true } label: {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "qrcode.viewfinder")
                Text("Scan QR Code")
            }
            .font(Theme.Font.headline)
            .foregroundStyle(Theme.Palette.onAccent)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Theme.Palette.accent, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Scan the pairing code shown on Booth Brain")
        #if os(iOS)
        .fullScreenCover(isPresented: $scanning) {
            QRScannerView { hostFocused = true }
                .environment(model)
        }
        #endif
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
