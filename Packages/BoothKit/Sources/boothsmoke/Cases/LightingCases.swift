// Lighting cases: OSC preset addresses, honest next/previous, dedupe, and the send-only MIDI output.
// Test cues are loaded into the SIM lighting service only (POST /debug/lighting/testcues) and always restored.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let lightingCases: [Case] = [
        ("lx-osc-address", lxOSCAddress), ("lx-prev-next-honest", lxPrevNextHonest), ("lx-dedupe", lxDedupe),
        ("midi-send", midiSend), ("midi-collision", midiCollision), ("midi-no-thru", midiNoThru),
    ]

    struct SentMIDI: Decodable { var kind: String; var channel: Int; var data1: Int; var data2: Int; var atMs: Int64 }

    /// Runs `body` with the sim test cues loaded and empty OSC/MIDI recorders, then restores the configured cues.
    static func withTestCues(_ ctx: Ctx, _ body: (Debug) async throws -> String) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await dbg.lx("POST", "/debug/lighting/testcues?on=1")
        let result: Result<String, Error>
        do { try await dbg.lxReset(); result = .success(try await body(dbg)) } catch { result = .failure(error) }
        try await dbg.lx("POST", "/debug/lighting/testcues?on=0")
        return try result.get()
    }

    static func fire(_ c: SmokeClient, _ cueId: String) async -> Ack? {
        await c.command(.lightingTrigger(LightingTrigger(cueId: cueId)))
    }

    static func expectOK(_ ack: Ack?, _ what: String) throws {
        try require(ack?.ok == true, "\(what): ok=\(ack?.ok.description ?? "no ack") code=\(ack?.code ?? "nil") \(ack?.error ?? "")")
    }

    // MARK: lx-osc-address

    static func lxOSCAddress(_ ctx: Ctx) async throws -> String {
        try await withTestCues(ctx) { dbg in
            let c = try await consoleClient(ctx)
            defer { c.close() }
            let expected = [("lx-preset", "/live/Stage/cue/Blue Wash/activate"), ("lx-preset-default", "/live/Main/cue/Wash/activate"),
                            ("lx-raw", "/raw/test/1"), ("worship", "/live/Main/cue/Worship/activate")]
            for (cue, _) in expected {
                try expectOK(await fire(c, cue), "trigger \(cue)")
                try await dbg.waitOSC(count: expected.firstIndex { $0.0 == cue }! + 1, "after \(cue)")
            }
            await sleepMs(300)
            let got = try await dbg.oscSent()
            try require(got == expected.map(\.1), "addresses \(got)")
            return "preset x2, raw override, default cue -> \(got.count) exact addresses"
        }
    }

    // MARK: lx-prev-next-honest

    static func lxPrevNextHonest(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let c = try await consoleClient(ctx)
        defer { c.close() }
        // Default config: next/previous unset -> refused, nothing sent, state unchanged.
        try await dbg.lxReset()
        let before = try await dbg.state().lighting
        try require(before.nextConfigured == false && before.previousConfigured == false, "default config has next/previous set")
        try expectCode(await c.command(.lightingNext), .unsupported, "next unset")
        try expectCode(await c.command(.lightingPrevious), .unsupported, "previous unset")
        await sleepMs(300)
        let osc = try await dbg.oscSent()
        try require(osc.isEmpty, "unset next/previous sent a packet")
        let after = try await dbg.state().lighting
        try require(after.lastCueId == before.lastCueId && after.lastSentMs == before.lastSentMs && after.lastAction == before.lastAction,
                    "state changed on refused next/previous")

        let detail = try await withTestCues(ctx) { dbg in
            try expectOK(await fire(c, "lx-raw"), "trigger lx-raw")
            for (msg, action, addr) in [(ClientMessage.lightingNext, "next", "/sim/next"), (.lightingPrevious, "previous", "/sim/previous")] {
                let m = c.mark()
                try expectOK(await c.command(msg), action)
                let hit = await c.wait(since: m, timeoutMs: 2000) { if case .lightingState(let l) = $0 { return l.lastAction == action }; return false }
                guard case .lightingState(let l)? = hit?.message else { throw fail("no lighting.state with lastAction=\(action)") }
                try require(l.lastCueId == nil, "\(action): lastCueId=\(l.lastCueId ?? "") (guessed a cue)")
                try require(!l.confirmed, "\(action): confirmed=true")
                try require(l.lastSentBy == c.name, "\(action): lastSentBy=\(l.lastSentBy ?? "nil")")
                try require(l.nextConfigured == true && l.previousConfigured == true, "\(action): configured flags not set")
                let sent = try await dbg.waitOSC(count: action == "next" ? 2 : 3, action)
                try require(sent.last == addr, "\(action): last packet \(sent.last ?? "none")")
            }
            return "set: next+previous sent, lastCueId nil, confirmed false"
        }
        return "unset: refused unsupported x2, nothing sent; \(detail)"
    }

    // MARK: lx-dedupe

    static func lxDedupe(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let a = try await consoleClient(ctx, "Smoke Console A")
        let b = SmokeClient(name: "Smoke B", ctx: ctx)
        defer { a.close(); b.close() }
        _ = try await b.connectPaired(ctx)
        try await dbg.lxReset()
        async let ra = fire(a, "sermon")
        async let rb = fire(b, "sermon")
        let acks = await [ra, rb]
        try require(acks.allSatisfy { $0?.ok == true }, "acks \(acks.map { "\($0?.ok.description ?? "nil")/\($0?.code ?? "-")" })")
        try require(acks.filter { $0?.code == AckCode.deduped.rawValue }.count == 1, "expected exactly one deduped ack: \(acks.map { $0?.code ?? "-" })")
        await sleepMs(500)
        let sent = try await dbg.oscSent()
        try require(sent == ["/live/Main/cue/Sermon/activate"], "packets \(sent)")
        return "two clients, one packet, second ack ok/deduped"
    }

    // MARK: midi-send

    static func midiSend(_ ctx: Ctx) async throws -> String {
        try await withTestCues(ctx) { dbg in
            let c = try await consoleClient(ctx)
            defer { c.close() }
            try expectOK(await fire(c, "lx-midi"), "trigger lx-midi")
            let ev = try await dbg.waitMIDI(count: 2, "lx-midi")
            try require(ev.count == 2, "events \(ev.count)")
            let on = ev[0], off = ev[1]
            try require(on.kind == "noteOn" && on.channel == 16 && on.data1 == 64 && on.data2 == 127, "note-on \(on)")
            try require(off.kind == "noteOff" && off.channel == 16 && off.data1 == 64, "note-off \(off)")
            let gap = off.atMs - on.atMs
            try require((80...300).contains(gap), "note-off gap \(gap) ms")
            await sleepMs(200)
            let osc = try await dbg.oscSent()
            try require(osc.isEmpty, "MIDI cue also sent OSC")
            return "note-on ch16 n64, note-off +\(gap) ms, no OSC"
        }
    }

    // MARK: midi-collision

    static func midiCollision(_ ctx: Ctx) async throws -> String {
        try await withTestCues(ctx) { dbg in
            let c = try await consoleClient(ctx)
            defer { c.close() }
            try expectCode(await fire(c, "lx-midi-resch"), .midiCollision, "reserved channel")
            try expectCode(await fire(c, "lx-midi-resnote"), .midiCollision, "reserved note")
            await sleepMs(300)
            let midi = try await dbg.midiSent()
            try require(midi.isEmpty, "collision sent MIDI")
            let osc = try await dbg.oscSent()
            try require(osc.isEmpty, "collision sent OSC")
            try expectOK(await fire(c, "lx-midi-shared"), "shareWithProPresenter")
            let ev = try await dbg.waitMIDI(count: 2, "shared")
            try require(ev.map(\.kind) == ["noteOn", "noteOff"] && ev.allSatisfy { $0.channel == 1 && $0.data1 == 60 }, "shared events \(ev)")
            return "reserved ch + note refused midi_collision, nothing sent; shared cue sent ch1 n60"
        }
    }

    // MARK: midi-no-thru

    static func midiNoThru(_ ctx: Ctx) async throws -> String {
        try await withTestCues(ctx) { dbg in
            let c = try await consoleClient(ctx)
            defer { c.close() }
            let before = try await dbg.state().lighting
            let m = c.mark()
            try await dbg.lx("POST", "/debug/midi/observe?channel=2&note=61&velocity=100")
            let hit = await c.wait(since: m, timeoutMs: 2000) {
                if case .lightingState(let l) = $0 { return l.observed?.text.contains("ch 2 note 61") == true }; return false
            }
            guard case .lightingState(let l)? = hit?.message else { throw fail("observed not published") }
            await sleepMs(400)
            let midi = try await dbg.midiSent()
            try require(midi.isEmpty, "observed event was forwarded to MIDI out")
            let osc = try await dbg.oscSent()
            try require(osc.isEmpty, "observed event sent OSC")
            let after = try await dbg.state().lighting
            try require(after.lastCueId == before.lastCueId && after.lastSentMs == before.lastSentMs, "observed event fired a cue")
            try require(!l.confirmed, "observed event confirmed a cue")

            // Our own note echoed back within 500 ms is ignored.
            try expectOK(await fire(c, "lx-midi"), "trigger lx-midi")
            try await dbg.lx("POST", "/debug/midi/observe?channel=16&note=64&velocity=127")
            await sleepMs(150)
            let echoed = try await dbg.state().lighting.observed?.text ?? ""
            try require(echoed.contains("ch 2 note 61"), "echo of own note updated observed: \(echoed)")
            let midiAfter = try await dbg.midiSent()
            try require(midiAfter.count == 2, "echo was forwarded")
            return "observed shown, nothing sent, no cue fired, own echo ignored"
        }
    }
}

