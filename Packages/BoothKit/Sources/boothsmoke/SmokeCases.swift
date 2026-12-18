// The smoke cases from the plan (section 9). Each returns a short detail string or throws SmokeFailure.
import Foundation
import BoothProtocol
import BoothSupport
import BoothTransport

enum Smoke {
    static let stripOn = "/ch/32/mix/on"
    static let stripSt = "/ch/32/mix/st"

    typealias Case = (name: String, run: (Ctx) async throws -> String)

    static let all: [Case] = [
        ("hello", hello), ("bad-code", badCode), ("meters", meters), ("mute", mute), ("pp", pp), ("pco", pco),
        ("lighting", lighting), ("chat", chat), ("flight", flight), ("listen", listen),
        ("ptt-boot", pttBoot), ("ptt-release", pttRelease), ("ptt-heartbeat", pttHeartbeat),
        ("ptt-disconnect", pttDisconnect), ("ptt-max", pttMax), ("ptt-mains", pttMains),
        ("ptt-readback", pttReadback), ("ptt-offline", pttOffline), ("ptt-busy", pttBusy), ("ptt-gate", pttGate),
    ]

    static func ms(since t: Int64) -> Int { Int(MonotonicClock.nowMs() - t) }

    // MARK: Basics

    static func hello(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let t0 = MonotonicClock.nowMs()
        let w = try await c.connectPaired(ctx)
        let took = ms(since: t0)
        try require(took <= 2000, "welcome took \(took) ms")
        let raw = (try? JSONSerialization.jsonObject(with: c.welcomeRaw ?? Data())) as? [String: Any]
        try require((raw?["v"] as? Int) == 1, "envelope v != 1")
        let s = w.snapshot
        try require(w.simMode, "simMode false")
        try require(s.mixer.channels.count >= 4, "mixer channels \(s.mixer.channels.count) < 4")
        try require(!(s.pp.current?.text ?? "").isEmpty, "slide text empty")
        try require(s.pco.items.count >= 5, "plan items \(s.pco.items.count) < 5")
        try require(s.atem.programInput != nil, "atem programInput nil")
        try require(s.lighting.cues.count >= 1, "no lighting cues")
        return "welcome in \(took) ms, \(s.mixer.channels.count) ch, \(s.pco.items.count) plan items, \(s.lighting.cues.count) cues"
    }

    static func badCode(_ ctx: Ctx) async throws -> String {
        let bad = SmokeClient(name: "Smoke Bad", ctx: ctx)
        defer { bad.close() }
        guard case .rejected(let r) = try await bad.connect(code: ctx.code == "999999" ? "111111" : "999999") else {
            throw fail("wrong code was accepted")
        }
        try require(r == .badCode, "reason \(r.rawValue), expected bad_code")
        let dbg = Debug(ctx: ctx)
        let before = try await dbg.x32Get("/ch/01/mix/on")
        let m = bad.mark()
        bad.send(.mixerSetMute(SetMute(channel: 1, muted: before != 0)), id: "bad-1")
        await sleepMs(600)
        let after = try await dbg.x32Get("/ch/01/mix/on")
        try require(after == before, "command from unpaired client changed /ch/01/mix/on")
        try require(!bad.messages(since: m).contains { if case .ack = $0.message { return true }; return false }, "unpaired client got an ack")

        let v = SmokeClient(name: "Smoke Ver", ctx: ctx)
        defer { v.close() }
        guard case .rejected(let r2) = try await v.connect(code: ctx.code, protocolVersion: 2) else { throw fail("version 2 was accepted") }
        try require(r2 == .badVersion, "reason \(r2.rawValue), expected bad_version")
        return "bad_code and bad_version rejected, command ignored"
    }

    static func meters(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        _ = try await c.connectPaired(ctx)
        let m = c.mark()
        await sleepMs(2000)
        let n = c.messages(since: m).filter { if case .mixerMeters = $0.message { return true }; return false }.count
        try require(n >= 10, "\(n) meters messages in 2 s, need 10")
        return "\(n) meters in 2 s"
    }

