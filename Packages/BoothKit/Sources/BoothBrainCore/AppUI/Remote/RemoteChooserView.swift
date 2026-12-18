// Remote role chooser: Hosts found on Bonjour (TXT {v, id, role, sim}) or a manual host[:port], plus the pairing code.
// Connect probes the Host and hands the live RemoteLink over on welcome, so a wrong code is shown here.
// Never promotes this Mac to Host. Remembers the last host in UserDefaults; the pairing code is never persisted.
import SwiftUI
import Network
import BoothDesign
import BoothTransport

public struct RemoteChooserView: View {
    @State private var model: RemoteChooserModel

    public init(initialHost: String?, port: UInt16, code: String?, onConnect: @escaping (ConsoleLink) -> Void) {
        _model = State(initialValue: RemoteChooserModel(initialHost: initialHost, port: port, code: code, onConnect: onConnect))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Remote Console").font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
            Text("Connect to the booth's Host. This Mac will not control any device directly.")
                .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2)

            SectionHeader("Hosts on this network")
            if model.hosts.isEmpty {
                Text("Searching… No Host found yet. You can enter one below.")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
            ForEach(model.hosts) { h in hostRow(h) }

            SectionHeader("Or enter a Host")
            TextField("booth-mac.local or booth-mac.local:\(model.port)", text: $model.manualHost)
                .textFieldStyle(.roundedBorder)
                .onChange(of: model.manualHost) { _, v in if !v.isEmpty { model.selected = nil } }

            SectionHeader("Pairing code")
            TextField("6 digits, shown on the Host", text: $model.code)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Font.body.monospacedDigit())
                .onChange(of: model.code) { _, v in
                    let digits = String(v.filter(\.isNumber).prefix(6))
                    if digits != v { model.code = digits }
                }

