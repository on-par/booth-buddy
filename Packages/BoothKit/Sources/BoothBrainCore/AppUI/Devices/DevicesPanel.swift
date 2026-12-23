// Device setup, shown in the Settings window (one tab per device). Host: edit a copy of the running config per
// device, test endpoints, one Apply (save + restart). Remote Console: read-only health list. Nothing is written until Apply.
import SwiftUI
import Observation
import BoothDesign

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

/// One draft shared by every device tab in Settings, so switching tabs never loses an edit and one tab's Apply never
/// saves another tab's stale copy. Apply always saves the whole draft onto a fresh config.
@MainActor @Observable
final class DeviceDraftModel {
    var base = BrainConfig()
    var draft = BrainConfig()
    private(set) var loaded = false
    let applier = ConfigApplier()

    var dirty: Bool { draft != base }

    /// Picks up the running config when nothing is being edited (e.g. Settings reopened after a phone edit).
    func reloadIfClean() { if !loaded || !dirty { reload() } }

    func reload() {
        base = ConfigApplier.editableConfig()
        draft = base
        loaded = true
    }

    func apply() {
        var d = draft
        let fresh = ConfigApplier.editableConfig()
        d.takeBrainSettings(from: fresh)
        d.takeRuntimeEdits(from: fresh)
        applier.apply(d)
    }
}

/// A Settings tab with the device cards for `ids` and the shared Apply bar.
struct DeviceSettingsPane: View {
    @Bindable var model: DeviceDraftModel
    let ids: [String]
    let store: ConsoleStore?
    var footer: AnyView? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                applyBar
                ForEach(ids, id: \.self) { id in
                    DeviceCard(id: id, draft: $model.draft, status: store?.devices.first(where: { $0.id == id }))
                }
                if let footer { footer }
            }
            .padding(Theme.Space.m)
        }
        .onAppear { model.reloadIfClean() }
        .onChange(of: model.applier.phase) { _, phase in if phase == .applied { model.reload() } }
        .alert("Talkback is open. Close it and apply?", isPresented: Bindable(model.applier).confirmTalkback) {
            Button("Close talkback and apply", role: .destructive) { model.applier.confirmAndApply() }
            Button("Cancel", role: .cancel) { model.applier.cancelConfirm() }
        } message: {
            Text("Apply restarts Booth Brain. Talkback closes first.")
        }
    }

    private var applyBar: some View {
        HStack(spacing: Theme.Space.xs) {
            Button("Apply") { model.apply() }
                .buttonStyle(ProminentButtonStyle())
                .disabled(!model.dirty || model.applier.phase == .applying)
            Button("Revert") { model.draft = model.base }
                .disabled(!model.dirty || model.applier.phase == .applying)
            switch model.applier.phase {
            case .applying:
                ProgressView().controlSize(.small)
                note("Applying: restarting Booth Brain…", Theme.Palette.text2)
            case .applied where !model.dirty:
                note("Applied.", Theme.Palette.ready)
            case .failed(let m):
                note("Apply failed: \(m)", Theme.Palette.warning)
            default:
                note(model.dirty ? "Unsaved device changes (all device tabs). Apply saves and restarts Booth Brain; phones reconnect."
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
            MixerSafetyFields(draft: $draft)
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

/// Mixer card: opt-in talkback (on/off and strip), Main LR permission, critical mute groups and phone mixer access.
/// Edits the draft only; Apply saves and restarts Booth Brain (the boot order then mutes the strip if talkback is on).
struct MixerSafetyFields: View {
    @Binding var draft: BrainConfig
    @State private var criticalText = ""
    @State private var loaded = false

    private var stripText: Binding<String> {
        Binding(get: { draft.talkbackStripSetting ?? "" },
                set: { draft.talkback.strip = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private var talkbackOn: Binding<Bool> {
        Binding(get: { draft.talkbackEnabled }, set: { draft.talkback.enabled = $0 })
    }

    /// The same parse the console write policy uses: ch/1-32 or auxin/1-8.
    private var stripValid: Bool {
        guard let s = draft.talkbackStripSetting else { return false }
        let parts = s.lowercased().split(separator: "/").map(String.init)
        guard parts.count == 2, let n = Int(parts[1]) else { return false }
        switch parts[0] {
        case "ch": return (1...32).contains(n)
        case "auxin": return (1...8).contains(n)
        default: return false
        }
    }

    private var phonesFullMixer: Binding<Bool> {
        Binding(get: { (draft.permissions?["producer"] ?? CommandPolicy.producerDefault).contains("mixer.full") },
                set: { on in
                    var perms = draft.permissions ?? [:]
                    var groups = perms["producer"] ?? CommandPolicy.producerDefault
                    groups.removeAll { $0 == "mixer.full" }
                    if on { groups.append("mixer.full") }
                    perms["producer"] = groups
                    draft.permissions = perms
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Divider().padding(.vertical, 2)
            Text("Talkback").font(Theme.Font.label).foregroundStyle(Theme.Palette.text2)
            HStack(spacing: Theme.Space.s) {
                Toggle("Talkback enabled", isOn: talkbackOn)
                devicesRow("Talkback strip") {
                    TextField("ch/32 or auxin/07", text: stripText).frame(width: 140)
                }
            }
            talkbackNote
            Divider().padding(.vertical, 2)
            Text("Phone mixer").font(Theme.Font.label).foregroundStyle(Theme.Palette.text2)
            Toggle("Allow Main LR control (mixer.allowMain). Phones must still hold to arm it.", isOn: $draft.mixer.allowMain)
            Toggle("Phones get full mixer control (aux, buses, DCA faders, mute groups)", isOn: phonesFullMixer)
            HStack(spacing: Theme.Space.xs) {
                devicesRow("Critical mute groups") {
                    TextField("e.g. 1, 4", text: $criticalText).frame(width: 120)
                        .onChange(of: criticalText) { _, v in draft.mixer.criticalMuteGroups = Self.parseGroups(v) }
                }
                Text("Engage only with a 1 s hold on phones. Release is a single tap.")
                    .font(Theme.Font.footnote).foregroundStyle(Theme.Palette.text3)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            criticalText = draft.mixer.validCriticalMuteGroups.map(String.init).joined(separator: ", ")
        }
    }

    @ViewBuilder private var talkbackNote: some View {
        if !draft.talkbackEnabled {
            note("Talkback is off. Booth Brain never mutes, locks or writes any channel for talkback.", Theme.Palette.text3)
        } else if draft.talkbackStripSetting == nil {
            note("Talkback stays off until a strip is set.", Theme.Palette.warning)
        } else if !stripValid {
            note("Not a valid strip. While it is set, every input and aux write is refused.", Theme.Palette.warning)
        } else {
            note("On Apply, Booth Brain locks \(draft.talkbackStripSetting ?? "") and mutes it at start, on reconnect and at shutdown.",
                 Theme.Palette.text2)
        }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(Theme.Font.footnote).foregroundStyle(color)
    }

    /// "1, 4" -> [1, 4]. Anything outside 1-6 is dropped.
    static func parseGroups(_ text: String) -> [Int] {
        let nums = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { (1...6).contains($0) }
        return Array(Set(nums)).sorted()
    }
}
