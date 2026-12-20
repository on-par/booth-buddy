// Channel processing (trim, low cut, EQ) and the ProPresenter live slide image.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let processingCases: [Case] = [
        ("processing", processing), ("processing-guard", processingGuard), ("pp-thumbnail", ppThumbnail),
    ]

    private static func waitProcessing(_ dbg: Debug, _ id: String, timeoutMs: Int = 3000,
                                       _ ok: (MixerProcessing) -> Bool) async throws -> MixerProcessing? {
        let t0 = MonotonicClock.nowMs()
        while ms(since: t0) < timeoutMs {
            if let p = try await dbg.state().processing?.first(where: { $0.id == id }), ok(p) { return p }
            await sleepMs(100)
        }
        return nil
    }

    // MARK: processing

    /// Inspect reads a channel's processing; trim / EQ gain / low cut writes land on the console and read back.
    static func processing(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let a = await c.command(.mixerInspect(MixerInspect(strip: "ch/3")))
        try require(a?.ok == true, "mixer.inspect refused: \(a?.code ?? "no ack")")
        let read = try await waitProcessing(dbg, "ch/3") { $0.trim != nil && $0.eqOn != nil && ($0.bands?.count ?? 0) == 4 && $0.hpfFreq != nil }
        let p = try unwrap(read, "ch/3 processing not read after inspect")
        try require(abs((p.trim ?? 99) - 1) < 0.3, "ch/3 trim \(p.trim ?? .nan), sim seeds +1 dB")
        try require(p.hpfOn == true && abs((p.hpfFreq ?? 0) - 100) < 5, "ch/3 low cut \(p.hpfOn ?? false) \(p.hpfFreq ?? 0)")

        let origTrim = try await dbg.x32Get("/ch/03/preamp/trim")
        let t = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 3, control: .trim, value: 6)))
        try require(t?.ok == true, "trim write refused: \(t?.code ?? "no ack") \(t?.error ?? "")")
        let trimN = try await dbg.x32Get("/ch/03/preamp/trim") ?? -1
        try require(abs(trimN - X32Processing.trim.normalized(6)) < 0.005, "console trim \(trimN)")
        let g = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 3, control: .eqGain, band: 2, value: -4.5)))
        try require(g?.ok == true, "eq gain write refused: \(g?.code ?? "no ack")")
        let hp = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 3, control: .hpfFreq, value: 150)))
        try require(hp?.ok == true, "low cut write refused: \(hp?.code ?? "no ack")")
        let after = try await waitProcessing(dbg, "ch/3") {
            abs(($0.trim ?? 0) - 6) < 0.3 && abs(($0.bands?[1].gain ?? 0) + 4.5) < 0.3 && abs(($0.hpfFreq ?? 0) - 150) < 6
        }
        try require(after != nil, "mixer.processing did not show the new trim / gain / low cut")
        // Knob drag: touch values land without an ack wait.
        for v in stride(from: -3.0, through: 3.0, by: 1.5) {
            c.send(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 3, control: .eqGain, band: 3, value: v, touch: true)))
            await sleepMs(30)
        }
        await sleepMs(250)
        let g3 = try await dbg.x32Get("/ch/03/eq/3/g") ?? -1
        try require(abs(g3 - X32Processing.eqGain.normalized(3)) < 0.01, "touch drag ended at \(g3)")
        // Restore
        if let origTrim { try await dbg.x32Set("/ch/03/preamp/trim", origTrim) }
        try await dbg.x32Set("/ch/03/eq/2/g", X32Processing.eqGain.normalized(-3.5))
        try await dbg.x32Set("/ch/03/eq/3/g", X32Processing.eqGain.normalized(2.5))
        try await dbg.x32Set("/ch/03/preamp/hpf", X32Processing.hpf.normalized(100))
        _ = await c.command(.mixerInspect(MixerInspect(strip: nil)))
        return "inspect read trim/low cut/4 bands; trim, gain, low cut written + read back; drag lands"
    }

    // MARK: processing-guard

    /// Producers may look but not write; the talkback strip, buses and aux low cut are refused.
    static func processingGuard(_ ctx: Ctx) async throws -> String {
        let p = try await pttClient(ctx, "Smoke Producer")
        defer { p.close() }
        let look = await p.command(.mixerInspect(MixerInspect(strip: "ch/5")))
        try require(look?.ok == true, "producer inspect refused")
        let w = await p.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 5, control: .trim, value: 3)))
        try require(w?.code == AckCode.notPermitted.rawValue, "producer trim write: \(w?.code ?? "no ack")")
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let tb = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 32, control: .eqGain, band: 1, value: 6)))
        try require(tb?.code == AckCode.lockedTalkback.rawValue, "talkback strip EQ: \(tb?.code ?? "no ack")")
        let bus = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .bus, index: 1, control: .trim, value: 3)))
        try require(bus?.ok == false, "bus trim accepted")
        let aux = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .auxin, index: 2, control: .hpfOn, value: 1)))
        try require(aux?.ok == false, "aux low cut accepted")
        let band = await c.command(.mixerSetProcessing(MixerSetProcessing(kind: .ch, index: 5, control: .eqGain, band: 5, value: 1)))
        try require(band?.ok == false, "band 5 accepted")
        return "producer view-only, talkback locked, bus / aux low cut / band 5 refused"
    }

    // MARK: pp-thumbnail

    static func ppThumbnail(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let t0 = MonotonicClock.nowMs()
        var thumb: PPThumbnail?
        while ms(since: t0) < 4000 {
            thumb = try await dbg.state().ppThumbnail
            if thumb?.imageData != nil { break }
            await sleepMs(150)
        }
        let t = try unwrap(thumb, "no pp.thumbnail in the snapshot")
        let d = try unwrap(t.imageData, "thumbnail has no image")
        try require(d.prefix(2) == Data([0xFF, 0xD8]), "thumbnail is not a JPEG")
        let c = try await consoleClient(ctx, "Smoke Slides")
        defer { c.close() }
        let m = c.mark()
        let n = await c.command(.ppTrigger(PPTrigger(action: .next)))
        try require(n?.ok == true, "next refused")
        let got = await c.wait(since: m, timeoutMs: 3000) {
            if case .ppThumbnail(let x) = $0 { return x.slideIndex != t.slideIndex && x.imageData != nil }; return false
        }
        try require(got != nil, "no new thumbnail after next slide")
        _ = await c.command(.ppTrigger(PPTrigger(action: .previous)))
        return "\(d.count) byte JPEG for slide \((t.slideIndex ?? 0) + 1), new image on next"
    }
}
