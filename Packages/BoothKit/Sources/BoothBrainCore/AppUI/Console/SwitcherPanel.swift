// Switcher tab: program/preview tally rows, Cut/Auto, macros, stream/record. No video.
// Writes need the Host's atem.controlArmed AND this panel's Arm toggle; pressing Cut/Auto/Program with Arm on is the
// confirmation (sent confirmed:true with expect* and atMs). Macros and stream/record start ask first; stop is hold-to-confirm.
import SwiftUI
import BoothDesign

public struct SwitcherPanel: View {
    let store: ConsoleStore
    @State private var armed = false
    @State private var flash: String?
    @State private var pending: Pending?

    private enum Pending: Equatable {
        case macro(ATEMMacroInfo), streamStart, recordStart
        var title: String {
            switch self {
            case .macro(let m): return "Run macro \"\(m.name)\"?"
            case .streamStart: return "Start streaming?"
            case .recordStart: return "Start recording?"
            }
        }
    }

    public init(store: ConsoleStore) { self.store = store }

    public var body: some View {
        let a = store.snapshot.atem
        let hostArmed = a.controlArmed == true
        let live = !store.isStale("atem", after: 10)
        let canSwitch = live && armed && hostArmed && a.inTransition != true
        PanelScaffold("Switcher", sim: store.isSim("atem"), stale: !live) {
            HStack(spacing: Theme.Space.xs) {
                ArmToggle("Switcher", armed: armed && hostArmed, disabled: !hostArmed) { armed = $0 }
                if !hostArmed { TagPill("DISARMED on Host", color: Theme.Palette.warning) }
                if a.inTransition == true { TagPill("In transition", color: Theme.Palette.accent) }
                Spacer()
                if let flash { Text(flash).font(Theme.Font.label).foregroundStyle(Theme.Palette.warning) }
            }

            SectionHeader("Program")
            tiles(a) { input in
                TallyTile(input.shortName, subtitle: input.longName, tally: a.programInput == input.id ? .program : .none,
                          disabled: !(canSwitch && store.can("atem.cut")) || a.programInput == input.id) {
                    send(.atemSetProgram(ATEMSetProgram(input: input.id, expectProgram: a.programInput, confirmed: true,
                                                        atMs: store.brainNowMs())))
                }
            }

            SectionHeader("Preview")
            tiles(a) { input in
                TallyTile(input.shortName, subtitle: input.longName, tally: a.previewInput == input.id ? .preview : .none,
                          disabled: !(live && store.can("atem.preview"))) {
                    send(.atemSetPreview(ATEMSetPreview(input: input.id)))
                }
            }

            HStack(spacing: Theme.Space.xs) {
                transitionButton("Cut", enabled: canSwitch && store.can("atem.cut")) {
                    .atemCut(ATEMTransition(expectProgram: a.programInput, expectPreview: a.previewInput, confirmed: true,
                                            atMs: store.brainNowMs()))
                }
                transitionButton("Auto", enabled: canSwitch && store.can("atem.cut")) {
                    .atemAuto(ATEMTransition(expectProgram: a.programInput, expectPreview: a.previewInput, confirmed: true,
                                             atMs: store.brainNowMs()))
                }
            }

            if let macros = a.macros, !macros.isEmpty {
                SectionHeader("Macros")
                ForEach(macros) { m in
                    HStack {
                        Text(m.name).font(Theme.Font.body).foregroundStyle(Theme.Palette.text)
                        if m.running == true { TagPill("Running", color: Theme.Palette.accent) }
                        Spacer()
                        Button("Run") { pending = .macro(m) }
                            .disabled(!(live && armed && hostArmed && store.can("atem.macro")))
                    }
                }
            }

            SectionHeader("Stream / Record")
            outputRow("Stream", on: a.streaming, word: a.streamState, seconds: a.streamDurationSec,
                      enabled: live && armed && hostArmed && store.can("atem.stream"), start: { pending = .streamStart }) {
                send(.atemStream(ATEMStream(on: false, expectStreaming: true, confirmed: true, atMs: store.brainNowMs())))
            }
            outputRow("Record", on: a.recording, word: a.recordState, seconds: a.recordDurationSec,
                      enabled: live && armed && hostArmed && store.can("atem.stream"), start: { pending = .recordStart }) {
                send(.atemRecord(ATEMRecord(on: false, expectRecording: true, confirmed: true, atMs: store.brainNowMs())))
            }
        }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button(pending == .streamStart || pending == .recordStart ? "Start" : "Run") { confirm() }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }

