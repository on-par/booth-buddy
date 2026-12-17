// TalkbackGuard: the ONLY code allowed to open/close the console gate or the Brain audio gate.
// Safety-critical. Implements interlocks S1-S9 (see README "Safety model").
//
// Concurrency model: all state lives on one serial queue `q`. Console gate operations are async and run strictly
// one at a time through `gateChain`; their completions hop back to `q` and are matched to the press by `generation`.
import Foundation
import BoothProtocol
import BoothSupport

public final class TalkbackGuard: TalkbackService, @unchecked Sendable {
    private struct Press {
        let clientId: String
        let name: String
        let pressId: String
        let targetId: String
        let buses: [Int]
        let generation: Int
        var lastHeartbeatMono: Int64
        var openedMono: Int64?
        var openedAtMs: Int64?
        /// Set when release/disconnect/timeout happens while still opening.
        var pendingClose: PTTCloseReason?
    }

    private enum Phase { case idle, opening(Press), open(Press), closing, fault }

    private let q = DispatchQueue(label: "booth.talkback.guard")
    private let config: BrainConfig.Talkback
    private let enabled: Bool
    private let armed: Bool
    private let maxSeconds: Int
    private let gate: TalkbackConsoleGate
    private let sink: TalkbackAudioSink
    private weak var hub: BrainHub?
    private let mixerOnline: () -> Bool
    /// Real Brain audio (audio.mode device): a press is denied audio_unavailable while the sink is not available.
    private let audioLive: Bool
    private let log = Log("TalkbackGuard")

    private var phase: Phase = .fault
    private var bootConfirmed = false
    private var generation = 0
    private var lastCloseReason: PTTCloseReason?
    private var published = PTTState()
    private var gateChain: Task<Void, Never>?
    private var gateOpsInFlight = 0
    private var timer: DispatchSourceTimer?
    private var lastIdleCheckMono: Int64 = 0
    private var wasMixerOnline = true
    private var unconfirmedMuteRetrying = false
    private var framesAccepted = 0
    private var framesDropped = 0
    private var stopped = false

    /// - Parameters:
    ///   - enabled: false force-disables talkback (every press denied `disabled`).
    ///   - armed: false denies every press with `not_armed` (real consoles ship disarmed).
    ///   - maxSeconds: max open duration (monotonic).
    ///   - mixerOnline: current console reachability.
    ///   - audioLive: true when the sink is real Brain audio (deny audio_unavailable when it is not available).
    public init(config: BrainConfig.Talkback, enabled: Bool, armed: Bool, maxSeconds: Int, gate: TalkbackConsoleGate,
                sink: TalkbackAudioSink, hub: BrainHub, mixerOnline: @escaping () -> Bool, audioLive: Bool = false) {
        self.config = config
        self.enabled = enabled
        self.armed = armed
        self.maxSeconds = max(1, maxSeconds)
        self.gate = gate
        self.sink = sink
        self.hub = hub
        self.mixerOnline = mixerOnline
        self.audioLive = audioLive
        gate.onUnsafeChange = { [weak self] in self?.q.async { self?.unsafeRoutingDetected() } }
    }

    // MARK: TalkbackService

    public var currentState: PTTState { q.sync { published } }

    public func debugStats() -> TalkbackDebugStats {
        q.sync { TalkbackDebugStats(state: published.state, framesAccepted: framesAccepted, framesDropped: framesDropped) }
    }

    /// S1: force-mute before any client can connect. Retries every 2 s until confirmed; presses are denied meanwhile.
    public func bootForceMute() async {
        sink.setGate(open: false)
        let ok = await runGate { await self.gate.forceMute() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            q.async {
                self.handleBootResult(ok)
                self.startWatchdog()
                c.resume()
            }
        }
    }

    private func handleBootResult(_ ok: Bool) {
        if ok {
            bootConfirmed = true
            if case .fault = phase { phase = .idle }
            log.info("boot force-mute confirmed strip=\(config.stripPrefix)")
            record("Talkback strip force-muted and confirmed at boot")
            publishState()
        } else {
            phase = .fault
            log.warn("boot force-mute NOT confirmed strip=\(config.stripPrefix); retrying every 2 s")
            hub?.alert(.critical, "Talkback strip mute not confirmed. Talkback disabled until the console confirms.")
            record("Boot force-mute not confirmed", kind: .issue)
            publishState()
            q.asyncAfter(deadline: .now() + 2) { [weak self] in self?.retryBootMute() }
        }
    }

