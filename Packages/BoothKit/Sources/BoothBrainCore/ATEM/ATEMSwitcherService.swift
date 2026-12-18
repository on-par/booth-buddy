// Native ATEM service (ATEM Mini Pro ISO). Reads program/preview/inputs/macros/stream/record/transition state and,
// only when atem.controlArmed, sends switcher writes. Every write checks its expect* values against the current
// state first (stale_state), waits for the switcher's ACK, then for the matching state update (read-back).
import Foundation

public final class ATEMSwitcherService: SwitcherService, @unchecked Sendable {
    private let host: String
    private let mode: BrainConfig.ATEMMode
    private let controlArmed: Bool
    private let queue = DispatchQueue(label: "booth.atem")
    private let log = Log("ATEM")
    private var hub: BrainHub?
    private var client: ATEMClient?
    private var publishTimer: DispatchSourceTimer?

    /// How long a write waits for the switcher to report the new state.
    static let readBackTimeout: TimeInterval = 1.5

    // State (all on `queue`).
    private var state = ATEMState()
    private var inputs: [Int: ATEMInput] = [:]
    private var macros: [Int: String] = [:]          // used macro slots only
    private var runningMacro: Int?
    private var linkUp = false
    private var streamBase: (sec: Int, at: TimeInterval)?
    private var recordBase: (sec: Int, at: TimeInterval)?
    private var seenProgram = false
    private var waiters: [UUID: (ATEMState) -> Bool] = [:]

    public init(host: String, mode: BrainConfig.ATEMMode, controlArmed: Bool = false) {
        self.host = host; self.mode = mode; self.controlArmed = controlArmed
    }

