// Settings window (Cmd-,): General (version, updates, Brain name and ports, talkback timing and arm, listen-in mixes, AI access)
// plus one tab per device (Mixer with Brain audio, ProPresenter, Lightkey, ATEM, PCO) and Experimental.
// General and the device tabs each edit their own copy and apply only their own keys (see ConfigApplier);
// every device tab shares one draft. Apply saves and restarts the Brain. A Remote Console sees read-only health.
import SwiftUI
import AppKit
import BoothDesign
import BoothMCP

public struct SettingsView: View {
    @State private var devices = DeviceDraftModel()
    private let launch = ConsoleLaunch.current()
    private var isHost: Bool { launch.role == .host }
    private var store: ConsoleStore? { ConsoleSession.shared.store }

    public init() {}

    public var body: some View {
        TabView {
            GeneralSettingsTab(isHost: isHost, launch: launch, store: store)
                .tabItem { Label("General", systemImage: "gearshape") }
            deviceTab(["mixer", "audio"])
                .tabItem { Label("Mixer", systemImage: "slider.vertical.3") }
            deviceTab(["propresenter"])
                .tabItem { Label("ProPresenter", systemImage: "rectangle.on.rectangle") }
            deviceTab(["lighting"])
                .tabItem { Label("Lightkey", systemImage: "lightbulb") }
            deviceTab(["atem"])
                .tabItem { Label("ATEM", systemImage: "video") }
            deviceTab(["pco"])
                .tabItem { Label("PCO", systemImage: "calendar") }
            ExperimentalSettingsTab()
                .tabItem { Label("Experimental", systemImage: "flask") }
        }
        .frame(width: 680, height: 640)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func deviceTab(_ ids: [String]) -> some View {
        if isHost {
            DeviceSettingsPane(model: devices, ids: ids, store: store)
        } else {
            Form {
                Section("Device health") {
                    Text("Device settings are edited on the Host Mac.").font(.callout).foregroundStyle(Theme.Palette.text2)
                    if let store { DevicesCompact(store: store) } else {
                        Text("Connect to a Host in the main window to see device health.")
                            .font(.callout).foregroundStyle(Theme.Palette.text3)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// General tab. Host: the Brain-wide settings form. Remote: version, updates, connection and device health.
private struct GeneralSettingsTab: View {
    let isHost: Bool
    let launch: ConsoleLaunch
    let store: ConsoleStore?
    @State private var base = BrainConfig()
    @State private var cfg = BrainConfig()
    @State private var loaded = false
    @State private var applier = ConfigApplier()

    var body: some View {
        Form {
            UpdateSettingsSection(store: store)
            if isHost { hostSections } else { remoteSections }
        }
        .formStyle(.grouped)
        .onAppear { if isHost, !loaded || cfg == base { reload() } }
        .onChange(of: applier.phase) { _, phase in if phase == .applied { reload() } }
        .alert("Talkback is open. Close it and apply?", isPresented: $applier.confirmTalkback) {
            Button("Close talkback and apply", role: .destructive) { applier.confirmAndApply() }
            Button("Cancel", role: .cancel) { applier.cancelConfirm() }
        }
    }

    @ViewBuilder private var remoteSections: some View {
        Section("Connection") {
            Text("This Mac is a Remote Console. Brain settings and devices are edited on the Host Mac.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            LabeledContent("Host", value: launch.host.map { "\($0):\(launch.port)" } ?? "Chosen in the main window")
            if let store {
                LabeledContent("Status", value: store.isConnected ? "Connected to \(store.brainName)" : "Not connected")
            }
        }
        Section("Device health") {
            if let store { DevicesCompact(store: store) } else {
                Text("No device status yet.").font(.callout).foregroundStyle(Theme.Palette.text3)
            }
        }
    }

    @ViewBuilder private var hostSections: some View {
        Section("General") {
            Text("Devices, audio devices and Planning Center are set in the Mixer, ProPresenter, Lightkey, ATEM and PCO tabs.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            TextField("Brain name", text: $cfg.brainName)
            portField("Port", value: $cfg.port)
            portField("HTTP port (loopback)", value: $cfg.httpPort)
        }
        Section("Talkback") {
            Text("Turn talkback on and pick its strip in the Mixer tab.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            Stepper("Max seconds: \(cfg.talkback.maxSeconds)", value: $cfg.talkback.maxSeconds, in: 5...120)
            Toggle("Armed (real console)", isOn: $cfg.talkback.armed)
            Text("Only arm after testing routing on site with nobody wearing in-ears.")
                .font(.callout).foregroundStyle(Theme.Palette.warning)
        }
        Section("Listen-in mixes (input channels)") {
            ForEach($cfg.listen.mixes, id: \.id) { $mix in
                HStack {
                    Text(mix.name)
                    Spacer()
                    Stepper("L \(mix.left)", value: $mix.left, in: 1...64)
                    Stepper("R \(mix.right)", value: $mix.right, in: 1...64)
                }
            }
        }
        Section("AI access (MCP)") {
            Text("Let an AI app on this Mac, such as Claude Code, read the booth: console channels, the service plan, the current slide and device status. It can only read, and cannot change anything.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            Text("The AI app may send what it reads to its AI provider.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            Toggle("Allow AI apps to read", isOn: $cfg.mcp.enabled)
            if cfg.mcp.enabled { mcpConnection }
        }
        Section {
            HStack {
                Button("Apply") {
                    var fresh = ConfigApplier.editableConfig()
                    fresh.takeBrainSettings(from: cfg)
                    applier.apply(fresh)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(cfg == base || applier.phase == .applying)
                Button("Revert") { cfg = base }.disabled(cfg == base || applier.phase == .applying)
                status
            }
        }
    }

    /// Copies only what is running: a change shows its buttons after Apply.
    @ViewBuilder private var mcpConnection: some View {
        if cfg.mcp == base.mcp, let token = base.mcp.token {
            LabeledContent("Address", value: MCPEndpoint.url(port: base.mcp.port))
            HStack {
                Button("Copy Claude Code command") { copy(MCPEndpoint.setupCommand(port: base.mcp.port, token: token)) }
                Button("Copy JSON for other apps") { copy(MCPEndpoint.setupJSON(port: base.mcp.port, token: token)) }
                Button("Make a new key") { cfg.mcp.token = MCPEndpoint.newToken() }
                    .help("After Apply, disconnects every AI app until you copy the new connection into it")
            }
            Text("The copied text contains a private key. Paste it only into your own AI app.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
        } else {
            Text("Choose Apply, then copy the connection into your AI app.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @ViewBuilder private var status: some View {
        switch applier.phase {
        case .applying: ProgressView().controlSize(.small); Text("Restarting Booth Brain…").font(.callout)
        case .applied: Text("Applied.").font(.callout).foregroundStyle(Theme.Palette.ready)
        case .failed(let m): Text("Apply failed: \(m)").font(.callout).foregroundStyle(Theme.Palette.warning)
        case .idle: if let e = BrainRuntime.shared.lastError {
            Text("Brain not running: \(e)").font(.callout).foregroundStyle(Theme.Palette.warning)
        }
        }
    }

    private func reload() {
        base = ConfigApplier.editableConfig()
        cfg = base
        loaded = true
    }

    private func portField(_ title: String, value: Binding<Int>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
    }
}

/// Experimental: nothing is switched on here yet; diagnostics only.
private struct ExperimentalSettingsTab: View {
    var body: some View {
        Form {
            Section("Experimental") {
                Text("No experimental features are turned on in this build.")
                    .font(.callout).foregroundStyle(Theme.Palette.text2)
            }
            Section("Diagnostics") {
                Text("The config file, logs and the update log are in the Booth Brain support folder.")
                    .font(.callout).foregroundStyle(Theme.Palette.text2)
                Button("Reveal support folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([BrainConfig.supportDirectory])
                }
            }
        }
        .formStyle(.grouped)
    }
}
