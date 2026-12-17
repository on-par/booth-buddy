// Core command-path and lifecycle safety cases. Restart cases run last.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let coreCases: [Case] = [
        ("policy-confirm", policyConfirm), ("policy-role", policyRole), ("policy-stale", policyStale), ("ptt-kill", pttKill),
    ]
    static let coreLastCases: [Case] = [("restart-safe", restartSafe)]

    static func expectCode(_ ack: Ack?, _ code: AckCode, _ what: String) throws {
        guard let ack else { throw fail("\(what): no ack") }
        try require(!ack.ok && ack.code == code.rawValue, "\(what): ok=\(ack.ok) code=\(ack.code ?? "nil"), expected \(code.rawValue)")
    }

    static func expectOK(_ ack: Ack?, _ what: String) throws {
        try require(ack?.ok == true, "\(what): ok=\(ack?.ok.description ?? "no ack") code=\(ack?.code ?? "nil") \(ack?.error ?? "")")
    }

    static func consoleClient(_ ctx: Ctx, _ name: String = "Smoke Console") async throws -> SmokeClient {
        let c = SmokeClient(name: name, ctx: ctx, role: "console")
        do { _ = try await c.connectPaired(ctx) } catch { c.close(); throw error }
        return c
    }

    // MARK: policy-confirm

    static func policyConfirm(_ ctx: Ctx) async throws -> String {
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let w = try unwrap(c.welcome, "no welcome")
        try require(w.capabilities?.contains("router") == true, "welcome.capabilities missing router")
        try require(w.hostId?.isEmpty == false, "welcome.hostId missing")
        let before = try await Debug(ctx: ctx).state().atem.programInput
        let now = c.brainNowMs()
        try expectCode(await c.command(.atemCut(ATEMTransition(atMs: now))), .confirmRequired, "atem.cut without confirm")
        try expectCode(await c.command(.atemAuto(ATEMTransition(confirmed: false, atMs: now))), .confirmRequired, "atem.auto confirmed=false")
        try expectCode(await c.command(.atemStream(ATEMStream(on: false, expectStreaming: true, atMs: now))), .confirmRequired, "atem.stream")
        try expectCode(await c.command(.atemSetProgram(ATEMSetProgram(input: 2, atMs: now))), .confirmRequired, "atem.setProgram")
        // Main LR ships disarmed: refused before any confirm.
        try expectCode(await c.command(.mixerSetStrip(SetStrip(kind: .main, index: 1, muted: true, confirmed: true, atMs: now))),
                       .notArmed, "main mute")
        // Talkback strip is never reachable through the mixer path.
        try expectCode(await c.command(.mixerSetStrip(SetStrip(kind: .ch, index: 32, muted: false))), .lockedTalkback, "strip ch/32")
        try expectCode(await c.command(.mixerSetMute(SetMute(channel: 32, muted: false))), .lockedTalkback, "legacy ch 32")
        let on = try await stripValue(Debug(ctx: ctx))
        try require(on == 0, "talkback strip changed (mix/on = \(on))")
        let after = try await Debug(ctx: ctx).state().atem.programInput
        try require(before == after, "program changed \(before ?? -1) -> \(after ?? -1) without confirm")
        // A confirmed, fresh cut passes the gate (the adapter may still say unsupported).
        let ok = await c.command(.atemCut(ATEMTransition(confirmed: true, atMs: c.brainNowMs())))
        try require(ok != nil && ok?.code != AckCode.confirmRequired.rawValue, "confirmed cut still refused: \(ok?.code ?? "no ack")")
        return "confirm_required x4, main not_armed, strip locked_talkback x2, confirmed cut -> \(ok?.ok == true ? "ok" : ok?.code ?? "?")"
    }

    // MARK: policy-role

    static func policyRole(_ ctx: Ctx) async throws -> String {
        let p = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { p.close() }
        let pw = try await p.connectPaired(ctx)
        try require(pw.permissions?.contains("atem.cut") == false, "producer permissions include atem.cut")
        let now = p.brainNowMs()
        try expectCode(await p.command(.atemCut(ATEMTransition(confirmed: true, atMs: now))), .notPermitted, "producer cut")
        try expectCode(await p.command(.atemMacro(ATEMMacro(index: 0, confirmed: true, atMs: now))), .notPermitted, "producer macro")
        try expectCode(await p.command(.ppTriggerIndex(PPTriggerIndex(index: 0))), .notPermitted, "producer pp.jump")
        try expectCode(await p.command(.mixerSetStrip(SetStrip(kind: .bus, index: 1, muted: true))), .notPermitted, "producer bus mute")
        let kill = await p.command(.pttKill)
        try require(kill?.ok == true, "producer ptt.kill refused: \(kill?.code ?? "no ack")")

        let u = SmokeClient(name: "Smoke Odd", ctx: ctx, role: "lighting-desk")
        defer { u.close() }
        _ = try await u.connectPaired(ctx)
        try expectCode(await u.command(.atemStream(ATEMStream(on: true, expectStreaming: false, confirmed: true, atMs: now))),
                       .notPermitted, "unknown role stream")

        let c = try await consoleClient(ctx)
        defer { c.close() }
        let jump = await c.command(.ppTriggerIndex(PPTriggerIndex(index: 0)))
        try require(jump != nil && jump?.code != AckCode.notPermitted.rawValue, "console pp.jump refused not_permitted")
        try require(c.welcome?.permissions?.contains("atem.stream") == true, "console permissions missing atem.stream")
        return "producer refused x4, ptt.kill ok, unknown role = producer, console allowed"
    }

    // MARK: policy-stale

    static func policyStale(_ ctx: Ctx) async throws -> String {
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let w = try unwrap(c.welcome, "no welcome")
        let old = c.brainNowMs() - 5000
        try expectCode(await c.command(.atemCut(ATEMTransition(confirmed: true, atMs: old))), .staleCommand, "old cut")
        try expectCode(await c.command(.atemCut(ATEMTransition(confirmed: true))), .staleCommand, "cut without atMs")
        try expectCode(await c.command(.atemMacro(ATEMMacro(index: 0, confirmed: true, atMs: c.brainNowMs() + 10_000))),
                       .staleCommand, "future macro")
        // Extreme atMs must be refused, not crash the Brain on overflow.
        try expectCode(await c.command(.atemCut(ATEMTransition(confirmed: true, atMs: Int64.min))), .staleCommand, "atMs Int64.min")
        try expectCode(await c.command(.atemCut(ATEMTransition(confirmed: true, atMs: Int64.max))), .staleCommand, "atMs Int64.max")
        let base = w.snapshot.pco.currentIndex
        try expectCode(await c.command(.pcoAdvance(PCOAdvance(direction: .next, atMs: old))), .staleCommand, "old pco.advance")
        await sleepMs(300)
        let now = try await Debug(ctx: ctx).state().pco.currentIndex
        try require(now == base, "plan moved \(base ?? -1) -> \(now ?? -1) on a stale command")
        // Same id twice = a retry: the second is acked ok/deduped and never runs again.
        let m = c.mark()
        c.send(.pcoAdvance(PCOAdvance(direction: .next)), id: "dup-1")
        c.send(.pcoAdvance(PCOAdvance(direction: .next)), id: "dup-1")
        _ = await c.wait(since: m, timeoutMs: 2000) { msg in
            if case .pcoState(let s) = msg { return s.currentIndex == (base ?? 0) + 1 }; return false
        }
        await sleepMs(400)
        let acks = c.messages(since: m).compactMap { e -> Ack? in if case .ack(let a) = e.message, a.id == "dup-1" { return a }; return nil }
        let moved = try await Debug(ctx: ctx).state().pco.currentIndex
        c.send(.pcoAdvance(PCOAdvance(direction: .previous)))
        try require(acks.count == 2 && acks.contains { $0.code == AckCode.deduped.rawValue && $0.ok }, "retry not deduped: \(acks.map { $0.code ?? "ok" })")
        try require(moved == (base ?? 0) + 1, "retry advanced twice: \(base ?? -1) -> \(moved ?? -1)")
        return "stale x6 refused (incl. Int64.min/max atMs), plan unchanged, retry deduped (one advance)"
    }

    // MARK: ptt-kill

    static func pttKill(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let a = try await pttClient(ctx, "Smoke A")
        let b = try await pttClient(ctx, "Smoke B")
        defer { a.close(); b.close() }
        let pid = newPress()
        let openMs = try await open(a, pressId: pid)
        let m = a.mark(); let t0 = MonotonicClock.nowMs()
        b.send(.pttKill, id: "kill-1")
        let idle = await a.waitPTT(since: m, timeoutMs: 2000) { $0.state == .idle }
        guard let idle else { throw fail("talker never saw idle after ptt.kill") }
        let took = Int(idle.atMs - t0)
        try require(took <= 500, "idle \(took) ms after kill, limit 500")
        try require(idle.state.lastCloseReason == .operatorKill, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        try await expectStrip(dbg, 0, "strip still on after kill")
        let m2 = a.mark()
        await sleepMs(800)   // A keeps heartbeating the old press
        a.stopHeartbeats()
        let reopened = a.messages(since: m2).contains { if case .pttState(let s) = $0.message { return s.state != .idle }; return false }
        try require(!reopened, "talkback reopened on old heartbeats")
        return "open in \(openMs) ms, killed by B in \(took) ms (operator_kill), no reopen"
    }

    // MARK: restart-safe

    static func restartSafe(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let a = try await pttClient(ctx, "Smoke A")
        defer { a.close() }
        let pid = newPress()
        try await open(a, pressId: pid)
        // 1. Apply while talking is refused and leaves talkback alone.
        let (s1, _) = try await dbg.json("POST", "/debug/apply")
        try require(s1 == 409, "apply while open returned \(s1), expected 409")
        try await expectStrip(dbg, 1, "apply refusal disturbed the open strip")
        // 2. Confirmed apply closes talkback first, then restarts.
        let m = a.mark()
        let (s2, _) = try await dbg.json("POST", "/debug/apply?confirm=1")
        try require(s2 == 202, "confirmed apply returned \(s2)")
        let closed = await a.wait(since: m, timeoutMs: 3000) { if case .pttState(let s) = $0 { return s.state != .open }; return false }
        a.stopHeartbeats()
        if case .pttState(let s)? = closed?.message {
            try require(s.lastCloseReason == .operatorKill || s.lastCloseReason == .brainShutdown,
                        "close reason \(s.lastCloseReason?.rawValue ?? "nil")")
        } else if !a.isClosed {
            throw fail("talker saw neither a close nor a disconnect after confirmed apply")
        }
        await sleepMs(300)
        let back1 = try await dbg.waitHealthy(timeoutMs: 15_000)
        try await expectStrip(dbg, 0, "strip on after restart")
        let st = try await stripValue(dbg, stripSt)
        try require(st == 0, "strip on mains after restart")
        // 3. A second restart re-binds every port (listeners were torn down and awaited).
        let (s3, _) = try await dbg.json("POST", "/debug/apply")
        try require(s3 == 202, "idle apply returned \(s3)")
        await sleepMs(300)
        let back2 = try await dbg.waitHealthy(timeoutMs: 15_000)
        let c = SmokeClient(name: "Smoke After", ctx: ctx)
        defer { c.close() }
        let w = try await c.connectPaired(ctx)
        try require(w.snapshot.ptt.state == .idle, "ptt \(w.snapshot.ptt.state.rawValue) after restart")
        try await expectStrip(dbg, 0, "strip on after second restart")
        return "409 while open, confirmed apply closed talkback, back in \(back1) ms and \(back2) ms, strip 0"
    }
}

/// Unwraps or fails the case.
func unwrap<T>(_ value: T?, _ reason: @autoclosure () -> String) throws -> T {
    guard let value else { throw SmokeFailure(reason()) }
    return value
}
