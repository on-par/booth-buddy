// Brain settings. Edits a copy of config.json; changes apply after a restart (no live reconfigure).
import SwiftUI
import AppKit
import BoothDesign

public struct SettingsView: View {
    @State private var cfg = BrainConfig.load(from: BrainConfig.defaultPath)
    @State private var devices: [AudioDeviceInfo] = AudioDevices.all()
    @State private var pcoAppId = ""
    @State private var pcoSecret = ""
    @State private var message: String?
    @State private var messageIsError = false

    public init() {}

    public var body: some View {
        Form {
            Section("General") {
                TextField("Brain name", text: $cfg.brainName)
                portField("Port", value: $cfg.port)
                portField("HTTP port (loopback)", value: $cfg.httpPort)
            }
            Section("Simulators (on = no real hardware touched)") {
                Toggle("Mixer", isOn: $cfg.sim.mixer)
                Toggle("ProPresenter", isOn: $cfg.sim.propresenter)
                Toggle("Planning Center", isOn: $cfg.sim.pco)
                Toggle("ATEM", isOn: $cfg.sim.atem)
                Toggle("Lighting", isOn: $cfg.sim.lighting)
                Toggle("Audio", isOn: $cfg.sim.audio)
            }
            Section("Hosts") {
                TextField("Mixer host", text: $cfg.mixer.host)
                portField("Mixer port", value: $cfg.mixer.port)
                TextField("ProPresenter host", text: $cfg.propresenter.host)
                portField("ProPresenter port", value: $cfg.propresenter.port)
                TextField("ATEM host", text: $cfg.atem.host)
                TextField("Lighting host", text: $cfg.lighting.host)
                portField("Lighting port", value: $cfg.lighting.port)
            }
            Section("Talkback") {
                Toggle("Enabled", isOn: $cfg.talkback.enabled)
                TextField("Mixer strip (e.g. ch/32)", text: $cfg.talkback.strip)
                Stepper("Max seconds: \(cfg.talkback.maxSeconds)", value: $cfg.talkback.maxSeconds, in: 5...120)
                Toggle("Armed (real console)", isOn: $cfg.talkback.armed)
                Text("Only arm after testing routing on site with nobody wearing in-ears.")
                    .font(.callout).foregroundStyle(Theme.Palette.warning)
                devicePicker("Output device", selection: $cfg.talkback.outputDeviceUID, output: true)
                Stepper("Output channel: \(cfg.talkback.outputChannel)", value: $cfg.talkback.outputChannel, in: 1...64)
            }
            Section("Listen-in") {
                devicePicker("Input device", selection: $cfg.listen.inputDeviceUID, output: false)
                ForEach($cfg.listen.mixes, id: \.id) { $mix in
                    HStack {
                        Text(mix.name)
                        Spacer()
                        Stepper("L \(mix.left)", value: $mix.left, in: 1...64)
                        Stepper("R \(mix.right)", value: $mix.right, in: 1...64)
                    }
                }
            }
            Section("Planning Center (saved securely, never shown)") {
                TextField("App ID", text: $pcoAppId)
                SecureField("Secret", text: $pcoSecret)
            }
            Section {
                HStack {
                    Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    if let message {
                        Text(message).font(.callout)
                            .foregroundStyle(messageIsError ? Theme.Palette.warning : Theme.Palette.ready)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 680)
        .preferredColorScheme(.dark)
    }

    private func portField(_ title: String, value: Binding<Int>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
    }

    private func devicePicker(_ title: String, selection: Binding<String?>, output: Bool) -> some View {
        let options = devices.filter { output ? $0.outputChannels > 0 : $0.inputChannels > 0 }
        return Picker(title, selection: selection) {
            Text("System default").tag(String?.none)
            ForEach(options) { d in
                Text("\(d.name) (\(output ? d.outputChannels : d.inputChannels) ch)").tag(Optional(d.uid))
            }
            // Keep a configured-but-absent device selectable so it is not silently dropped.
            if let uid = selection.wrappedValue, !options.contains(where: { $0.uid == uid }) {
                Text("Missing device").tag(Optional(uid))
            }
        }
    }

    private func save() {
        cfg.save(to: BrainConfig.defaultPath)
        var failed = false
        if !pcoAppId.isEmpty || !pcoSecret.isEmpty {
            if pcoAppId.isEmpty || pcoSecret.isEmpty || !SecretStore().save(appId: pcoAppId, secret: pcoSecret) {
                Log("SettingsView").warn("pco secret save failed or incomplete")
                failed = true
            } else {
                pcoAppId = ""; pcoSecret = ""
            }
        }
        messageIsError = failed
        message = failed ? "Config saved, but the Planning Center credentials were not stored."
                         : "Saved. Quit and reopen Booth Brain to apply."
    }
}
