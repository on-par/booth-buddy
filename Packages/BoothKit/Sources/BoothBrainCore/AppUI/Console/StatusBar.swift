// Status bar: role, Host, connection, service clock, device health, ON AIR, Pair iPhone (Host only), Settings.
import SwiftUI
import AppKit
import Darwin
import CoreImage
import CoreImage.CIFilterBuiltins
import BoothDesign

public struct StatusBar: View {
    let store: ConsoleStore
    @State private var showPairing = false
    @Environment(\.openSettings) private var openSettings
    public init(store: ConsoleStore) { self.store = store }

    public var body: some View {
        HStack(spacing: Theme.Space.xs) {
            TagPill(store.isLocalHost ? "HOST" : "REMOTE", color: Theme.Palette.accent, filled: true)
            Text(store.brainName).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).lineLimit(1)
            StatusDot(store.isConnected ? Theme.Palette.ready : Theme.Palette.warning)
            Text(connectionText).font(Theme.Font.caption)
                .foregroundStyle(store.isConnected ? Theme.Palette.text2 : Theme.Palette.warning).lineLimit(1)
            StatusServiceClock(store: store)
            Spacer(minLength: Theme.Space.xs)
            ForEach(store.devices) { d in
                HealthChip(d.id, tone: HealthTone(rawValue: d.state.rawValue) ?? .offline, sim: d.mode == .sim)
                    .help("\(d.id): \(d.state.rawValue)\(d.detail.map { " · \($0)" } ?? "")")
                    .opacity(store.isConnected ? 1 : 0.35)   // last known health only while disconnected
            }
            if !store.isConnected {
                // The last snapshot is not live: never show a stale ON AIR (or OFF AIR) as current.
                TagPill("AIR UNKNOWN", color: Theme.Palette.warning)
            } else if store.onAir {
                TagPill("ON AIR", color: Theme.Palette.live, filled: true)
            } else {
                TagPill("OFF AIR", color: Theme.Palette.text3)
            }
            if store.isLocalHost {
                Button { showPairing.toggle() } label: { Label("Pair iPhone", systemImage: "qrcode") }
                    .buttonStyle(.borderless)
                    .help("Pair an iPhone with a QR code or the pairing code")
                    .accessibilityLabel("Pair iPhone")
                    .popover(isPresented: $showPairing, arrowEdge: .bottom) { PairingPopover(store: store) }
            }
            Button { openSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("Settings: devices, updates and Brain options")
                .accessibilityLabel("Settings")
        }
        .padding(.horizontal, Theme.Space.s).padding(.vertical, Theme.Space.xs)
        .background(Theme.Palette.surface)
    }

    private var connectionText: String {
        switch store.connection {
        case .live: return "connected"
        case .connecting: return "connecting…"
        case .disconnected(let r): return "disconnected (\(r))"
        case .rejected(let r): return "rejected (\(r.rawValue))"
        }
    }
}

/// Wall clock plus elapsed time of the live plan item, ticking each second.
private struct StatusServiceClock: View {
    let store: ConsoleStore
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: Theme.Space.xxs) {
                Text(ctx.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                    .foregroundStyle(Theme.Palette.text)
                if let start = store.snapshot.pco.liveStartMs {
                    Text("· item \(elapsedText(store.brainNowMs() - start))").foregroundStyle(Theme.Palette.text2)
                }
            }
            .font(Theme.Font.callout.monospacedDigit())
        }
    }
}