    public func start(hub: BrainHub) {
        self.hub = hub
        switch mode {
        case .off, .sim:
            // The simulator runs as SimSwitcherService; this adapter is only built for native/bridge.
            hub.publish(link: LinkStatus(id: .atem, status: .disabled, detail: "ATEM off"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
        case .bridge:
            hub.publish(link: LinkStatus(id: .atem, status: .offline, detail: "bridge not built"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
        case .native:
            startNative(hub)
        }
    }

    public func stop() {
        queue.async { [self] in
            client?.stop(); client = nil
            publishTimer?.cancel(); publishTimer = nil
        }
    }

    private static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Source ids are 16-bit on the wire; anything else would be truncated onto a different input.
    static func checkSource(_ input: Int) throws {
        guard (0...0xFFFF).contains(input) else { throw ServiceError("Input \(input) is not a switcher source") }
    }

    private func startNative(_ hub: BrainHub) {
        hub.publish(link: LinkStatus(id: .atem, status: .connecting, detail: "ATEM connecting"))
        hub.publish(atem: ATEMState(asOfMs: Self.nowMs(), controlArmed: controlArmed))
        let c = ATEMClient(host: host, queue: queue)
        c.onLink = { [weak self] l in self?.handleLink(l) }
        c.onEvents = { [weak self] evs in self?.handle(evs) }
        client = c
        c.start()
        // 1 Hz publish so asOfMs and extrapolated durations stay fresh while linked.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, self.linkUp else { return }
            self.publishState()
        }
        publishTimer = t
        t.resume()
    }

    // MARK: Commands

    public func setPreview(input: Int) async throws {
        try await write("atem.setPreview", [.setPreview(source: input)], check: { _ in
            try Self.checkSource(input)
        }, readBack: { $0.previewInput == input })
    }

    public func setProgram(input: Int, expectProgram: Int?) async throws {
        try await write("atem.setProgram", [.setProgram(source: input)], check: { s in
            try Self.checkSource(input)
            try Self.expect(expectProgram, s.programInput, "program")
        }, readBack: { $0.programInput == input })
    }

    public func cut(expectProgram: Int?, expectPreview: Int?) async throws {
        var target: Int?
        try await write("atem.cut", [.cut()], check: { s in
            try Self.expect(expectProgram, s.programInput, "program")
            try Self.expect(expectPreview, s.previewInput, "preview")
            target = s.previewInput
        }, readBack: { s in target == nil || s.programInput == target })
    }

    public func auto(expectProgram: Int?, expectPreview: Int?) async throws {
        var before: Int?
        try await write("atem.auto", [.auto()], check: { s in
            try Self.expect(expectProgram, s.programInput, "program")
            try Self.expect(expectPreview, s.previewInput, "preview")
            guard s.inTransition != true else { throw ServiceError("A transition is already running", code: .staleState) }
            before = s.programInput
        }, readBack: { s in s.inTransition == true || s.programInput != before })
    }

    public func runMacro(index: Int) async throws {
        // UNVERIFIED: a very short macro may finish before MRPr reports it running, so the ACK is the confirmation.
        try await write("atem.macro", [.runMacro(index: index)], check: { s in
            guard s.macros?.contains(where: { $0.index == index }) == true else { throw ServiceError("Macro \(index + 1) is empty") }
        }, readBack: nil)
    }

    public func setStreaming(_ on: Bool, expectStreaming: Bool) async throws {
        try await write("atem.stream", [.setStreaming(on)], check: { s in
            try Self.expect(expectStreaming, s.streaming, "streaming")
        }, readBack: { s in on ? s.streamState != "idle" : (s.streamState == "stopping" || !s.streaming) })
    }

    public func setRecording(_ on: Bool, expectRecording: Bool) async throws {
        try await write("atem.record", [.setRecording(on)], check: { s in
            try Self.expect(expectRecording, s.recording, "recording")
        }, readBack: { s in on ? s.recording : (s.recordState == "stopping" || !s.recording) })
    }

    static func expect<T: Equatable>(_ expected: T?, _ actual: T?, _ what: String) throws {
        guard let expected, expected != actual else { return }
        throw ServiceError("Switcher \(what) changed; check and try again", code: .staleState)
    }

    /// Armed + linked + `check` (on the state queue), then send, await the ACK, then await `readBack` (if any).
    private func write(_ what: String, _ commands: [ATEMCommand], check: @escaping (ATEMState) throws -> Void,
                       readBack: ((ATEMState) -> Bool)?) async throws {
        guard controlArmed else {
            log.info("atem write refused op=\(what) code=not_armed")
            throw ServiceError("Switcher control is disarmed (atem.controlArmed)", code: .notArmed)
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard linkUp, let client else {
                    cont.resume(throwing: ServiceError("ATEM is offline")); return
                }
                do { try check(state) } catch { cont.resume(throwing: error); return }
                // Resumes exactly once: ACK failure, read-back match, or read-back timeout.
                var finished = false
                let waiterId = UUID()
                func finish(_ error: Error?) {
                    guard !finished else { return }
                    finished = true
                    waiters[waiterId] = nil
                    if let error {
                        log.warn("atem write failed op=\(what) host=\(host) code=\(errorCode(error))")
                        cont.resume(throwing: error)
                    } else {
                        cont.resume()
                    }
                }
                client.send(commands) { [self] acked in
                    guard acked else { return finish(ServiceError("ATEM did not acknowledge \(what)")) }
                    guard let readBack else { return finish(nil) }
                    if readBack(state) { return finish(nil) }
                    waiters[waiterId] = { s in
                        guard readBack(s) else { return false }
                        finish(nil); return true
                    }
                    queue.asyncAfter(deadline: .now() + Self.readBackTimeout) {
                        finish(ServiceError("ATEM did not confirm \(what)"))
                    }
                }
            }
        }
    }

    // MARK: State

    private func handleLink(_ l: ATEMClient.Link) {
        guard let hub else { return }
        switch l {
        case .connecting:
            linkUp = false
            hub.publish(link: LinkStatus(id: .atem, status: .connecting, detail: "ATEM connecting"))
        case .established:
            linkUp = true
            hub.publish(link: LinkStatus(id: .atem, status: .connected, detail: state.model ?? "ATEM"))
        case .lost:
            linkUp = false
            log.warn("atem link lost host=\(host)")
            state = ATEMState(); inputs = [:]; macros = [:]; runningMacro = nil
            streamBase = nil; recordBase = nil; seenProgram = false
            hub.publish(link: LinkStatus(id: .atem, status: .offline, detail: "ATEM offline"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs(), controlArmed: controlArmed))
        }
    }

    private func handle(_ events: [ATEMEvent]) {
        guard let hub else { return }
        let t = ProcessInfo.processInfo.systemUptime
        for e in events {
            switch e {
            case .program(let me, let src):
                guard me == 0 else { continue }
                if seenProgram, state.programInput != src {
                    let name = inputs[src]?.shortName ?? "Input \(src)"
                    hub.record(FlightDraft(kind: .auto, source: .atem, text: "Program: \(name)"))
                }
                seenProgram = true
                state.programInput = src
            case .preview(let me, let src):
                guard me == 0 else { continue }
                state.previewInput = src
            case .input(let id, let long, let short):
                // External camera/HDMI inputs only (ids 1...40); skip black, bars, media players, etc.
                guard (1...40).contains(id) else { continue }
                inputs[id] = ATEMInput(id: id, shortName: short.isEmpty ? "IN\(id)" : short,
                                       longName: long.isEmpty ? "Input \(id)" : long)
                state.inputs = inputs.values.sorted { $0.id < $1.id }
            case .product(let name):
                state.model = name
                if linkUp { hub.publish(link: LinkStatus(id: .atem, status: .connected, detail: name)) }
            case .streamStatus(let raw):
                state.streaming = raw & ATEMEvent.streamingBit != 0
                state.streamState = ATEMEvent.streamWord(raw)
                if !state.streaming { streamBase = nil; state.streamDurationSec = nil }
            case .recordStatus(let raw):
                state.recording = raw & ATEMEvent.recordingBit != 0
                state.recordState = ATEMEvent.recordWord(raw)
                if !state.recording { recordBase = nil; state.recordDurationSec = nil }
            case .streamDuration(let s): streamBase = (s, t)
            case .recordDuration(let s): recordBase = (s, t)
            case .transition(let me, let on):
                guard me == 0 else { continue }
                state.inTransition = on
            case .macro(let index, let used, let name):
                macros[index] = used ? (name.isEmpty ? "Macro \(index + 1)" : name) : nil
            case .macroRun(let running, let index):
                runningMacro = running ? index : nil
            case .initComplete:
                log.debug("atem init complete host=\(host)")
            }
        }
        state.macros = macros.keys.sorted().map { ATEMMacroInfo(index: $0, name: macros[$0] ?? "", running: runningMacro == $0) }
        for (id, w) in waiters where w(state) { waiters[id] = nil }
        publishState()
    }

    private func publishState() {
        guard let hub else { return }
        let t = ProcessInfo.processInfo.systemUptime
        var s = state
        // Switcher pushes durations at its own cadence; extrapolate between updates.
        if s.streaming, let b = streamBase { s.streamDurationSec = b.sec + Int(t - b.at) }
        if s.recording, let b = recordBase { s.recordDurationSec = b.sec + Int(t - b.at) }
        s.controlArmed = controlArmed
        s.asOfMs = Self.nowMs()
        hub.publish(atem: s)
    }
}
