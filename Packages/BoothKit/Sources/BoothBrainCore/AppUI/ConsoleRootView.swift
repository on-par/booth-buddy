// Single-window Booth Brain console. Host role: in-process LoopbackLink to the local BrainRuntime.
// Remote role: RemoteLink to another Host; this app then never constructs mixer/talkback/audio services.
// Launch args (also UserDefaults): -bbRole host|remote, -bbHost <host>, -bbPort <n>, -bbCode <6 digits>, -bbTab <tab>.
// The Chat tab holds booth chat and direct messages; Comms holds talkback, presence and the flight recorder.
// Device setup lives in the Settings window (Cmd-,); an old "-bbTab devices" falls back to Overview.
import SwiftUI
import BoothDesign

public enum ConsoleRole: String, Sendable { case host, remote }

public enum ConsoleTab: String, CaseIterable, Identifiable, Sendable {
    case overview, service, slides, audio, switcher, lights, chat, comms
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .service: return "list.bullet.rectangle"
        case .slides: return "rectangle.on.rectangle"
        case .audio: return "slider.vertical.3"
        case .switcher: return "video"
        case .lights: return "lightbulb"
        case .chat: return "bubble.left.and.bubble.right"
        case .comms: return "headphones"
        }
    }
}

public struct ConsoleLaunch: Sendable {
    public var role: ConsoleRole
    public var host: String?
    public var port: UInt16
    public var code: String?
    public var tab: ConsoleTab

    /// Reads launch args / UserDefaults; falls back to config.role.
    public static func current(defaults: UserDefaults = .standard) -> ConsoleLaunch {
        let role = ConsoleRole(rawValue: defaults.string(forKey: "bbRole")?.lowercased() ?? "")
            ?? ConsoleRole(rawValue: BrainConfig.load().role.lowercased()) ?? .host
        let port = UInt16(defaults.integer(forKey: "bbPort"))
        return ConsoleLaunch(role: role, host: defaults.string(forKey: "bbHost"), port: port == 0 ? 7777 : port,
                             code: defaults.string(forKey: "bbCode"),
                             tab: ConsoleTab(rawValue: defaults.string(forKey: "bbTab")?.lowercased() ?? "") ?? .overview)
    }

    /// Stable per-Mac client id for Remote Console hellos.
    public static func remoteHello(code: String, defaults: UserDefaults = .standard) -> Hello {
        var id = defaults.string(forKey: "bbClientId") ?? ""
        if id.isEmpty { id = "console-" + UUID().uuidString; defaults.set(id, forKey: "bbClientId") }
        let name = Host.current().localizedName ?? "Remote Console"
        return Hello(clientId: id, name: name, role: "console", code: code)
    }
}

/// The console window's store, shared with the Settings window (device health, update restart confirmation).
@MainActor @Observable
public final class ConsoleSession {
    public static let shared = ConsoleSession()
    public internal(set) var store: ConsoleStore?
    public init() {}
}

public struct ConsoleRootView: View {
    private let launch: ConsoleLaunch
    @State private var store: ConsoleStore?
    @State private var tab: ConsoleTab

    public init(launch: ConsoleLaunch = .current()) {
        self.launch = launch
        _tab = State(initialValue: launch.tab)
    }

    public var body: some View {
        Group {
            if let store {
                shell(store)
            } else {
                RemoteChooserView(initialHost: launch.host, port: launch.port, code: launch.code) { link in
                    attach(ConsoleStore(link: link))
                }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .boothCanvas()
        .tint(Theme.Palette.accent)
        .preferredColorScheme(.dark)
        .onAppear(perform: bootstrap)
        .onDisappear {
            // Closing the window must not leave its link (Hub observer, re-attach timer or socket) running.
            store?.stop()
            store = nil
            ConsoleSession.shared.store = nil
        }
    }

    private func bootstrap() {
        guard store == nil else { return }
        switch launch.role {
        case .host:
            attach(ConsoleStore(link: LoopbackLink()))
        case .remote:
            if let host = launch.host, let code = launch.code {
                attach(ConsoleStore(link: RemoteLink(host: host, port: launch.port, hello: ConsoleLaunch.remoteHello(code: code))))
            }
        }
    }

    private func attach(_ s: ConsoleStore) {
        store = s
        ConsoleSession.shared.store = s
        s.start()
    }

    private func shell(_ store: ConsoleStore) -> some View {
        NavigationSplitView {
            List(ConsoleTab.allCases, selection: Binding(get: { tab }, set: { if let t = $0 { tab = t } })) { t in
                let n = t == .chat && tab != .chat ? store.unread.values.reduce(0, +) : 0
                Label(t.title, systemImage: t.systemImage)
                    .badge(n)
                    .tag(t)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            VStack(spacing: 0) {
                StatusBar(store: store)
                UpdateBanner(store: store)
                Divider()
                let usable = store.isConnected
                panel(tab, store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .opacity(usable ? 1 : 0.45)
                    .disabled(!usable)
            }
            .overlay(alignment: .topTrailing) { AlertsOverlay(store: store) }
        }
    }

    @ViewBuilder
    private func panel(_ tab: ConsoleTab, _ store: ConsoleStore) -> some View {
        switch tab {
        case .overview: OverviewPanel(store: store)
        case .service: ServicePanel(store: store)
        case .slides: SlidesPanel(store: store)
        case .audio: MixerPanel(store: store)
        case .switcher: SwitcherPanel(store: store)
        case .lights: LightsPanel(store: store)
        case .chat: ChatPanel(store: store)
        case .comms: CommsPanel(store: store)
        }
    }
}
