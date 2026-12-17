// Simulated ATEM Mini Pro ISO. Accepts every switcher command (always armed), never changes program on its own,
// keeps stream/record durations running, has a few named macros that run briefly, publishes at 1 Hz and on change.
// Loopback debug routes (sim only): POST /debug/atem/disarm?on=1|0 (pretend the Host is disarmed, so the service
// refuses writes with not_armed) and POST /debug/atem/reset (initial state).
import Foundation

public final class SimSwitcherService: SwitcherService, DebugRouteProvider, @unchecked Sendable {
    static let macroNames = ["Opening", "Sermon cams", "Closing"]
    static let macroSeconds: TimeInterval = 1.5
    static let autoSeconds: TimeInterval = 1.0

    private let queue = DispatchQueue(label: "booth.atem.sim")
    private let log = Log("ATEMSim")
    private var timer: DispatchSourceTimer?
    private var hub: BrainHub?

    // State (all on `queue`).
    private var program = 1
    private var preview = 2
    private var inTransition = false
    private var streamingSince: (base: Int, at: Date)?
    private var recordingSince: (base: Int, at: Date)?
    private var runningMacro: Int?
    private var pretendDisarmed = false
    private var generation = 0      // invalidates pending macro/auto completions after a reset

    public init() {}

    public func start(hub: BrainHub) {
        queue.async { [self] in
            guard timer == nil else { return }
            self.hub = hub
            reset()
            hub.publish(link: LinkStatus(id: .atem, status: .sim, detail: "ATEM simulator"))
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.publish() }
            timer = t
            t.resume()
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil; hub = nil
        }
    }

    private func reset() {
        generation += 1
        program = 1; preview = 2; inTransition = false; runningMacro = nil; pretendDisarmed = false
        streamingSince = (42 * 60 + 5, Date())    // 42:05 / 42:18, as in the mockup
        recordingSince = (42 * 60 + 18, Date())
        publish()
    }

    // MARK: Commands

    public func setPreview(input: Int) async throws {
        try await run("atem.setPreview") { s in s.preview = input }
    }

    public func setProgram(input: Int, expectProgram: Int?) async throws {
        try await run("atem.setProgram") { s in
            try ATEMSwitcherService.expect(expectProgram, s.program, "program")
            s.program = input
        }
    }

    public func cut(expectProgram: Int?, expectPreview: Int?) async throws {
        try await run("atem.cut") { s in
            try s.expectTransition(expectProgram, expectPreview)
            swap(&s.program, &s.preview)
        }
    }

    public func auto(expectProgram: Int?, expectPreview: Int?) async throws {
        try await run("atem.auto") { s in
            try s.expectTransition(expectProgram, expectPreview)
            guard !s.inTransition else { throw ServiceError("A transition is already running", code: .staleState) }
            s.inTransition = true
            let gen = s.generation
            s.queue.asyncAfter(deadline: .now() + Self.autoSeconds) {
                guard gen == s.generation, s.inTransition else { return }
                s.inTransition = false
                swap(&s.program, &s.preview)
                s.publish()
            }
        }
    }

    public func runMacro(index: Int) async throws {
        try await run("atem.macro") { s in
            guard Self.macroNames.indices.contains(index) else { throw ServiceError("Macro \(index + 1) is empty") }
            s.runningMacro = index
            let gen = s.generation
            s.queue.asyncAfter(deadline: .now() + Self.macroSeconds) {
                guard gen == s.generation, s.runningMacro == index else { return }
                s.runningMacro = nil
                s.publish()
            }
        }
    }

    public func setStreaming(_ on: Bool, expectStreaming: Bool) async throws {
        try await run("atem.stream") { s in
            try ATEMSwitcherService.expect(expectStreaming, s.streamingSince != nil, "streaming")
            if on != (s.streamingSince != nil) { s.streamingSince = on ? (0, Date()) : nil }
        }
    }

    public func setRecording(_ on: Bool, expectRecording: Bool) async throws {
        try await run("atem.record") { s in
            try ATEMSwitcherService.expect(expectRecording, s.recordingSince != nil, "recording")
            if on != (s.recordingSince != nil) { s.recordingSince = on ? (0, Date()) : nil }
        }
    }

    private func expectTransition(_ expectProgram: Int?, _ expectPreview: Int?) throws {
        try ATEMSwitcherService.expect(expectProgram, program, "program")
        try ATEMSwitcherService.expect(expectPreview, preview, "preview")
    }

    /// Runs `body` on the state queue after the arming check, then publishes.
    private func run(_ what: String, _ body: @escaping (SimSwitcherService) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !pretendDisarmed else {
                        throw ServiceError("Switcher control is disarmed (atem.controlArmed)", code: .notArmed)
                    }
                    try body(self)
                    publish()
                    cont.resume()
                } catch {
                    log.debug("sim write refused op=\(what) code=\((error as? ServiceError)?.code?.rawValue ?? errorCode(error))")
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Publish

    private func publish() {
        var s = SampleData.atem()
        let now = Date()
        s.model = "ATEM Mini Pro ISO"
        s.programInput = program
        s.previewInput = preview
        s.inTransition = inTransition
        s.streaming = streamingSince != nil
        s.recording = recordingSince != nil
        s.streamState = s.streaming ? "streaming" : "idle"
        s.recordState = s.recording ? "recording" : "idle"
        s.streamDurationSec = streamingSince.map { $0.base + Int(now.timeIntervalSince($0.at)) }
        s.recordDurationSec = recordingSince.map { $0.base + Int(now.timeIntervalSince($0.at)) }
        s.macros = Self.macroNames.enumerated().map { ATEMMacroInfo(index: $0.offset, name: $0.element, running: runningMacro == $0.offset) }
        s.controlArmed = !pretendDisarmed
        s.asOfMs = Int64(now.timeIntervalSince1970 * 1000)
        hub?.publish(atem: s)
    }

    // MARK: Debug routes

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        server.route("POST", "/debug/atem/disarm") { [weak self] req in
            guard let self else { return .notFound }
            let on = DebugRoutes.flag(req.query["on"])
            self.queue.sync { self.pretendDisarmed = on; self.publish() }
            return DebugRoutes.jsonObject(["ok": true, "disarmed": on])
        }
        server.route("POST", "/debug/atem/reset") { [weak self] _ in
            guard let self else { return .notFound }
            self.queue.sync { self.reset() }
            return DebugRoutes.jsonObject(["ok": true])
        }
    }
}
