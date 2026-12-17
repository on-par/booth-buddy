// LANE E. Native read-only ATEM service. Frozen surface: init(host:mode:), SwitcherService.
import Foundation

public final class ATEMSwitcherService: SwitcherService, @unchecked Sendable {
    private let host: String
    private let mode: BrainConfig.ATEMMode
    private let queue = DispatchQueue(label: "booth.atem")
    private let log = Log("ATEM")
    private var hub: BrainHub?
    private var client: ATEMClient?
    private var sim: SimSwitcherService?
    private var publishTimer: DispatchSourceTimer?

    // State (all on `queue`).
    private var state = ATEMState()
    private var inputs: [Int: ATEMInput] = [:]
    private var linkUp = false
    private var streamBase: (sec: Int, at: TimeInterval)?
    private var recordBase: (sec: Int, at: TimeInterval)?
    private var seenProgram = false

    public init(host: String, mode: BrainConfig.ATEMMode) {
        self.host = host; self.mode = mode
    }

    public func start(hub: BrainHub) {
        self.hub = hub
        switch mode {
        case .off:
            hub.publish(link: LinkStatus(id: .atem, status: .disabled, detail: "ATEM off"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
        case .bridge:
            hub.publish(link: LinkStatus(id: .atem, status: .offline, detail: "bridge not built"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
        case .sim:
            let s = SimSwitcherService(); sim = s; s.start(hub: hub)
        case .native:
            startNative(hub)
        }
    }

    public func stop() {
        sim?.stop(); sim = nil
        client?.stop(); client = nil
        queue.async { [self] in publishTimer?.cancel(); publishTimer = nil }
    }

    private static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func startNative(_ hub: BrainHub) {
        hub.publish(link: LinkStatus(id: .atem, status: .connecting, detail: "ATEM connecting"))
        hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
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
            state = ATEMState(); inputs = [:]; streamBase = nil; recordBase = nil; seenProgram = false
            hub.publish(link: LinkStatus(id: .atem, status: .offline, detail: "ATEM offline"))
            hub.publish(atem: ATEMState(asOfMs: Self.nowMs()))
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
                if !state.streaming { streamBase = nil; state.streamDurationSec = nil }
            case .recordStatus(let raw):
                state.recording = raw & ATEMEvent.recordingBit != 0
                if !state.recording { recordBase = nil; state.recordDurationSec = nil }
            case .streamDuration(let s): streamBase = (s, t)
            case .recordDuration(let s): recordBase = (s, t)
            case .initComplete:
                log.debug("atem init complete host=\(host)")
            }
        }
        publishState()
    }

    private func publishState() {
        guard let hub else { return }
        let t = ProcessInfo.processInfo.systemUptime
        var s = state
        // Switcher pushes durations at its own cadence; extrapolate between updates.
        if s.streaming, let b = streamBase { s.streamDurationSec = b.sec + Int(t - b.at) }
        if s.recording, let b = recordBase { s.recordDurationSec = b.sec + Int(t - b.at) }
        s.asOfMs = Self.nowMs()
        hub.publish(atem: s)
    }
}
