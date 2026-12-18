// Brain settings that are not per device (name, ports, talkback timing and arm, listen-in mixes). Devices, audio devices and
// Planning Center live in the Devices tab. Edits a copy; Apply saves and restarts the Brain (same rule as Devices).
import SwiftUI
import BoothDesign

public struct SettingsView: View {
    @State private var base = BrainConfig()
    @State private var cfg = BrainConfig()
    @State private var loaded = false
    @State private var applier = ConfigApplier()
    private let isHost = ConsoleLaunch.current().role == .host

    public init() {}

    public var body: some View {
        Group {
            if isHost { form } else {
                Text("This Mac is a Remote Console. Settings are edited on the Host Mac.")
                    .padding(Theme.Space.m)
            }
        }
        .frame(width: 560, height: isHost ? 620 : 120)
        .preferredColorScheme(.dark)
    }

    private var form: some View {
        Form {
            Text("Devices, audio devices and Planning Center are set in the Devices tab of the main window.")
                .font(.callout).foregroundStyle(Theme.Palette.text2)
            Section("General") {
                TextField("Brain name", text: $cfg.brainName)
                portField("Port", value: $cfg.port)
                portField("HTTP port (loopback)", value: $cfg.httpPort)
            }
            Section("Talkback") {
                Text("Turn talkback on and pick its strip in the Devices tab (Mixer).")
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
        .formStyle(.grouped)
        .onAppear { if !loaded || cfg == base { reload() } }
        .onChange(of: applier.phase) { _, phase in if phase == .applied { reload() } }
        .alert("Talkback is open. Close it and apply?", isPresented: $applier.confirmTalkback) {
            Button("Close talkback and apply", role: .destructive) { applier.confirmAndApply() }
            Button("Cancel", role: .cancel) { applier.cancelConfirm() }
        }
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
