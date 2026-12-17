// Smoke cases owned by one lane. Append to the array; keep each case self-contained and restoring sim state.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let mixerCases: [Case] = [
        ("strips", strips), ("levels", levels), ("strip-fader-touch", stripFaderTouch),
        ("mixer-guard-strip", mixerGuardStrip), ("mixer-guard-surface", mixerGuardSurface),
        ("ptt-under-load", pttUnderLoad),
    ]

    static let stripFader = "/ch/32/mix/fader"

    // MARK: strips

    static func strips(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let want: [StripKind: Int] = [.ch: 32, .auxin: 8, .bus: 16, .dca: 8, .main: 1, .mutegroup: 6]
        var list: [MixerStrip] = []
        let t0 = MonotonicClock.nowMs()
        while ms(since: t0) < 5000 {
            list = try await dbg.state().strips ?? []
            // Synced when names the console holds (not the defaults) have arrived.
            if list.first(where: { $0.kind == .bus && $0.index == 1 })?.name == "Drums IEM",
               list.first(where: { $0.kind == .dca && $0.index == 1 })?.name == "Band",
               list.first(where: { $0.kind == .auxin && $0.index == 1 })?.name == "Playback L/R" { break }
            await sleepMs(200)
        }
        for (kind, n) in want {
            let idx = list.filter { $0.kind == kind }.map(\.index).sorted()
            try require(idx == Array(1...n), "\(kind.rawValue): indices \(idx), expected 1...\(n)")
        }
        try require(list.first { $0.kind == .bus && $0.index == 1 }?.name == "Drums IEM", "bus names not synced from the console")
        let tb = try unwrap(list.first { $0.kind == .ch && $0.index == 32 }, "talkback strip ch/32 missing")
        try require(tb.locked == true, "talkback strip not locked")
        try require(tb.muted, "talkback strip shows unmuted")
        let main = try unwrap(list.first { $0.kind == .main }, "main missing")
        try require(main.locked == true, "main not locked while disarmed")
        let lockedOthers = list.filter { $0.locked == true && $0.id != tb.id && $0.kind != .main }.map(\.id)
        try require(lockedOthers.isEmpty, "unexpected locked strips \(lockedOthers)")
        let dev = try await dbg.state().devices?.first { $0.id == "mixer" }
        try require(dev?.state == .ok && dev?.mode == .sim, "mixer device \(dev?.state.rawValue ?? "missing") \(dev?.detail ?? "")")
        let c = try await pttClient(ctx)
        defer { c.close() }
        try require((c.welcome?.snapshot.strips?.count ?? 0) == list.count, "welcome strips \(c.welcome?.snapshot.strips?.count ?? 0)")
        return "\(list.count) strips (ch 32, aux 8, bus 16, dca 8, main, mute 6), talkback + disarmed main locked"
    }

    // MARK: levels

    static func levels(_ ctx: Ctx) async throws -> String {
        let c = try await pttClient(ctx)
        defer { c.close() }
        func levelMessages(_ since: Int) -> [MixerLevels] {
            c.messages(since: since).compactMap { if case .mixerLevels(let l) = $0.message { return l }; return nil }
        }
        let m0 = c.mark()
        await sleepMs(400)
        try require(levelMessages(m0).isEmpty, "levels arrived without a subscription")
        let sub = await c.command(.mixerSubscribe(MixerSubscribe(levels: true)))
        try require(sub?.ok == true, "mixer.subscribe refused: \(sub?.code ?? "no ack")")
        let m = c.mark()
        await sleepMs(2000)
        let got = levelMessages(m)
        let full = got.filter { $0.ch.count == 32 && $0.bus.count == 16 && $0.main.count == 2 }
        try require(got.count >= 10, "\(got.count) mixer.levels in 2 s, need 10")
        try require(full.count >= 10, "\(full.count) of \(got.count) levels carry ch 32 / bus 16 / main 2")
        try require(full.contains { ($0.main.max() ?? 0) > 0 }, "main levels all zero")
        let un = await c.command(.mixerSubscribe(MixerSubscribe(levels: false)))
        try require(un?.ok == true, "unsubscribe refused: \(un?.code ?? "no ack")")
        await sleepMs(300)
        let m2 = c.mark()
        await sleepMs(700)
        let after = levelMessages(m2).count
        try require(after == 0, "\(after) levels after unsubscribe")
        return "\(got.count) levels in 2 s (bus 16, main 2), none after unsubscribe"
    }

    // MARK: strip-fader-touch

    static func stripFaderTouch(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let c = try await consoleClient(ctx)
        defer { c.close() }
        let addr = "/ch/02/mix/fader"
        let before = try await dbg.x32Get(addr) ?? 0.7
        try await dbg.resetSetLog()
        let t0 = MonotonicClock.nowMs()
        for i in 0..<40 {
            c.send(.mixerSetStrip(SetStrip(kind: .ch, index: 2, fader: 0.2 + 0.01 * Double(i), touch: true)))
            await sleepMs(25)
        }
        let span = ms(since: t0)
        let final = 0.55
        let ack = await c.command(.mixerSetStrip(SetStrip(kind: .ch, index: 2, fader: final, touch: false)))
        let (count, gaps) = try await dbg.setLog(addr)
        let v = try await dbg.x32Get(addr)
        _ = await c.command(.mixerSetStrip(SetStrip(kind: .ch, index: 2, fader: before)))
        try require(ack?.ok == true, "release refused: \(ack?.code ?? ack?.error ?? "no ack")")
        try require(v.map { abs($0 - final) < 0.01 } == true, "console fader \(v.map { String($0) } ?? "nil"), expected \(final)")
        let touchGaps = gaps.dropLast()   // the last set is the release, sent at once
        let maxSends = span / 50 + 3
        try require(count >= 5, "only \(count) sets reached the console during the drag")
        try require(count <= maxSends, "\(count) sets in \(span) ms, pacing allows \(maxSends)")
        try require((touchGaps.min() ?? 50) >= 40, "touch sets \(touchGaps.min() ?? 0) ms apart, limit 50 ms")
        return "40 moves in \(span) ms -> \(count) sets, min gap \(touchGaps.min() ?? 0) ms, release \(final) read back"
    }

    // MARK: mixer-guard-strip

    static func mixerGuardStrip(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await consoleClient(ctx)
        let p = try await pttClient(ctx)
        defer { c.close(); p.close() }
        let faderBefore = try await stripValue(dbg, stripFader)
        let now = c.brainNowMs()
        let attempts: [(String, ClientMessage)] = [
            ("setStrip unmute", .mixerSetStrip(SetStrip(kind: .ch, index: 32, muted: false))),
            ("setStrip fader", .mixerSetStrip(SetStrip(kind: .ch, index: 32, fader: 0.9))),
            ("setStrip touch", .mixerSetStrip(SetStrip(kind: .ch, index: 32, fader: 0.9, touch: true))),
            ("setStrip release", .mixerSetStrip(SetStrip(kind: .ch, index: 32, fader: 0.9, touch: false))),
            ("setStrip confirmed", .mixerSetStrip(SetStrip(kind: .ch, index: 32, muted: false, confirmed: true, atMs: now))),
            ("legacy setMute", .mixerSetMute(SetMute(channel: 32, muted: false))),
            ("legacy setFader", .mixerSetFader(SetFader(channel: 32, fader: 0.9))),
        ]
        for (what, m) in attempts {
            try expectCode(await c.command(m), .lockedTalkback, "console \(what)")
            try expectCode(await p.command(m), .lockedTalkback, "producer \(what)")
        }
        // auxin/32 does not exist: refused, never mapped onto the strip.
        let aux = await c.command(.mixerSetStrip(SetStrip(kind: .auxin, index: 32, muted: false)))
        try require(aux != nil && aux?.ok == false, "auxin/32 accepted")

        // Every spelling of the strip address, for a ch strip and an auxin strip, is denied by the write policy.
        let chForms = ["/ch/32/mix/on", "/ch/32/mix/fader", "/ch/032/mix/on", "//ch/32/mix/on", "/CH/32/mix/on",
                       "/ch/32/mix/01/on", "/ch/32/mix/st", "/ch/32/mix/mono", "/ch/32/config/name", "/ch/32/grp/dca", "/ch/32"]
        let auxForms = ["/auxin/07/mix/on", "/auxin/7/mix/on", "/auxin/007/mix/fader", "/auxin/07/mix/03/on",
                        "/auxin/07/mix/st", "/auxin/7"]
        var denied = 0
        for (strip, forms) in [(nil as String?, chForms), ("ch/32", chForms), ("auxin/07", auxForms), ("auxin/7", auxForms)] {
            let r = try await dbg.policy(forms, strip: strip)
            for a in forms {
                try require(r[a] == "deny:talkback", "strip \(strip ?? "default") address \(a): \(r[a] ?? "missing")")
                denied += 1
            }
        }
        // Not over-broad: with an auxin strip the ch surface stays writable.
        let other = try await dbg.policy(["/ch/32/mix/on", "/auxin/06/mix/on"], strip: "auxin/07")
        try require(other["/ch/32/mix/on"] == "allow" && other["/auxin/06/mix/on"] == "allow", "auxin strip policy over-broad: \(other)")

        await sleepMs(200)
        try await expectStrip(dbg, 0, "talkback strip changed")
        let faderAfter = try await stripValue(dbg, stripFader)
        try require(faderAfter == faderBefore, "talkback fader \(faderBefore) -> \(faderAfter)")
        return "\(attempts.count * 2) commands locked_talkback, auxin/32 refused, \(denied) address spellings denied, strip on=0"
    }

    // MARK: mixer-guard-surface

    static func mixerGuardSurface(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        let forbidden = [
            "/ch/01/mix/01/on", "/ch/01/mix/01/level", "/ch/01/mix/st", "/ch/01/mix/mono", "/bus/01/mix/st", "/bus/01/mix/mono",
            "/auxin/01/mix/st", "/main/st/mix/on", "/main/st/mix/fader", "/main/m/mix/on", "/config/talk/enable",
            "/config/talk/A/destmap", "/-action/goscene", "/-action/gosnippet", "/-action/gocue", "/-stat/solosw/01",
            "/-snap/load", "/load", "/config/routing/IN/1-8", "/config/userrout/out/01", "/outputs/main/01/src",
            "/headamp/000/gain", "/headamp/000/phantom", "/ch/01/config/name", "/ch/01/mix/pan", "/ch/01/preamp/trim",
            "/ch/01/grp/dca", "/ch/33/mix/on", "/ch/00/mix/on", "/ch/1/mix/on", "/auxin/09/mix/on", "/bus/17/mix/fader",
            "/dca/9/on", "/dca/0/fader", "/config/mute/7", "/mtx/01/mix/on", "/fx/1/par/01",
        ]
        let allowed = ["/ch/01/mix/on", "/ch/31/mix/fader", "/auxin/08/mix/on", "/bus/16/mix/fader", "/dca/8/on",
                       "/dca/1/fader", "/config/mute/6"]
        let r = try await dbg.policy(forbidden + allowed)
        for a in forbidden { try require(r[a]?.hasPrefix("deny") == true, "\(a): \(r[a] ?? "missing"), expected deny") }
        for a in allowed { try require(r[a] == "allow", "\(a): \(r[a] ?? "missing"), expected allow") }
        let armed = try await dbg.policy(["/main/st/mix/on", "/main/st/mix/fader", "/main/st/mix/st", "/main/m/mix/on"],
                                         strip: nil, allowMain: true)
        try require(armed["/main/st/mix/on"] == "allow" && armed["/main/st/mix/fader"] == "allow", "armed main not allowed: \(armed)")
        try require(armed["/main/st/mix/st"]?.hasPrefix("deny") == true && armed["/main/m/mix/on"]?.hasPrefix("deny") == true,
                    "armed policy over-broad: \(armed)")

        let c = try await consoleClient(ctx)
        defer { c.close() }
        let outOfRange: [SetStrip] = [
            SetStrip(kind: .ch, index: 33, muted: true), SetStrip(kind: .ch, index: 0, muted: true),
            SetStrip(kind: .auxin, index: 9, muted: true), SetStrip(kind: .bus, index: 17, fader: 0.5),
            SetStrip(kind: .bus, index: 0, muted: true), SetStrip(kind: .dca, index: 9, muted: true),
            SetStrip(kind: .dca, index: 0, fader: 0.5), SetStrip(kind: .mutegroup, index: 7, muted: true),
            SetStrip(kind: .mutegroup, index: 1, fader: 0.5), SetStrip(kind: .ch, index: 40, fader: 0.5, touch: true),
        ]
        for s in outOfRange {
            let a = await c.command(.mixerSetStrip(s))
            try require(a != nil && a?.ok == false, "\(s.kind.rawValue)/\(s.index) accepted")
        }
        let mainOn = try await dbg.x32Get("/main/st/mix/on"), mainFader = try await dbg.x32Get("/main/st/mix/fader")
        let now = c.brainNowMs()
        try expectCode(await c.command(.mixerSetStrip(SetStrip(kind: .main, index: 1, muted: true, confirmed: true, atMs: now))),
                       .notArmed, "main mute")
        try expectCode(await c.command(.mixerSetStrip(SetStrip(kind: .main, index: 1, fader: 0.1, touch: true, confirmed: true, atMs: now))),
                       .notArmed, "main fader touch")
        await sleepMs(200)
        let mainOn2 = try await dbg.x32Get("/main/st/mix/on"), mainFader2 = try await dbg.x32Get("/main/st/mix/fader")
        try require(mainOn == mainOn2 && mainFader == mainFader2, "main changed while disarmed")
        return "\(forbidden.count) addresses denied, \(allowed.count) allowed, \(outOfRange.count) out of range refused, main not_armed"
    }

    // MARK: ptt-under-load

    static func pttUnderLoad(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let hammer = try await consoleClient(ctx, "Smoke Hammer")
        let c = try await pttClient(ctx)
        defer { hammer.close(); c.close() }
        let faderBefore = try await dbg.x32Get("/ch/02/mix/fader") ?? 0.7
        let muteBefore = try await dbg.x32Get("/ch/04/mix/on") ?? 0

        final class Counter: @unchecked Sendable { var sent = 0; var resyncs = 0; var errors = 0 }
        let n = Counter()
        let load = Task {
            var i = 0
            while !Task.isCancelled {
                let v = 0.3 + 0.4 * abs(sin(Double(i) * 0.2))
                hammer.send(.mixerSetStrip(SetStrip(kind: .ch, index: 2, fader: v, touch: true)))
                if i % 5 == 0 { hammer.send(.mixerSetStrip(SetStrip(kind: .ch, index: 4, muted: i % 10 == 0)), id: "hm-\(i)") }
                n.sent += 1
                i += 1
                await sleepMs(10)
            }
        }
        let sync = Task {
            while !Task.isCancelled {
                do { try await dbg.resync(); n.resyncs += 1 } catch { n.errors += 1 }
                await sleepMs(300)
            }
        }
        defer { load.cancel(); sync.cancel() }
        await sleepMs(300)

        // Same thresholds as ptt-release and ptt-heartbeat.
        let pid = newPress()
        let openMs = try await open(c, pressId: pid)
        try require(openMs <= 500, "open took \(openMs) ms under load, limit 500")
        try await expectStrip(dbg, 1, "strip not on while open")
        var m = c.mark(); var t0 = MonotonicClock.nowMs()
        c.send(.pttEnd(PTTEnd(pressId: pid)))
        let idle = await c.waitPTT(since: m, timeoutMs: 1000) { $0.state == .idle }
        c.stopHeartbeats()
        guard let idle else { throw fail("no idle after ptt.end under load") }
        let closeMs = Int(idle.atMs - t0)
        try require(closeMs <= 300, "idle took \(closeMs) ms under load, limit 300")
        try require(idle.state.lastCloseReason == .released, "reason \(idle.state.lastCloseReason?.rawValue ?? "nil")")
        try await expectStrip(dbg, 0, "strip still on after release under load")

        let pid2 = newPress()
        let open2 = try await open(c, pressId: pid2)
        try require(open2 <= 500, "second open took \(open2) ms under load, limit 500")
        await sleepMs(500)
        m = c.mark(); t0 = MonotonicClock.nowMs()
        c.stopHeartbeats()
        let lost = await c.waitPTT(since: m, timeoutMs: 3000) { $0.state == .idle }
        guard let lost else { throw fail("still open 3 s after heartbeats stopped under load") }
        let lostMs = Int(lost.atMs - t0)
        try require(lostMs <= 1200, "idle took \(lostMs) ms after silence under load, limit 1200")
        try require(lost.state.lastCloseReason == .heartbeatLost, "reason \(lost.state.lastCloseReason?.rawValue ?? "nil")")

        load.cancel(); sync.cancel()
        await sleepMs(200)
        _ = await hammer.command(.mixerSetStrip(SetStrip(kind: .ch, index: 2, fader: faderBefore)))
        _ = await hammer.command(.mixerSetStrip(SetStrip(kind: .ch, index: 4, muted: muteBefore < 0.5)))
        try await expectStrip(dbg, 0, "strip on after load")
        let st = try await stripValue(dbg, stripSt)
        try require(st == 0, "strip mix/st = \(st) after load")
        try require(n.resyncs >= 2, "only \(n.resyncs) syncs ran (\(n.errors) errors)")
        return "open \(openMs)/\(open2) ms, release \(closeMs) ms, heartbeat loss \(lostMs) ms under \(n.sent) moves + \(n.resyncs) syncs"
    }
}