    static func mute(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        let dbg = Debug(ctx: ctx)
        guard let ch = w.snapshot.mixer.channels.first(where: { $0.id == 1 }) else { throw fail("channel 1 not in snapshot") }
        let target = !ch.muted
        func set(_ muted: Bool) async throws -> Int {
            let m = c.mark(); let t0 = MonotonicClock.nowMs()
            c.send(.mixerSetMute(SetMute(channel: 1, muted: muted)), id: "mute-\(muted)")
            let hit = await c.wait(since: m, timeoutMs: 1000) {
                if case .mixerState(let s) = $0 { return s.channels.first { $0.id == 1 }?.muted == muted }
                return false
            }
            try require(hit != nil, "mixer.state did not show ch1 muted=\(muted) within 1 s")
            return ms(since: t0)
        }
        let took = try await set(target)
        let v = try await dbg.x32Get("/ch/01/mix/on")
        _ = try? await set(ch.muted)
        try require(v == (target ? 0 : 1), "/ch/01/mix/on = \(v.map { String($0) } ?? "nil"), expected \(target ? 0 : 1)")
        return "mixer.state in \(took) ms, console agrees"
    }

    static func pp(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        let base = w.snapshot.pp.slideIndex ?? 0
        var m = c.mark()
        c.send(.ppTrigger(PPTrigger(action: .next)), id: "pp-1")
        let hit = await c.wait(since: m, timeoutMs: 3000) { if case .ppState(let p) = $0 { return p.slideIndex == base + 1 }; return false }
        try require(hit != nil, "slideIndex did not reach \(base + 1)")
        m = c.mark()
        c.send(.ppStageMessage(StageMessage(text: "smoke stage")), id: "pp-2")
        let msg = await c.wait(since: m, timeoutMs: 3000) { if case .ppState(let p) = $0 { return p.stageMessage == "smoke stage" }; return false }
        try require(msg != nil, "stage message did not round-trip")
        m = c.mark()
        c.send(.ppClearStageMessage)
        let cleared = await c.wait(since: m, timeoutMs: 3000) { if case .ppState(let p) = $0 { return p.stageMessage.isEmpty }; return false }
        c.send(.ppTrigger(PPTrigger(action: .previous)))
        try require(cleared != nil, "stage message did not clear")
        return "slide \(base) -> \(base + 1), stage message round-trip"
    }

    static func pco(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        let base = w.snapshot.pco.currentIndex ?? 0
        let m = c.mark()
        c.send(.pcoAdvance(PCOAdvance(direction: .next)), id: "pco-1")
        let hit = await c.wait(since: m, timeoutMs: 3000) { if case .pcoState(let p) = $0 { return p.currentIndex == base + 1 }; return false }
        c.send(.pcoAdvance(PCOAdvance(direction: .previous)))
        try require(hit != nil, "currentIndex did not reach \(base + 1)")
        return "plan index \(base) -> \(base + 1)"
    }

    static func lighting(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        guard let cue = w.snapshot.lighting.cues.first else { throw fail("no cues") }
        let m = c.mark()
        c.send(.lightingTrigger(LightingTrigger(cueId: cue.id)), id: "light-1")
        let hit = await c.wait(since: m, timeoutMs: 3000) { if case .lightingState(let l) = $0 { return l.lastCueId == cue.id }; return false }
        guard case .lightingState(let l)? = hit?.message else { throw fail("lighting.state with lastCueId=\(cue.id) not seen") }
        try require(!l.confirmed, "confirmed should be false (fire and forget)")
        return "cue \(cue.id) sent, confirmed=false"
    }

    static func chat(_ ctx: Ctx) async throws -> String {
        let a = SmokeClient(name: "Smoke A", ctx: ctx), b = SmokeClient(name: "Smoke B", ctx: ctx)
        defer { a.close(); b.close() }
        _ = try await a.connectPaired(ctx); _ = try await b.connectPaired(ctx)
        let text = "hello booth \(UUID().uuidString.prefix(6))"
        let m = b.mark(); let t0 = MonotonicClock.nowMs()
        a.send(.chatSend(ChatSend(channelId: "booth", text: text, clientMsgId: UUID().uuidString)), id: "chat-1")
        let hit = await b.wait(since: m, timeoutMs: 2000) { if case .chatMessage(let c) = $0 { return c.text == text && c.channelId == "booth" }; return false }
        guard case .chatMessage(let msg)? = hit?.message else { throw fail("B did not receive chat.message") }
        try require(msg.fromName == "Smoke A", "fromName \(msg.fromName)")
        return "delivered in \(ms(since: t0)) ms"
    }