    private func retryBootMute() {
        guard !stopped, !bootConfirmed else { return }
        Task {
            let ok = await self.runGate { await self.gate.forceMute() }
            self.q.async { self.handleBootResult(ok) }
        }
    }

    public func begin(clientId: String, name: String, pressId: String, targetId: String) {
        q.async { self.handleBegin(clientId: clientId, name: name, pressId: pressId, targetId: targetId) }
    }

    public func heartbeat(clientId: String, pressId: String, seq: Int) {
        q.async {
            switch self.phase {
            case .opening(var p) where p.clientId == clientId && p.pressId == pressId:
                p.lastHeartbeatMono = MonotonicClock.nowMs(); self.phase = .opening(p)
            case .open(var p) where p.clientId == clientId && p.pressId == pressId:
                p.lastHeartbeatMono = MonotonicClock.nowMs(); self.phase = .open(p)
            default:
                break // mismatched / expired press: ignored (S5: a max_duration close needs a fresh press)
            }
        }
    }

    public func end(clientId: String, pressId: String) {
        q.async {
            guard let p = self.currentPress, p.clientId == clientId, p.pressId == pressId else { return }
            self.close(.released)
        }
    }

    public func clientDisconnected(_ clientId: String) {
        q.async {
            guard let p = self.currentPress, p.clientId == clientId else { return }
            self.close(.disconnected)
        }
    }

    /// Operator "Kill talkback": closes any open or opening press through the normal close path. Only ever closes.
    public func operatorKill(by: String) {
        q.async {
            guard self.currentPress != nil else { return }
            self.log.info("operator kill")
            self.record("Talkback killed by \(by)")
            self.close(.operatorKill)
        }
    }

    public func audio(clientId: String, frame: AudioFrame) {
        q.async {
            if case .open(let p) = self.phase, p.clientId == clientId, frame.kind == .talkback {
                self.framesAccepted += 1
                self.sink.push(frame: frame)
            } else {
                self.framesDropped += 1
            }
        }
    }

