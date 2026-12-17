// Switcher (ATEM simulator) cases. Each case starts from and restores the simulator's initial state.
import Foundation
import BoothProtocol
import BoothSupport

extension Debug {
    func atemReset() async throws {
        let (s, _) = try await json("POST", "/debug/atem/reset")
        try require(s == 200, "POST /debug/atem/reset status \(s)")
    }

    func atemDisarm(_ on: Bool) async throws {
        let (s, _) = try await json("POST", "/debug/atem/disarm?on=\(on ? 1 : 0)")
        try require(s == 200, "POST /debug/atem/disarm status \(s)")
    }

    func atem() async throws -> ATEMState { try await state().atem }
}

extension Smoke {
    static let switcherCases: [Case] = [
        ("atem-preview", atemPreview), ("atem-cut-confirm", atemCutConfirm), ("atem-cut-stale", atemCutStale),
        ("atem-macro", atemMacro), ("atem-stream-guard", atemStreamGuard), ("atem-disarmed", atemDisarmed),
    ]

    static func expectOK(_ ack: Ack?, _ what: String) throws {
        try require(ack?.ok == true, "\(what): \(ack?.code ?? "no ack") \(ack?.error ?? "")")
    }

    /// Reset + console client. Waits out the router's 300 ms same-command dedupe window from the previous case.
    static func atemSetup(_ ctx: Ctx) async throws -> (Debug, SmokeClient, ATEMState) {
        let dbg = Debug(ctx: ctx)
        try await dbg.atemReset()
        await sleepMs(350)
        let c = try await consoleClient(ctx)
        return (dbg, c, try await dbg.atem())
    }

    static func cut(_ c: SmokeClient, program: Int?, preview: Int?, confirmed: Bool? = true) async -> Ack? {
        await c.command(.atemCut(ATEMTransition(expectProgram: program, expectPreview: preview, confirmed: confirmed,
                                                atMs: c.brainNowMs())))
    }

    static func expectTally(_ dbg: Debug, _ program: Int?, _ preview: Int?, _ what: String) async throws {
        let a = try await dbg.atem()
        try require(a.programInput == program && a.previewInput == preview,
                    "\(what): pgm/pvw \(a.programInput ?? -1)/\(a.previewInput ?? -1), expected \(program ?? -1)/\(preview ?? -1)")
    }

    // MARK: atem-preview

    static func atemPreview(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        let k = try unwrap(a0.inputs.map(\.id).first { $0 != a0.programInput && $0 != a0.previewInput }, "no spare input")
        try expectOK(await c.command(.atemSetPreview(ATEMSetPreview(input: k))), "setPreview \(k)")
        try await expectTally(dbg, a0.programInput, k, "after setPreview")
        try await dbg.atemReset()
        return "preview \(a0.previewInput ?? -1) -> \(k), program untouched"
    }

    // MARK: atem-cut-confirm

    static func atemCutConfirm(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        try require(a0.controlArmed == true, "sim controlArmed \(String(describing: a0.controlArmed))")
        try expectCode(await cut(c, program: a0.programInput, preview: a0.previewInput, confirmed: nil), .confirmRequired, "cut unconfirmed")
        await sleepMs(200)
        try await expectTally(dbg, a0.programInput, a0.previewInput, "after unconfirmed cut")
        try expectOK(await cut(c, program: a0.programInput, preview: a0.previewInput), "confirmed cut")
        try await expectTally(dbg, a0.previewInput, a0.programInput, "after confirmed cut")
        try await dbg.atemReset()
        return "unconfirmed -> confirm_required (unchanged), confirmed -> pgm \(a0.previewInput ?? -1) pvw \(a0.programInput ?? -1)"
    }

    // MARK: atem-cut-stale

    static func atemCutStale(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        let wrong = (a0.programInput ?? 0) + 10
        try expectCode(await cut(c, program: wrong, preview: a0.previewInput), .staleState, "cut wrong expectProgram")
        try await expectTally(dbg, a0.programInput, a0.previewInput, "after stale cut")
        try await dbg.atemReset()
        return "expectProgram \(wrong) vs \(a0.programInput ?? -1) -> stale_state, unchanged"
    }

    // MARK: atem-macro

    static func atemMacro(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        let macro = try unwrap(a0.macros?.first, "no macros listed")
        try require(macro.running != true, "macro \(macro.name) running before run")
        try expectCode(await c.command(.atemMacro(ATEMMacro(index: macro.index, atMs: c.brainNowMs()))), .confirmRequired, "macro unconfirmed")
        let m = c.mark()
        try expectOK(await c.command(.atemMacro(ATEMMacro(index: macro.index, confirmed: true, atMs: c.brainNowMs()))), "macro run")
        let seen = await c.wait(since: m, timeoutMs: 2000) { msg in
            if case .atemState(let s) = msg { return s.macros?.first { $0.index == macro.index }?.running == true }
            return false
        }
        try require(seen != nil, "macro \(macro.name) never reported running")
        let t0 = MonotonicClock.nowMs()
        while try await dbg.atem().macros?.first(where: { $0.index == macro.index })?.running == true {
            try require(ms(since: t0) < 5000, "macro \(macro.name) still running after 5 s")
            await sleepMs(100)
        }
        let took = ms(since: t0)
        try await dbg.atemReset()
        return "\"\(macro.name)\" listed, running seen, done \(took) ms later"
    }

    // MARK: atem-stream-guard

    static func atemStreamGuard(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        try require(a0.streaming, "sim not streaming at start")
        func stream(_ on: Bool, expect: Bool) async -> Ack? {
            await c.command(.atemStream(ATEMStream(on: on, expectStreaming: expect, confirmed: true, atMs: c.brainNowMs())))
        }
        try expectCode(await stream(false, expect: false), .staleState, "stop with wrong expectStreaming")
        let still = try await dbg.atem().streaming
        try require(still, "streaming stopped on a stale command")
        await sleepMs(350)   // same dedupe key as the next command
        try expectOK(await stream(false, expect: true), "stop")
        let stopped = try await dbg.atem()
        try require(!stopped.streaming && stopped.streamState == "idle", "after confirmed stop streaming=\(stopped.streaming)")
        try expectOK(await stream(true, expect: false), "start")
        let a1 = try await dbg.atem()
        try require(a1.streaming && (a1.streamDurationSec ?? 99) < 5, "after start streaming=\(a1.streaming) dur=\(a1.streamDurationSec ?? -1)")
        try await dbg.atemReset()
        return "stale stop refused, stop -> idle, start -> streaming \(a1.streamDurationSec ?? -1) s"
    }

    // MARK: atem-disarmed

    static func atemDisarmed(_ ctx: Ctx) async throws -> String {
        let (dbg, c, a0) = try await atemSetup(ctx)
        defer { c.close() }
        try await dbg.atemDisarm(true)
        let armed = try await dbg.atem().controlArmed
        try require(armed == false, "controlArmed \(String(describing: armed)) while pretending disarmed")
        let ack = await cut(c, program: a0.programInput, preview: a0.previewInput)
        try await dbg.atemDisarm(false)
        try expectCode(ack, .notArmed, "cut while disarmed")
        try await expectTally(dbg, a0.programInput, a0.previewInput, "after disarmed cut")
        try await dbg.atemReset()
        return "controlArmed=false, confirmed fresh cut -> not_armed, unchanged"
    }
}