    static func flight(_ ctx: Ctx) async throws -> String {
        let a = SmokeClient(name: "Smoke A", ctx: ctx), b = SmokeClient(name: "Smoke B", ctx: ctx)
        defer { a.close(); b.close() }
        _ = try await a.connectPaired(ctx); _ = try await b.connectPaired(ctx)
        let text = "smoke issue \(UUID().uuidString.prefix(6))"
        let ma = a.mark(), mb = b.mark()
        a.send(.flightLog(FlightLog(kind: .issue, text: text)), id: "fl-1")
        func isEntry(_ s: ServerMessage) -> Bool { if case .flightEntry(let e) = s { return e.text == text && e.kind == .issue }; return false }
        let ea = await a.wait(since: ma, timeoutMs: 2000, isEntry)
        let eb = await b.wait(since: mb, timeoutMs: 2000, isEntry)
        try require(ea != nil, "A did not get flight.entry")
        try require(eb != nil, "B did not get flight.entry")
        let m = a.mark()
        a.send(.flightExport(FlightExport(format: "csv")), id: "fl-2")
        let ex = await a.wait(since: m, timeoutMs: 2000) { if case .flightExportData = $0 { return true }; return false }
        guard case .flightExportData(let d)? = ex?.message else { throw fail("no flight.exportData") }
        try require(d.text.contains(text), "export CSV does not contain the logged text")
        try require(d.filename.hasPrefix("flight-") && d.filename.hasSuffix(".csv"), "filename \(d.filename)")
        return "entry on both clients, export \(d.filename) \(d.text.count) chars"
    }

    static func listen(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        _ = try await c.connectPaired(ctx)
        var m = c.mark(); let bm = c.binaryMark()
        c.send(.listenStart(ListenStart(mixId: "foh")), id: "ls-1")
        let st = await c.wait(since: m, timeoutMs: 2000) { if case .listenState(let l) = $0 { return l.active && l.mixId == "foh" }; return false }
        guard case .listenState(let ls)? = st?.message else { throw fail("no active listen.state for foh") }
        await sleepMs(1000)
        let frames = c.binaryFrames(since: bm)
        var valid = 0
        for f in frames {
            if let a = AudioFrame.decode(f), a.kind == .listen, a.channels == ls.channels, a.sampleRate == ls.sampleRate,
               a.pcm.count == AudioFrame.payloadBytes(sampleRate: a.sampleRate, channels: a.channels) { valid += 1 }
        }
        try require(valid >= 40, "\(valid) valid listen frames in 1 s (\(frames.count) total), need 40")
        m = c.mark()
        c.send(.listenStop, id: "ls-2")
        _ = await c.wait(since: m, timeoutMs: 1000) { if case .listenState(let l) = $0 { return !l.active }; return false }
        await sleepMs(300)
        let settled = c.binaryMark()
        await sleepMs(300)
        let extra = c.binaryMark() - settled
        try require(extra == 0, "\(extra) frames arrived more than 300 ms after listen.stop")
        return "\(valid) frames/s at \(ls.sampleRate) Hz x\(ls.channels), stopped cleanly"
    }

    // MARK: PTT helpers

    static func waitMixerLink(_ dbg: Debug, offline: Bool, timeoutMs: Int) async throws -> Int {
        let t0 = MonotonicClock.nowMs()
        while ms(since: t0) < timeoutMs {
            let link = try await dbg.state().links.first { $0.id == .mixer }
            if offline ? link?.status == .offline : link?.status != .offline { return ms(since: t0) }
            await sleepMs(200)
        }
        throw fail("mixer link did not go \(offline ? "offline" : "back online") within \(timeoutMs) ms")
    }

    static func waitIdle(_ dbg: Debug, timeoutMs: Int = 6000) async throws {
        let t0 = MonotonicClock.nowMs()
        var last = PTTPhase.fault
        while ms(since: t0) < timeoutMs {
            last = try await dbg.state().ptt.state
            if last == .idle { return }
            await sleepMs(100)
        }
        throw fail("ptt.state not idle after reset (\(last.rawValue))")
    }

