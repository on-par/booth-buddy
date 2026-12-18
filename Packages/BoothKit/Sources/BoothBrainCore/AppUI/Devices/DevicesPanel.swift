// Devices tab. Host: edit a copy of the running config per device, test endpoints, one Apply (save + restart).
// Remote Console: read-only health list. Nothing is written until Apply.
import SwiftUI
import BoothDesign

public struct DevicesPanel: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        if store.isLocalHost {
            DevicesEditor(store: store)
        } else {
            PanelScaffold("Devices") {
                Text("Device settings are edited on the Host Mac.")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                DevicesCompact(store: store)
            }
        }
    }
}

/// Read-only health list (one row per device).
public struct DevicesCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if store.devices.isEmpty {
                Text("No device status yet.").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
            ForEach(store.devices) { d in
                HStack(spacing: Theme.Space.xs) {
                    Text(DevicesTabInfo.title(d.id)).font(Theme.Font.callout).foregroundStyle(Theme.Palette.text)
                        .frame(width: 140, alignment: .leading)
                    DeviceHealthLine(status: d)
                }
            }
        }
    }
}

enum DevicesTabInfo {
    static let order = ["mixer", "propresenter", "pco", "atem", "lighting", "audio"]
    static func title(_ id: String) -> String {
        switch id {
        case "mixer": return "Mixer"
        case "propresenter": return "ProPresenter"
        case "pco": return "Planning Center"
        case "atem": return "ATEM"
        case "lighting": return "Lighting"
        case "audio": return "Brain audio"
        default: return id
        }
    }
}

/// state chip, detail, last ok (send-only devices never claim confirmation).
struct DeviceHealthLine: View {
    let status: DeviceStatus?
    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            if let d = status {
                HealthChip(d.state.rawValue, tone: HealthTone(rawValue: d.state.rawValue) ?? .offline, sim: d.mode == .sim)
                if let detail = d.detail, !detail.isEmpty {
                    Text(detail).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2).lineLimit(1)
                }
                Spacer(minLength: Theme.Space.xs)
                Text(d.sendOnly == true ? "send-only · unconfirmed" : d.lastOkMs.map { "last ok \(clockText($0))" } ?? "not ok yet")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            } else {
                Text("No status yet").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                Spacer()
            }
        }
    }
}

struct DevicesEditor: View {
    let store: ConsoleStore
    @State private var base = BrainConfig()
    @State private var draft = BrainConfig()
    @State private var loaded = false
    @State private var applier = ConfigApplier()

    var body: some View {
        PanelScaffold("Devices") {
            applyBar
            ForEach(DevicesTabInfo.order, id: \.self) { id in
                DeviceCard(id: id, draft: $draft, status: store.devices.first { $0.id == id })
            }
        }
        .onAppear { if !loaded { reload() } }
        .onChange(of: applier.phase) { _, phase in if phase == .applied { reload() } }
        .alert("Talkback is open. Close it and apply?", isPresented: $applier.confirmTalkback) {
            Button("Close talkback and apply", role: .destructive) { applier.confirmAndApply() }
            Button("Cancel", role: .cancel) { applier.cancelConfirm() }
        } message: {
            Text("Apply restarts Booth Brain. Talkback closes first.")
        }
    }

    private func reload() {
        base = ConfigApplier.editableConfig()
        draft = base
        loaded = true
    }

    private var dirty: Bool { draft != base }

    private var applyBar: some View {
        HStack(spacing: Theme.Space.xs) {
            Button("Apply") {
                var d = draft
                let fresh = ConfigApplier.editableConfig()
                d.takeBrainSettings(from: fresh)
                d.takeRuntimeEdits(from: fresh)
                applier.apply(d)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!dirty || applier.phase == .applying)
            Button("Revert") { draft = base }
                .disabled(!dirty || applier.phase == .applying)
            switch applier.phase {
            case .applying:
                ProgressView().controlSize(.small)
                note("Applying: restarting Booth Brain…", Theme.Palette.text2)
            case .applied where !dirty:
                note("Applied.", Theme.Palette.ready)
            case .failed(let m):
                note("Apply failed: \(m)", Theme.Palette.warning)
            default:
                note(dirty ? "Unsaved changes. Apply saves and restarts Booth Brain; phones reconnect."
                           : "No changes.", Theme.Palette.text3)
            }
            Spacer()
        }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(Theme.Font.footnote).foregroundStyle(color)
    }
}

