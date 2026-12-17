// Smoke cases owned by one lane. Append to the array; keep each case self-contained and restoring sim state.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let planCases: [Case] = [("pco-controller", pcoController), ("pco-expect", pcoExpect)]

    /// Sim only: who controls PCO Live (other | none | me).
    static func setPCOController(_ dbg: Debug, _ who: String) async throws {
        let (status, _) = try await dbg.json("POST", "/debug/pco/controller?who=\(who)")
        try require(status == 200, "POST /debug/pco/controller who=\(who) status \(status) (sim plan required)")
    }

    /// Waits until /state shows the plan settled (earlier cases fire-and-forget their restore).
    static func settledPCO(_ dbg: Debug) async throws -> PCOState {
        var last = try await dbg.state().pco
        for _ in 0..<10 {
            await sleepMs(150)
            let now = try await dbg.state().pco
            if now == last { return now }
            last = now
        }
        return last
    }

    // MARK: pco-controller

    static func pcoController(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let result: Result<String, Error>
        do { result = .success(try await pcoControllerSteps(dbg, c)) } catch { result = .failure(error) }
        try await setPCOController(dbg, "none")
        return try result.get()
    }

    static func pcoControllerSteps(_ dbg: Debug, _ c: SmokeClient) async throws -> String {
        try await setPCOController(dbg, "other")
        let taken = try await settledPCO(dbg)
        try require(taken.controllerId != nil && taken.controllerIsMe == false, "controller not other: \(taken.controllerId ?? "nil")")

        try expectCode(await c.command(.pcoControl(PCOControl(action: .take))), .confirmRequired, "take without confirm")
        try expectCode(await c.command(.pcoTakeControl), .confirmRequired, "legacy take while other controls")
        let still = try await dbg.state().pco
        try require(still.controllerId == taken.controllerId && still.controllerIsMe == false, "controller changed without confirm")
        try expectCode(await c.command(.pcoAdvance(PCOAdvance(direction: .next, atMs: c.brainNowMs()))),
                       .notController, "advance while other controls")

        let ok = await c.command(.pcoControl(PCOControl(action: .take, confirmed: true)))
        try require(ok?.ok == true, "confirmed take refused: \(ok?.code ?? "no ack")")
        let mine = try await dbg.state().pco
        try require(mine.controllerIsMe == true, "controllerIsMe not true after take")

        let again = await c.command(.pcoTakeControl)
        try require(again?.ok == true, "legacy take while controller refused: \(again?.code ?? "no ack")")
        let kept = try await dbg.state().pco
        try require(kept.controllerIsMe == true, "legacy pco.takeControl released control")

        let rel = await c.command(.pcoControl(PCOControl(action: .release)))
        try require(rel?.ok == true, "release refused: \(rel?.code ?? "no ack")")
        let released = try await dbg.state().pco
        try require(released.controllerIsMe == false && released.controllerId == nil, "still controller after release")
        try expectCode(await c.command(.pcoControl(PCOControl(action: .release))), .notController, "release when not controller")
        return "confirm_required x2 while other controls, advance not_controller, take -> me, legacy take kept, release, release again not_controller"
    }

    // MARK: pco-expect

    static func pcoExpect(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let before = try await settledPCO(dbg)
        let base = try unwrap(before.currentIndex, "no current item")
        let current = try unwrap(before.currentItemId, "no current item id")
        let wrong = before.items.first { $0.id != current }?.id ?? "item-x"

        try expectCode(await c.command(.pcoAdvance(PCOAdvance(direction: .next, expectItemId: wrong, atMs: c.brainNowMs()))),
                       .staleState, "advance with wrong expectItemId")
        let held = try await dbg.state().pco.currentIndex
        try require(held == base, "plan moved \(base) -> \(held ?? -1) on stale_state")

        let ok = await c.command(.pcoAdvance(PCOAdvance(direction: .next, expectItemId: current, atMs: c.brainNowMs())))
        try require(ok?.ok == true, "advance with right expectItemId refused: \(ok?.code ?? "no ack")")
        let moved = try await dbg.state().pco
        try require(moved.currentIndex == base + 1, "plan did not advance: \(base) -> \(moved.currentIndex ?? -1)")

        let back = await c.command(.pcoAdvance(PCOAdvance(direction: .previous, expectItemId: moved.currentItemId, atMs: c.brainNowMs())))
        try require(back?.ok == true, "restore refused: \(back?.code ?? "no ack")")
        return "wrong expect -> stale_state (index \(base) held), right expect -> \(base + 1), restored"
    }
}