    static func resetSim(_ dbg: Debug) async throws {
        try await dbg.stuck(false)
        try await dbg.offline(false)
        try await dbg.x32Set(stripSt, 0)
        _ = try await waitMixerLink(dbg, offline: false, timeoutMs: 6000)
        try await waitIdle(dbg)
    }

    static func expectStrip(_ dbg: Debug, _ expected: Double, _ message: String) async throws {
        let v = try await stripValue(dbg)
        try require(v == expected, "\(message) (mix/on = \(v))")
    }

    static func newPress() -> String { "press-" + UUID().uuidString.prefix(8) }

    /// begin + heartbeats, waits for the confirmed open state. Returns ms to open.
    @discardableResult
    static func open(_ c: SmokeClient, target: String = "band", pressId: String, timeoutMs: Int = 1500) async throws -> Int {
        let m = c.mark(); let t0 = MonotonicClock.nowMs()
        c.send(.pttBegin(PTTBegin(pressId: pressId, targetId: target)), id: "begin-\(pressId)")
        c.startHeartbeats(pressId: pressId)
        let hit = await c.wait(since: m, timeoutMs: timeoutMs) {
            switch $0 {
            case .pttState(let s): return s.state == .open && s.confirmed && s.pressId == pressId
            case .pttDenied(let d): return d.pressId == pressId
            default: return false
            }
        }
        switch hit?.message {
        case .pttState?: return Int(hit!.atMs - t0)
        case .pttDenied(let d)?: throw fail("begin denied: \(d.reason.rawValue)")
        default: throw fail("ptt did not reach open within \(timeoutMs) ms")
        }
    }

    static func pttClient(_ ctx: Ctx, _ name: String = "Smoke A") async throws -> SmokeClient {
        let c = SmokeClient(name: name, ctx: ctx)
        do { _ = try await c.connectPaired(ctx) } catch { c.close(); throw error }
        return c
    }

    static func stripValue(_ dbg: Debug, _ addr: String = stripOn) async throws -> Double {
        guard let v = try await dbg.x32Get(addr) else { throw fail("console has no value for \(addr)") }
        return v
    }

    // MARK: PTT cases

    static func pttBoot(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let on = try await stripValue(dbg), st = try await stripValue(dbg, stripSt)
        try require(on == 0, "strip mix/on = \(on), expected 0")
        try require(st == 0, "strip mix/st = \(st), expected 0")
        let phase = try await dbg.state().ptt.state
        try require(phase == .idle, "ptt.state \(phase.rawValue), expected idle")
        return "strip on=0 st=0, ptt idle"
    }

    static func pttRelease(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close() }
        let pid = newPress()
        let openMs = try await open(c, pressId: pid)
        try require(openMs <= 500, "open took \(openMs) ms, limit 500")
        try await expectStrip(dbg, 1, "strip not on while open")
        let m = c.mark(); let t0 = MonotonicClock.nowMs()
        c.send(.pttEnd(PTTEnd(pressId: pid)))
        let idle = await c.waitPTT(since: m, timeoutMs: 1000) { $0.state == .idle }
        c.stopHeartbeats()
        guard let idle else { throw fail("no idle after ptt.end") }
        let closeMs = Int(idle.atMs - t0)
        try require(closeMs <= 300, "idle took \(closeMs) ms, limit 300")
        try require(idle.state.lastCloseReason == .released, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        try await expectStrip(dbg, 0, "strip still on after release")
        return "open in \(openMs) ms, closed in \(closeMs) ms (released)"
    }

    static func pttHeartbeat(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close() }
        let pid = newPress()
        let openMs = try await open(c, pressId: pid)
        await sleepMs(500)
        let m = c.mark(); let t0 = MonotonicClock.nowMs()
        c.stopHeartbeats()
        let idle = await c.waitPTT(since: m, timeoutMs: 3000) { $0.state == .idle }
        guard let idle else { throw fail("still open 3 s after heartbeats stopped") }
        let ms = Int(idle.atMs - t0)
        try require(ms <= 1200, "idle took \(ms) ms after silence, limit 1200")
        try require(idle.state.lastCloseReason == .heartbeatLost, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        try await expectStrip(dbg, 0, "strip still on")
        try require(!c.isClosed, "socket was closed")
        return "open in \(openMs) ms, closed \(ms) ms after last heartbeat (heartbeat_lost)"
    }