/// One device: mode picker, health, endpoint fields, discover/test.
struct DeviceCard: View {
    let id: String
    @Binding var draft: BrainConfig
    let status: DeviceStatus?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack {
                    Text(DevicesTabInfo.title(id)).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text)
                    if draft.mode(id) == .sim { TagPill("SIM", color: Theme.Palette.accent) }
                    Spacer()
                    Picker("Mode", selection: Binding(get: { draft.mode(id) }, set: { draft.setMode(id, $0) })) {
                        Text("Off").tag(DeviceMode.off)
                        Text("Sim").tag(DeviceMode.sim)
                        Text("Live").tag(DeviceMode.live)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                }
                DeviceHealthLine(status: status)
                fields
            }
        }
    }

    @ViewBuilder private var fields: some View {
        switch id {
        case "mixer":
            hostPort($draft.mixer.host, $draft.mixer.port)
            ProbeButton(title: "Test") { await DeviceProbe.x32Info(host: draft.mixer.host, port: draft.mixer.port) }
        case "propresenter":
            hostPort($draft.propresenter.host, $draft.propresenter.port)
            ProbeButton(title: "Test") {
                await DeviceProbe.proPresenterVersion(host: draft.propresenter.host, port: draft.propresenter.port)
            }
        case "pco":
            PlanningCenterFields(serviceTypeId: $draft.pco.serviceTypeId)
        case "atem":
            devicesRow("Host") { TextField("192.0.2.30", text: $draft.atem.host).frame(width: 200) }
            DiscoverButton(type: BonjourBrowser.atemType, txtFilter: ("class", "atem")) { draft.atem.host = $0.host }
        case "lighting":
            hostPort($draft.lighting.host, $draft.lighting.port)
            DiscoverButton(type: BonjourBrowser.lightkeyType, txtFilter: nil) {
                draft.lighting.host = $0.host; draft.lighting.port = $0.port
            }
            LightkeyScenesRow(draft: $draft)
        case "audio":
            DevicesAudioFields(draft: $draft)
        default:
            EmptyView()
        }
    }

    private func hostPort(_ host: Binding<String>, _ port: Binding<Int>) -> some View {
        HStack(spacing: Theme.Space.s) {
            devicesRow("Host") { TextField("192.0.2.10", text: host).frame(width: 200) }
            devicesRow("Port") { TextField("Port", value: port, format: .number.grouping(.never)).frame(width: 80) }
        }
    }
}

func devicesRow<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: Theme.Space.xs) {
        Text(label).font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text2)
        content().textFieldStyle(.roundedBorder)
    }
}

struct DevicesAudioFields: View {
    @Binding var draft: BrainConfig
    @State private var devices: [AudioDeviceInfo] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            devicesRow("Listen-in input") { picker($draft.listen.inputDeviceUID, output: false) }
            HStack(spacing: Theme.Space.s) {
                devicesRow("Talkback output") { picker($draft.talkback.outputDeviceUID, output: true) }
                Stepper("Channel \(draft.talkback.outputChannel)", value: $draft.talkback.outputChannel, in: 1...64)
                    .font(Theme.Font.footnote)
            }
            Button("Refresh devices") { devices = AudioDevices.all() }
        }
        .onAppear { devices = AudioDevices.all() }
    }

    private func picker(_ selection: Binding<String?>, output: Bool) -> some View {
        let options = devices.filter { output ? $0.outputChannels > 0 : $0.inputChannels > 0 }
        return Picker("", selection: selection) {
            Text("Not set").tag(String?.none)
            ForEach(options) { d in
                Text("\(d.name) (\(output ? d.outputChannels : d.inputChannels) ch)").tag(Optional(d.uid))
            }
            // Keep a configured-but-absent device selectable so it is not silently dropped.
            if let uid = selection.wrappedValue, !options.contains(where: { $0.uid == uid }) {
                Text("Missing device").tag(Optional(uid))
            }
        }
        .labelsHidden().frame(width: 260)
    }
}

/// Runs a read-only probe and shows its one-line result.
struct ProbeButton: View {
    let title: String
    let run: () async -> ProbeResult
    @State private var busy = false
    @State private var result: ProbeResult?

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Button(title) {
                busy = true
                Task { result = await run(); busy = false }
            }
            .disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            if let r = result, !busy {
                Text(r.text).font(Theme.Font.footnote).foregroundStyle(r.ok ? Theme.Palette.ready : Theme.Palette.warning)
            }
        }
    }
}

/// Bonjour browse; tapping a result fills the fields (still only applied with Apply).
struct DiscoverButton: View {
    let type: String
    let txtFilter: (key: String, contains: String)?
    let pick: (DiscoveredService) -> Void
    @State private var busy = false
    @State private var results: [DiscoveredService]?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            HStack(spacing: Theme.Space.xs) {
                Button("Discover") {
                    busy = true
                    Task { results = await BonjourBrowser.browse(type, txtFilter: txtFilter); busy = false }
                }
                .disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                if let results, results.isEmpty, !busy {
                    Text("Nothing found. Type the address.").font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
                }
            }
            ForEach(results ?? []) { r in
                Button("\(r.name)  \(r.host):\(r.port)") { pick(r) }.buttonStyle(.link).font(Theme.Font.footnote)
            }
        }
    }
}
