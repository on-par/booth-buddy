// Smoke cases owned by one lane. Append to the array; keep each case self-contained and restoring sim state.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let presentationCases: [Case] = [("pp-slides", ppSlides), ("pp-jump", ppJump), ("pp-timers", ppTimers)]

    static func waitPP(_ c: SmokeClient, since m: Int, timeoutMs: Int = 3000, _ pred: @escaping (PPState) -> Bool) async -> PPState? {
        guard let e = await c.wait(since: m, timeoutMs: timeoutMs, { if case .ppState(let p) = $0 { return pred(p) }; return false }),
              case .ppState(let p) = e.message else { return nil }
        return p
    }

    // MARK: pp-slides

    static func ppSlides(_ ctx: Ctx) async throws -> String {
        let c = SmokeClient(name: "Smoke A", ctx: ctx)
        defer { c.close() }
        let pp = try await c.connectPaired(ctx).snapshot.pp
        let uuid = try unwrap(pp.presentationUUID, "welcome pp.presentationUUID missing")
        let slides = try unwrap(pp.slides, "welcome pp.slides missing")
        try require(!uuid.isEmpty, "presentationUUID empty")
        try require(slides.count >= 5, "only \(slides.count) slides")
        try require(slides.allSatisfy { !$0.text.isEmpty }, "a slide has no text")
        try require(slides.map(\.index) == Array(0..<slides.count), "slide indexes not 0..<\(slides.count)")
        try require(pp.slideCount == slides.count, "slideCount \(pp.slideCount ?? -1) != \(slides.count)")
        try require(!(pp.current?.text ?? "").isEmpty && pp.slideIndex != nil, "legacy current/slideIndex missing")
        let groups = Set(slides.compactMap(\.group)).count
        return "\(slides.count) slides in \(groups) groups, uuid \(uuid)"
    }

    // MARK: pp-jump

    static func ppJump(_ ctx: Ctx) async throws -> String {
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let pp = try unwrap(c.welcome?.snapshot.pp, "no welcome")
        let uuid = try unwrap(pp.presentationUUID, "no presentationUUID")
        let count = try unwrap(pp.slides?.count, "no slides")
        let orig = try unwrap(pp.slideIndex, "no slideIndex")
        let k = (orig + 2) % count

        try expectCode(await c.command(.ppTriggerIndex(PPTriggerIndex(index: k, presentationUUID: "WRONG-UUID"))),
                       .staleState, "jump with wrong presentationUUID")
        let out = await c.command(.ppTriggerIndex(PPTriggerIndex(index: count, presentationUUID: uuid)))
        try require(out != nil && out?.ok == false, "out-of-range jump not refused")
        let still = try await Debug(ctx: ctx).state().pp.slideIndex
        try require(still == orig, "refused jumps moved the slide \(orig) -> \(still ?? -1)")

        await sleepMs(350) // past the 300 ms dedupe window for this index
        let m = c.mark()
        let ack = await c.command(.ppTriggerIndex(PPTriggerIndex(index: k, presentationUUID: uuid)))
        try require(ack?.ok == true, "jump to \(k) refused: \(ack?.code ?? ack?.error ?? "no ack")")
        let hit = await waitPP(c, since: m) { $0.slideIndex == k }
        try require(hit != nil, "pp.state slideIndex did not reach \(k)")

        let back = await c.command(.ppTriggerIndex(PPTriggerIndex(index: orig, presentationUUID: uuid)))
        try require(back?.ok == true, "restore to \(orig) refused: \(back?.code ?? "no ack")")
        return "jump \(orig) -> \(k) -> \(orig), wrong uuid stale_state, out-of-range refused"
    }

    // MARK: pp-timers

    static func ppTimers(_ ctx: Ctx) async throws -> String {
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let list = try unwrap(c.welcome?.snapshot.pp.timers, "welcome pp.timers missing")
        try require(list.count >= 2, "only \(list.count) timers")
        let t = try unwrap(list.first { $0.remainingSec != nil } ?? list.first, "no timer")
        let wasRunning = ppRunning(t.state)

        let unknown = await c.command(.ppTimer(PPTimer(timerId: "no-such-timer", op: .start)))
        try require(unknown != nil && unknown?.ok == false, "unknown timer not refused")

        var m = c.mark()
        let start = await c.command(.ppTimer(PPTimer(timerId: t.id, op: .start)))
        try require(start?.ok == true, "start refused: \(start?.code ?? start?.error ?? "no ack")")
        let first = await waitPP(c, since: m) { $0.timers?.first { $0.id == t.id }.map { ppRunning($0.state) } == true }
        let shown = try unwrap(first?.timers?.first { $0.id == t.id }?.display, "timer never running")
        m = c.mark()
        let ticked = await waitPP(c, since: m, timeoutMs: 2200) { $0.timers?.first { $0.id == t.id }.map { $0.display != shown } == true }
        try require(ticked != nil, "running display stuck at \(shown)")
        let running = try await Debug(ctx: ctx).state().pp.timers?.filter { ppRunning($0.state) }.count ?? 0

        let stop = await c.command(.ppTimer(PPTimer(timerId: t.id, op: .stop)))
        try require(stop?.ok == true, "stop refused: \(stop?.code ?? "no ack")")
        let stopped = try await Debug(ctx: ctx).state().pp.timers?.first { $0.id == t.id }
        try require(stopped.map { !ppRunning($0.state) } == true, "timer still running after stop")

        let reset = await c.command(.ppTimer(PPTimer(timerId: t.id, op: .reset)))
        try require(reset?.ok == true, "reset refused: \(reset?.code ?? "no ack")")
        // The service reads timers back before it acks, so the snapshot already holds the reset value.
        let resetDisplay = try await Debug(ctx: ctx).state().pp.timers?.first { $0.id == t.id }?.display
        try require(resetDisplay != stopped?.display, "reset left display at \(stopped?.display ?? "?")")

        if wasRunning { _ = await c.command(.ppTimer(PPTimer(timerId: t.id, op: .start))) }
        return "\(list.count) timers; \(t.name) \(shown) -> ticking (\(running) running) -> stop \(stopped?.display ?? "?") -> reset \(resetDisplay ?? "?")"
    }

    static func ppRunning(_ state: String) -> Bool { state == "running" || state == "overrunning" }
}