    static func pttDisconnect(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let a = try await pttClient(ctx, "Smoke A")
        let b = try await pttClient(ctx, "Smoke B")
        defer { a.close(); b.close() }
        let pid = newPress()
        let openMs = try await open(a, pressId: pid)
        let m = b.mark(); let t0 = MonotonicClock.nowMs()
        a.dropAbruptly()
        let idle = await b.waitPTT(since: m, timeoutMs: 3000) { $0.state == .idle }
        guard let idle else { throw fail("observer never saw idle") }
        let took = Int(idle.atMs - t0)
        try require(took <= 500, "idle \(took) ms after disconnect, limit 500")
        try require(idle.state.lastCloseReason == .disconnected, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        try await expectStrip(dbg, 0, "strip still on")
        return "open in \(openMs) ms, closed \(took) ms after socket loss (disconnected)"
    }

    static func pttMax(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        let maxSec = w.config.pttMaxSec
        let pid = newPress()
        let m = c.mark(); let t0 = MonotonicClock.nowMs()
        let openMs = try await open(c, pressId: pid)
        let idle = await c.waitPTT(since: m, timeoutMs: (maxSec + 4) * 1000) { $0.state == .idle }
        guard let idle else { throw fail("still open \(maxSec + 4) s after begin") }
        let took = Int(idle.atMs - t0)
        try require(abs(took - maxSec * 1000) <= 1500, "closed at \(took) ms, expected about \(maxSec * 1000)")
        try require(idle.state.lastCloseReason == .maxDuration, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        let m2 = c.mark()
        await sleepMs(900)   // heartbeats keep flowing
        let reopened = c.messages(since: m2).contains { if case .pttState(let s) = $0.message { return s.state != .idle }; return false }
        c.stopHeartbeats()
        try require(!reopened, "ptt reopened on further heartbeats")
        try await expectStrip(dbg, 0, "strip on after max duration")
        return "open in \(openMs) ms, closed at \(took) ms (max_duration, cap \(maxSec) s), no reopen"
    }

    static func pttMains(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close(); Task { try? await dbg.x32Set(stripSt, 0) } }

        // 1. routed to mains before begin
        try await dbg.x32Set(stripSt, 1)
        var pid = newPress(); var m = c.mark()
        c.send(.pttBegin(PTTBegin(pressId: pid, targetId: "band")), id: "m1")
        guard let d1 = await c.waitDenied(since: m, pressId: pid, timeoutMs: 3000) else { throw fail("no ptt.denied while strip on mains") }
        try require(d1.reason == .mainsRouted, "denied reason \(d1.reason.rawValue), expected mains_routed")
        try await expectStrip(dbg, 0, "strip opened despite mains routing")
        try await dbg.x32Set(stripSt, 0)
        try await waitIdle(dbg)

        // 2. routed to mains while open
        pid = newPress()
        try await open(c, pressId: pid)
        m = c.mark(); let t0 = MonotonicClock.nowMs()
        try await dbg.x32Set(stripSt, 1)
        let idle = await c.waitPTT(since: m, timeoutMs: 3000) { $0.state == .idle }
        c.stopHeartbeats()
        guard let idle else { throw fail("did not close after strip was routed to mains while open") }
        try require(idle.state.lastCloseReason == .unsafeRouting, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        let closeMs = Int(idle.atMs - t0)
        try await expectStrip(dbg, 0, "strip still on after unsafe routing")
        try await dbg.x32Set(stripSt, 0)
        try await waitIdle(dbg)

        // 3. no mains target
        pid = newPress(); m = c.mark()
        c.send(.pttBegin(PTTBegin(pressId: pid, targetId: "main")), id: "m3")
        guard let d3 = await c.waitDenied(since: m, pressId: pid, timeoutMs: 2000) else { throw fail("no ptt.denied for target main") }
        try require(d3.reason == .invalidTarget, "target main denied as \(d3.reason.rawValue)")
        return "denied mains_routed; closed unsafe_routing in \(closeMs) ms; main -> invalid_target"
    }

    static func pttReadback(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close(); Task { try? await dbg.stuck(false) } }
        try await dbg.stuck(true)
        let pid = newPress(); let m = c.mark(); let t0 = MonotonicClock.nowMs()
        c.send(.pttBegin(PTTBegin(pressId: pid, targetId: "band")), id: "rb")
        guard let d = await c.waitDenied(since: m, pressId: pid, timeoutMs: 4000) else { throw fail("no ptt.denied with stuck console") }
        try require(d.reason == .readbackFailed, "denied reason \(d.reason.rawValue), expected readback_failed")
        let took = ms(since: t0)
        try await dbg.stuck(false)
        try await waitIdle(dbg)
        try await expectStrip(dbg, 0, "strip on after stuck off")
        return "denied readback_failed in \(took) ms, strip stays 0"
    }

    static func pttOffline(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close(); Task { try? await dbg.offline(false) } }
        try await dbg.offline(true)
        let downMs = try await waitMixerLink(dbg, offline: true, timeoutMs: 6000)
        let pid = newPress(); let m = c.mark()
        c.send(.pttBegin(PTTBegin(pressId: pid, targetId: "band")), id: "off")
        guard let d = await c.waitDenied(since: m, pressId: pid, timeoutMs: 3000) else { throw fail("no ptt.denied with console offline") }
        try require(d.reason == .consoleOffline, "denied reason \(d.reason.rawValue), expected console_offline")
        try await dbg.offline(false)
        let upMs = try await waitMixerLink(dbg, offline: false, timeoutMs: 6000)
        try await waitIdle(dbg)
        return "link offline after \(downMs) ms, denied console_offline, back after \(upMs) ms"
    }