    private func tiles(_ a: ATEMState, _ tile: @escaping (ATEMInput) -> TallyTile) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: Theme.Space.xs) {
            ForEach(a.inputs) { tile($0) }
        }
    }

    private func transitionButton(_ title: String, enabled: Bool, _ message: @escaping () -> ClientMessage) -> some View {
        Button { send(message()) } label: {
            Text(title).font(Theme.Font.headline).frame(maxWidth: .infinity, minHeight: Theme.Size.minTouch)
        }
        .buttonStyle(.bordered)
        .disabled(!enabled)
    }

    private func outputRow(_ name: String, on: Bool, word: String?, seconds: Int?, enabled: Bool,
                           start: @escaping () -> Void, stop: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Text(name).font(Theme.Font.headline).foregroundStyle(Theme.Palette.text).frame(width: 70, alignment: .leading)
            Text(word ?? (on ? "on" : "off")).font(Theme.Font.callout).foregroundStyle(on ? Theme.Palette.accent : Theme.Palette.text2)
            if on { Text(durationText(seconds)).font(Theme.Font.callout.monospacedDigit()).foregroundStyle(Theme.Palette.text) }
            Spacer()
            if on {
                HoldToConfirmButton("Stop \(name.lowercased())", disabled: !enabled, action: stop).frame(maxWidth: 220)
            } else {
                Button("Start", action: start).disabled(!enabled)
            }
        }
    }

    private func confirm() {
        guard let p = pending else { return }
        pending = nil
        let at = store.brainNowMs()
        switch p {
        case .macro(let m): send(.atemMacro(ATEMMacro(index: m.index, confirmed: true, atMs: at)))
        case .streamStart: send(.atemStream(ATEMStream(on: true, expectStreaming: false, confirmed: true, atMs: at)))
        case .recordStart: send(.atemRecord(ATEMRecord(on: true, expectRecording: false, confirmed: true, atMs: at)))
        }
    }

    private func send(_ message: ClientMessage) {
        Task {
            let ack = await store.perform(message)
            guard !ack.ok else { return }
            show(ack.code == AckCode.staleState.rawValue ? "switcher changed" : (ack.error ?? ack.code ?? "failed"))
        }
    }

    private func show(_ text: String) {
        flash = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if flash == text { flash = nil }
        }
    }
}

public struct SwitcherCompact: View {
    let store: ConsoleStore
    public init(store: ConsoleStore) { self.store = store }
    public var body: some View {
        let a = store.snapshot.atem
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: Theme.Space.xs) {
                ForEach(a.inputs) { input in
                    TallyTile(input.shortName, subtitle: input.longName,
                              tally: a.programInput == input.id ? .program : (a.previewInput == input.id ? .preview : .none),
                              disabled: true) {}
                }
            }
            HStack(spacing: Theme.Space.s) {
                status("Stream", a.streaming, a.streamDurationSec)
                status("Rec", a.recording, a.recordDurationSec)
            }
        }
    }

    private func status(_ name: String, _ on: Bool, _ seconds: Int?) -> some View {
        Text(on ? "\(name) \(durationText(seconds))" : "\(name) off")
            .font(Theme.Font.footnote.monospacedDigit())
            .foregroundStyle(on ? Theme.Palette.accent : Theme.Palette.text3)
    }
}

/// "h:mm:ss" from seconds.
private func durationText(_ seconds: Int?) -> String {
    guard let s = seconds else { return "--:--" }
    return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
}