/// "m:ss" (or "h:mm:ss") from a millisecond duration; negative clamps to 0.
private func elapsedText(_ ms: Int64) -> String {
    let s = max(0, Int(ms / 1000))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

/// 340 pt Pair iPhone popover: a QR code of boothbuddy://pair?host=&port=&code=&name= (the short pairing code only,
/// never a secret), the code and address for manual entry, and how many iPhones are connected.
private struct PairingPopover: View {
    let store: ConsoleStore
    @State private var address = firstLANAddress()
    @State private var copied = false

    private static let popoverBg = Theme.Palette.surface2
    private var code: String { BrainRuntime.shared.pairingCode }
    private var port: Int { BrainRuntime.shared.config.port }
    private var link: PairingLink? {
        address.map { PairingLink(host: $0, port: UInt16(clamping: port), code: code, name: store.brainName) }
    }
    /// Online phones: every peer except Host / Remote console windows.
    private var phoneCount: Int { store.snapshot.presence.filter { $0.online && $0.role != "console" }.count }

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            VStack(spacing: 2) {
                Text("Pair iPhone").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                Text("Scan with the Booth Buddy app or the Camera app.")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).multilineTextAlignment(.center)
            }
            if let url = link?.url, let image = QRCodeImage.make(url.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 236 - 36, height: 236 - 36)
                    .padding(18)
                    .frame(width: 236, height: 236)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Pairing QR code for \(store.brainName)")
            } else {
                VStack(spacing: Theme.Space.xs) {
                    Image(systemName: "wifi.slash").font(.system(size: 28)).foregroundStyle(Theme.Palette.warning)
                    Text("No network").font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                    Text("Connect this Mac to the booth network, then reopen this to show the QR code.")
                        .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).multilineTextAlignment(.center)
                    Button("Try again") { address = firstLANAddress() }
                }
                .frame(width: 236, height: 236)
                .background(Theme.Palette.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: Theme.Space.xs) {
                Rectangle().fill(Theme.Palette.hairlineStrong).frame(height: 1)
                Text("or enter manually").font(Theme.Font.caption).foregroundStyle(Theme.Palette.text3).fixedSize()
                Rectangle().fill(Theme.Palette.hairlineStrong).frame(height: 1)
            }
            Text(code)
                .font(.system(size: 40, weight: .bold).monospacedDigit())
                .tracking(8)
                .foregroundStyle(Theme.Palette.text)
                .textSelection(.enabled)
                .accessibilityLabel("Pairing code \(code.map(String.init).joined(separator: " "))")
            HStack(spacing: Theme.Space.xs) {
                Text("\(address ?? "No network"):\(port)")
                    .font(Theme.Font.callout.monospacedDigit()).foregroundStyle(Theme.Palette.text2)
                    .textSelection(.enabled)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(address ?? ""):\(port)", forType: .string)
                    copied = true
                }
                .disabled(address == nil)
            }
            Divider().overlay(Theme.Palette.hairline)
            HStack {
                StatusDot(phoneCount > 0 ? Theme.Palette.ready : Theme.Palette.text3)
                Text(phoneCount == 1 ? "1 iPhone connected" : "\(phoneCount) iPhones connected")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
                Spacer()
                Button("Reveal logs") { NSWorkspace.shared.activateFileViewerSelecting([BrainConfig.supportDirectory]) }
                    .buttonStyle(.link).font(Theme.Font.footnote)
            }
        }
        .padding(Theme.Space.s)
        .frame(width: 340)
        .background(Self.popoverBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Native CoreImage QR code (error correction M), returned at its module size; the view scales it nearest-neighbour.
enum QRCodeImage {
    static func make(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else {
            Log("StatusBar").warn("qr generate failed bytes=\(text.utf8.count)")
            return nil
        }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(scaled, from: scaled.extent) else {
            Log("StatusBar").warn("qr render failed")
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

/// First non-loopback IPv4 address. Display only.
private func firstLANAddress() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else {
        Log("StatusBar").warn("getifaddrs failed errno=\(errno)")
        return nil
    }
    defer { freeifaddrs(head) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let p = cursor {
        defer { cursor = p.pointee.ifa_next }
        let flags = Int32(p.pointee.ifa_flags)
        guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
              let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        guard rc == 0 else { Log("StatusBar").debug("getnameinfo failed rc=\(rc)"); continue }
        let ip = String(cString: host)
        // Only an address the phone will accept (private / link-local); a VPN or public address is skipped.
        if PairingLink.isLANHost(ip) { return ip }
        Log("StatusBar").debug("pairing address skipped reason=not_lan")
    }
    return nil
}