    static func pttBusy(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let a = try await pttClient(ctx, "Smoke A")
        let b = try await pttClient(ctx, "Smoke B")
        defer { a.close(); b.close() }
        let pa = newPress()
        let openMs = try await open(a, pressId: pa)
        let ma = a.mark()
        let pb = newPress(); let mb = b.mark()
        b.send(.pttBegin(PTTBegin(pressId: pb, targetId: "pastor")), id: "busy")
        guard let d = await b.waitDenied(since: mb, pressId: pb, timeoutMs: 2000) else { throw fail("B got no ptt.denied") }
        try require(d.reason == .busy, "denied reason \(d.reason.rawValue), expected busy")
        await sleepMs(400)
        let s = try await dbg.state().ptt
        try require(s.state == .open && s.holderClientId == a.clientId && s.pressId == pa, "holder disturbed: \(s.state.rawValue) holder=\(s.holderClientId ?? "nil")")
        let disturbed = a.messages(since: ma).contains { if case .pttState(let p) = $0.message { return p.state != .open }; return false }
        try require(!disturbed, "A saw a non-open ptt.state after B was denied")
        try await expectStrip(dbg, 1, "strip not on for A")
        let m = a.mark()
        a.send(.pttEnd(PTTEnd(pressId: pa)))
        let idle = await a.waitPTT(since: m, timeoutMs: 1000) { $0.state == .idle }
        a.stopHeartbeats()
        try require(idle != nil, "A could not release")
        return "A open in \(openMs) ms, B denied busy, A unaffected"
    }

    static func pttGate(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await pttClient(ctx)
        defer { c.close() }
        let before = try await dbg.talkbackStats()
        let rate = AudioFrame.talkbackSampleRate
        let pcm = Data(count: AudioFrame.payloadBytes(sampleRate: rate, channels: 1))
        for i in 0..<25 {
            c.ws.sendBinary(AudioFrame(kind: .talkback, channels: 1, seq: UInt32(i), sampleRate: rate, pcm: pcm).encoded())
            await sleepMs(20)
        }
        await sleepMs(300)
        let after = try await dbg.talkbackStats()
        try require(after.framesAccepted == before.framesAccepted,
                    "framesAccepted \(before.framesAccepted) -> \(after.framesAccepted) while idle")
        return "25 idle frames, accepted unchanged at \(after.framesAccepted), dropped +\(after.framesDropped - before.framesDropped)"
    }
}
