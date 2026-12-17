// Status bar: role, Host, connection, service clock, device health, ON AIR, pairing (Host only).
import SwiftUI
import AppKit
import Darwin
import BoothDesign

public struct StatusBar: View {
    let store: ConsoleStore
    @State private var showPairing = false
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
                Button { showPairing.toggle() } label: { Image(systemName: "key") }
                    .buttonStyle(.borderless)
                    .help("Pairing code and address")
                    .accessibilityLabel("Show pairing code")
                    .popover(isPresented: $showPairing, arrowEdge: .bottom) { StatusPairingPopover() }
            }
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

private struct StatusPairingPopover: View {
    @State private var address = firstLANAddress()
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionHeader("Pairing code")
            Text(BrainRuntime.shared.pairingCode)
                .font(Theme.Font.hero).kerning(6).foregroundStyle(Theme.Palette.text)
                .textSelection(.enabled)
            Text("\(address ?? "No network"):\(BrainRuntime.shared.config.port)")
                .font(Theme.Font.callout.monospacedDigit()).foregroundStyle(Theme.Palette.text2)
                .textSelection(.enabled)
            Divider()
            Button("Reveal logs in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([BrainConfig.supportDirectory])
            }
        }
        .padding(Theme.Space.s)
        .frame(minWidth: 280, alignment: .leading)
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
        if rc == 0 { return String(cString: host) }
        Log("StatusBar").debug("getnameinfo failed rc=\(rc)")
    }
    return nil
}