extension Debug {
    @discardableResult
    func lx(_ method: String, _ path: String) async throws -> Data {
        let (s, d) = try await request(method, path)
        try require(s == 200, "\(method) \(path) status \(s) (sim lighting required)")
        return d
    }

    func lxReset() async throws {
        try await lx("POST", "/debug/lighting/reset")
        try await lx("POST", "/debug/midi/reset")
    }

    func oscSent() async throws -> [String] {
        struct P: Decodable { var address: String }
        struct R: Decodable { var packets: [P] }
        let d = try await lx("GET", "/debug/lighting/sent")
        do { return try JSONDecoder().decode(R.self, from: d).packets.map(\.address) } catch { throw fail("lighting/sent decode \(errorCode(error))") }
    }

    func midiSent() async throws -> [Smoke.SentMIDI] {
        struct R: Decodable { var events: [Smoke.SentMIDI] }
        let d = try await lx("GET", "/debug/midi/sent")
        do { return try JSONDecoder().decode(R.self, from: d).events } catch { throw fail("midi/sent decode \(errorCode(error))") }
    }

    @discardableResult
    func waitOSC(count: Int, _ what: String, timeoutMs: Int = 1500) async throws -> [String] {
        let t0 = MonotonicClock.nowMs()
        while true {
            let s = try await oscSent()
            if s.count >= count { return s }
            if MonotonicClock.nowMs() - t0 > Int64(timeoutMs) { throw fail("\(what): \(s.count) OSC packets, expected \(count)") }
            await sleepMs(20)
        }
    }

    func waitMIDI(count: Int, _ what: String, timeoutMs: Int = 1500) async throws -> [Smoke.SentMIDI] {
        let t0 = MonotonicClock.nowMs()
        while true {
            let s = try await midiSent()
            if s.count >= count { return s }
            if MonotonicClock.nowMs() - t0 > Int64(timeoutMs) { throw fail("\(what): \(s.count) MIDI events, expected \(count)") }
            await sleepMs(20)
        }
    }
}