    public func shutdown() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            q.async {
                self.sink.setGate(open: false)
                if self.currentPress != nil { self.close(.brainShutdown) }
                c.resume()
            }
        }
        // S1 on shutdown: wait for any close, then force-mute once more with read-back.
        let ok = await runGate { await self.gate.forceMute() }
        q.sync {
            stopped = true
            timer?.cancel(); timer = nil
        }
        log.info("shutdown force-mute confirmed=\(ok)")
    }

    // MARK: Begin

    private var currentPress: Press? {
        switch phase {
        case .opening(let p), .open(let p): return p
        default: return nil
        }
    }

    private func deny(_ clientId: String, _ pressId: String, _ reason: PTTDenyReason, _ detail: String? = nil) {
        log.info("deny press=\(pressId.prefix(8)) reason=\(reason.rawValue)")
        hub?.send(.pttDenied(PTTDenied(pressId: pressId, reason: reason, detail: detail)), to: clientId)
        record("Talk denied: \(reason.rawValue)" + (detail.map { " (\($0))" } ?? ""))
    }

    /// Target id -> buses. "all" is the union of every configured target. Anything mains-like is rejected.
    private func resolveBuses(_ targetId: String) -> [Int]? {
        let id = targetId.lowercased().trimmingCharacters(in: .whitespaces)
        let forbidden = ["main", "mains", "lr", "l/r", "master", "mono", "st", "stereo"]
        if forbidden.contains(where: { id == $0 || id.hasPrefix($0 + "_") || id.hasPrefix($0 + "-") || id.contains("main") }) {
            return nil
        }
        if id == "all" {
            let all = Set(config.targets.flatMap(\.buses))
            return all.isEmpty ? nil : all.sorted()
        }
        guard let t = config.targets.first(where: { $0.id.lowercased() == id }) else { return nil }
        let buses = Array(Set(t.buses)).filter { (1...16).contains($0) }.sorted()
        return buses.isEmpty ? nil : buses
    }

    private func handleBegin(clientId: String, name: String, pressId: String, targetId: String) {
        guard !stopped else { return deny(clientId, pressId, .disabled, "brain stopping") }
        guard enabled else { return deny(clientId, pressId, .disabled) }
        guard armed else { return deny(clientId, pressId, .notArmed) }
        guard !audioLive || sink.isAvailable else { return deny(clientId, pressId, .audioUnavailable) }
        guard bootConfirmed else { return deny(clientId, pressId, .consoleOffline, "strip mute not confirmed") }
        if let p = currentPress, p.clientId == clientId, p.pressId == pressId { return } // duplicate begin
        guard case .idle = phase else { return deny(clientId, pressId, .busy) }
        guard gateOpsInFlight == 0 else { return deny(clientId, pressId, .busy, "console busy") }
        guard let buses = resolveBuses(targetId) else { return deny(clientId, pressId, .invalidTarget) }
        guard mixerOnline() else { return deny(clientId, pressId, .consoleOffline) }

        generation += 1
        let gen = generation
        let press = Press(clientId: clientId, name: name, pressId: pressId, targetId: targetId, buses: buses,
                          generation: gen, lastHeartbeatMono: MonotonicClock.nowMs())
        phase = .opening(press)
        publishState()
        log.info("opening press=\(pressId.prefix(8)) target=\(targetId) buses=\(buses)")

        Task {
            var failure: (PTTDenyReason, String?)?
            do {
                try await self.runGateThrowing { try await self.gate.preflight(buses: buses) }   // S6
                try await self.runGateThrowing { try await self.gate.open(buses: buses) }        // S7
            } catch let e as TalkbackGateError {
                switch e {
                case .consoleOffline: failure = (.consoleOffline, nil)
                case .mainsRouted(let d): failure = (.mainsRouted, d)
                case .readbackFailed: failure = (.readbackFailed, nil)
                }
            } catch {
                failure = (.readbackFailed, errorCode(error))
            }
            if let failure {
                // Fail closed: make sure the strip is muted whatever the gate managed to do.
                let muted = await self.runGate { await self.gate.close() }
                self.q.async { self.openFailed(gen: gen, reason: failure.0, detail: failure.1, muteConfirmed: muted) }
            } else {
                self.q.async { self.openConfirmed(gen: gen) }
            }
        }
    }

    private func openConfirmed(gen: Int) {
        guard case .opening(var p) = phase, p.generation == gen else {
            // Press vanished (should not happen: closes during opening are deferred). Fail closed anyway.
            log.warn("open confirmed for stale press gen=\(gen); muting")
            sink.setGate(open: false)
            closeConsole(reason: nil)
            return
        }
        if let reason = p.pendingClose {
            // Released / disconnected / timed out while opening: never publish open.
            phase = .open(p)
            close(reason)
            return
        }
        sink.setGate(open: true) // S8: audio gate opens only after console confirmed
        p.openedMono = MonotonicClock.nowMs()
        p.openedAtMs = nowMs()
        p.lastHeartbeatMono = max(p.lastHeartbeatMono, MonotonicClock.nowMs() - 200)
        phase = .open(p)
        log.info("OPEN confirmed press=\(p.pressId.prefix(8)) target=\(p.targetId)")
        record("Talkback open to \(p.targetId) by \(p.name)")
        publishState()
    }

    private func openFailed(gen: Int, reason: PTTDenyReason, detail: String?, muteConfirmed: Bool) {
        guard case .opening(let p) = phase, p.generation == gen else { return }
        sink.setGate(open: false)
        phase = .idle
        deny(p.clientId, p.pressId, reason, detail)
        if !muteConfirmed { muteUnconfirmed() }
        publishState()
    }

    // MARK: Close

    /// Idempotent, never throws. Order: audio gate FIRST, publish closing, console close + read-back, publish idle.
    private func close(_ reason: PTTCloseReason) {
        switch phase {
        case .idle, .closing, .fault:
            return
        case .opening(var p):
            sink.setGate(open: false)
            if p.pendingClose == nil { p.pendingClose = reason; phase = .opening(p) }
            return
        case .open(let p):
            sink.setGate(open: false) // S8
            phase = .closing
            lastCloseReason = reason
            log.info("closing press=\(p.pressId.prefix(8)) reason=\(reason.rawValue)")
            publishState(holder: p)
            record("Talkback closed (\(reason.rawValue))")
            closeConsole(reason: reason)
        }
    }

    private func closeConsole(reason: PTTCloseReason?) {
        Task {
            let ok = await self.runGate { await self.gate.close() }
            self.q.async {
                if case .closing = self.phase { self.phase = .idle }
                if !ok { self.muteUnconfirmed() }
                self.publishState()
            }
        }
    }

    /// The console did not confirm the mute: critical alert to all clients and keep retrying.
    private func muteUnconfirmed() {
        hub?.alert(.critical, "TALKBACK MAY BE OPEN — mute the talkback strip on the console")
        record("Talkback mute NOT confirmed by console", kind: .issue)
        guard !unconfirmedMuteRetrying else { return }
        unconfirmedMuteRetrying = true
        retryUnconfirmedMute()
    }

    private func retryUnconfirmedMute() {
        q.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.stopped else { return }
            Task {
                let ok = await self.runGate { await self.gate.forceMute() }
                self.q.async {
                    if ok {
                        self.unconfirmedMuteRetrying = false
                        self.hub?.alert(.info, "Talkback strip mute confirmed")
                        self.record("Talkback mute confirmed after retry")
                    } else {
                        self.retryUnconfirmedMute()
                    }
                }
            }
        }
    }

    private func unsafeRoutingDetected() {
        guard currentPress != nil else { return }
        log.warn("unsafe routing change while open; closing")
        hub?.alert(.critical, "Talkback closed: strip or target bus routed to mains")
        close(.unsafeRouting)
    }

    // MARK: Watchdog (50 ms, monotonic)

    private func startWatchdog() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func tick() {
        let now = MonotonicClock.nowMs()
        let online = mixerOnline()
        switch phase {
        case .opening(var p):
            if now - p.lastHeartbeatMono > Int64(config.heartbeatTimeoutMs), p.pendingClose == nil {
                p.pendingClose = .heartbeatLost; phase = .opening(p)                       // S3
            }
        case .open(let p):
            if !online {                                                                  // S9
                hub?.alert(.critical, "Console went offline while talkback was open")
                close(.consoleOffline)
            } else if now - p.lastHeartbeatMono > Int64(config.heartbeatTimeoutMs) {
                close(.heartbeatLost)                                                     // S3
            } else if let o = p.openedMono, now - o >= Int64(maxSeconds) * 1000 {
                close(.maxDuration)                                                       // S5
            }
        case .idle, .closing, .fault:
            break
        }
        // Every 2 s while idle: idle enforcement (strip seen open) and force-mute on console reconnect.
        if now - lastIdleCheckMono >= 2000 {
            lastIdleCheckMono = now
            let reconnected = online && !wasMixerOnline
            wasMixerOnline = online
            if case .idle = phase, gateOpsInFlight == 0, online {
                if reconnected {
                    log.info("console reconnected; force-muting talkback strip")
                    enforceMute(alert: nil)
                } else if gate.isStripOpenCached == true {
                    log.warn("talkback strip open while idle; re-muting")
                    enforceMute(alert: "Talkback strip was open while idle. Re-muted by Booth Brain.")
                }
            }
        }
    }

    private func enforceMute(alert: String?) {
        if let alert {
            hub?.alert(.warn, alert)
            record(alert, kind: .issue)
        }
        Task {
            let ok = await self.runGate { await self.gate.forceMute() }
            if !ok { self.q.async { self.muteUnconfirmed() } }
        }
    }

    // MARK: Gate serialisation

    private func chain<T>(_ op: @escaping () async -> T) async -> T {
        let result: T = await withCheckedContinuation { (cont: CheckedContinuation<T, Never>) in
            q.async {
                self.gateOpsInFlight += 1
                let prev = self.gateChain
                self.gateChain = Task {
                    await prev?.value
                    let r = await op()
                    self.q.async { self.gateOpsInFlight -= 1 }
                    cont.resume(returning: r)
                }
            }
        }
        return result
    }

    private func runGate<T>(_ op: @escaping () async -> T) async -> T { await chain(op) }

    private func runGateThrowing(_ op: @escaping () async throws -> Void) async throws {
        let err: Error? = await chain {
            do { try await op(); return nil } catch { return error }
        }
        if let err { throw err }
    }

    // MARK: Publishing

    private func publishState(holder: Press? = nil) {
        var s = PTTState(maxDurationSec: maxSeconds)
        s.lastCloseReason = lastCloseReason
        switch phase {
        case .idle: s.state = .idle
        case .fault: s.state = .fault
        case .closing:
            s.state = .closing
            if let h = holder { fill(&s, h) } else {
                s.holderClientId = published.holderClientId; s.holderName = published.holderName
                s.targetId = published.targetId; s.pressId = published.pressId
            }
        case .opening(let p): s.state = .opening; fill(&s, p)
        case .open(let p):
            s.state = .open; fill(&s, p)
            s.openedAtMs = p.openedAtMs
            s.confirmed = true
        }
        guard s != published else { return }
        published = s
        hub?.publish(ptt: s)
    }

    private func fill(_ s: inout PTTState, _ p: Press) {
        s.holderClientId = p.clientId; s.holderName = p.name; s.targetId = p.targetId; s.pressId = p.pressId
    }

    private func record(_ text: String, kind: FlightKind = .auto) {
        hub?.record(FlightDraft(kind: kind, source: .talkback, text: text))
    }
}