// MARK: Debug helpers (mixer)

extension Debug {
    /// Runs addresses through the console write policy (sim debug route). Returns address -> "allow" | "deny:<why>".
    func policy(_ addresses: [String], strip: String? = nil, allowMain: Bool = false) async throws -> [String: String] {
        var q = URLComponents()
        q.queryItems = [URLQueryItem(name: "a", value: addresses.joined(separator: ","))]
        if let strip { q.queryItems?.append(URLQueryItem(name: "strip", value: strip)) }
        if allowMain { q.queryItems?.append(URLQueryItem(name: "allowMain", value: "1")) }
        let query = q.percentEncodedQuery ?? ""
        let (status, obj) = try await json("GET", "/debug/x32/policy?" + query)
        try require(status == 200, "GET /debug/x32/policy status \(status)")
        return obj["results"] as? [String: String] ?? [:]
    }

    func setLog(_ address: String) async throws -> (count: Int, gaps: [Int]) {
        let enc = address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? address
        let (status, obj) = try await json("GET", "/debug/x32/setlog?address=\(enc)")
        try require(status == 200, "GET /debug/x32/setlog status \(status)")
        return ((obj["count"] as? NSNumber)?.intValue ?? 0, (obj["gaps"] as? [NSNumber])?.map(\.intValue) ?? [])
    }

    func resetSetLog() async throws {
        let (status, _) = try await request("POST", "/debug/x32/setlog/reset")
        try require(status == 200, "POST /debug/x32/setlog/reset status \(status)")
    }

    func resync() async throws {
        let (status, _) = try await request("POST", "/debug/mixer/resync")
        try require(status == 200, "POST /debug/mixer/resync status \(status)")
    }
}