            if let text = model.statusText {
                Text(text).font(Theme.Font.callout)
                    .foregroundStyle(model.isProblem ? Theme.Palette.warning : Theme.Palette.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.Space.xs) {
                Button("Connect") { model.connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConnect)
                if model.isBusy { Button("Cancel") { model.cancel() } }
            }
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: 520)
        .onAppear { model.startBrowsing() }
        .onDisappear { model.stopBrowsing() }
    }

    private func hostRow(_ h: AdvertisedHost) -> some View {
        Button {
            model.selected = h.id
            model.manualHost = ""
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: model.selected == h.id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(Theme.Palette.accent)
                Text(h.name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                if h.sim { TagPill("SIM", color: Theme.Palette.accent) }
                Spacer()
                Text(h.hostId.map { String($0.prefix(8)) } ?? "-")
                    .font(Theme.Font.footnote.monospaced()).foregroundStyle(Theme.Palette.text3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AdvertisedHost: Identifiable, Equatable {
    /// Bonjour service name.
    let id: String
    var name: String { id }
    let hostId: String?
    let sim: Bool
    let endpoint: NWEndpoint
}

@MainActor
@Observable
final class RemoteChooserModel {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case unreachable(String, reason: String)
        case rejected(HelloRejectReason)
    }

    static let lastHostKey = "bbRemoteLastHost"
    static let lastServiceKey = "bbRemoteLastService"

    let port: UInt16
    var hosts: [AdvertisedHost] = []
    var selected: String?
    var manualHost: String
    /// In memory only.
    var code: String
    private(set) var phase: Phase = .idle

    @ObservationIgnored private let onConnect: (ConsoleLink) -> Void
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var probe: RemoteLink?
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let log = Log("RemoteChooser")

    init(initialHost: String?, port: UInt16, code: String?, onConnect: @escaping (ConsoleLink) -> Void) {
        self.port = port
        self.onConnect = onConnect
        self.code = code ?? ""
        if let initialHost, !initialHost.isEmpty {
            manualHost = initialHost
        } else {
            let d = UserDefaults.standard
            manualHost = d.string(forKey: Self.lastHostKey) ?? ""
            selected = manualHost.isEmpty ? d.string(forKey: Self.lastServiceKey) : nil
        }
    }

    var isBusy: Bool { probe != nil }
    var canConnect: Bool { !isBusy && code.count == 6 && target != nil }
    var isProblem: Bool {
        switch phase { case .unreachable, .rejected: return true; default: return false }
    }

    var statusText: String? {
        switch phase {
        case .idle: return nil
        case .connecting(let t): return "Connecting to \(t)…"
        case .unreachable(let t, let reason): return "Can't reach \(t) (\(reason)). Retrying…"
        case .rejected(.badCode): return "Wrong pairing code. Enter the 6-digit code shown on the Host."
        case .rejected(.badVersion): return "This Host runs a different Booth Brain version. Update both Macs, then try again."
        }
    }

    // MARK: Connect

    private struct Target { let label: String; let link: () -> RemoteLink; let service: String? }

    private var target: Target? {
        let hello = { [code] in ConsoleLaunch.remoteHello(code: code) }
        if let s = selected, let h = hosts.first(where: { $0.id == s }) {
            return Target(label: h.name, link: { RemoteLink(endpoint: h.endpoint, hello: hello()) }, service: h.id)
        }
        guard let (host, p) = Self.parse(manualHost, defaultPort: port) else { return nil }
        return Target(label: "\(host):\(p)", link: { RemoteLink(host: host, port: p, hello: hello()) }, service: nil)
    }

    func connect() {
        guard probe == nil, let t = target else { return }
        let link = t.link()
        probe = link
        phase = .connecting(t.label)
        link.onEvent = { [weak self, weak link] e in
            MainActor.assumeIsolated {
                guard let self, let link, self.probe === link else { return }
                self.handle(e, link: link, target: t)
            }
        }
        link.start()
    }

    func cancel() {
        guard let link = probe else { return }
        probe = nil
        link.onEvent = nil
        link.stop()
        phase = .idle
    }

    private func handle(_ e: ConsoleLinkEvent, link: RemoteLink, target t: Target) {
        switch e {
        case .connecting:
            if case .unreachable = phase { return }
            phase = .connecting(t.label)
        case .disconnected(let reason):
            phase = .unreachable(t.label, reason: reason)
        case .rejected(let r):
            log.info("connect rejected target=\(t.service ?? "manual") reason=\(r.rawValue)")
            probe = nil
            link.onEvent = nil
            link.stop()
            phase = .rejected(r)
        case .welcome:
            if let s = t.service {
                defaults.set(s, forKey: Self.lastServiceKey); defaults.removeObject(forKey: Self.lastHostKey)
            } else {
                defaults.set(manualHost.trimmingCharacters(in: .whitespaces), forKey: Self.lastHostKey)
            }
            probe = nil
            link.onEvent = nil
            phase = .idle
            stopBrowsing()
            // The console store attaches and calls start(), which replays this welcome.
            onConnect(link)
        case .message:
            break
        }
    }

    /// "host", "host:port", "[v6]:port" or a bare IPv6 literal.
    static func parse(_ raw: String, defaultPort: UInt16) -> (String, UInt16)? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if rest.isEmpty { return host.isEmpty ? nil : (host, defaultPort) }
            guard rest.hasPrefix(":"), let p = UInt16(rest.dropFirst()), p > 0, !host.isEmpty else { return nil }
            return (host, p)
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let p = UInt16(parts[1]), p > 0, !parts[0].isEmpty else { return nil }
            return (String(parts[0]), p)
        }
        return (s, defaultPort)
    }

    // MARK: Bonjour

    func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: WSParameters.bonjourType, domain: nil), using: params)
        b.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let e):
                MainActor.assumeIsolated {
                    self?.log.warn("browse failed error=\(errorCode(e))")
                    self?.browser = nil
                }
            case .waiting(let e):
                MainActor.assumeIsolated { self?.log.debug("browse waiting error=\(errorCode(e))") }
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let list: [AdvertisedHost] = results.compactMap { r in
                guard case .service(let name, _, _, _) = r.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case .bonjour(let t) = r.metadata { txt = t.dictionary }
                if let role = txt["role"], role != "host" { return nil }
                return AdvertisedHost(id: name, hostId: txt["id"], sim: txt["sim"] == "1", endpoint: r.endpoint)
            }.sorted { $0.id < $1.id }
            MainActor.assumeIsolated { self?.hosts = list }
        }
        browser = b
        b.start(queue: .main)
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }
}
