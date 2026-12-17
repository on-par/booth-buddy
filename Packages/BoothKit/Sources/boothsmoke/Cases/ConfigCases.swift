// Smoke cases owned by one lane. Append to the array; keep each case self-contained and restoring sim state.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let configCases: [Case] = [("devices-health", devicesHealth), ("config-apply", configApply)]

    static let deviceIds = LinkID.allCases.map(\.rawValue)

    /// Every device is listed in sim mode; lighting is send-only and never better than unconfirmed.
    static func checkSimDevices(_ devices: [DeviceStatus]?, _ what: String) throws {
        let list = try unwrap(devices, "\(what): snapshot.devices missing")
        for id in deviceIds {
            let d = try unwrap(list.first { $0.id == id }, "\(what): device \(id) missing (have \(list.map(\.id)))")
            try require(d.mode == .sim, "\(what): \(id) mode \(d.mode.rawValue), expected sim")
            if id == "lighting" {
                try require(d.sendOnly == true && d.state == .unconfirmed,
                            "\(what): lighting state \(d.state.rawValue) sendOnly \(d.sendOnly.map { "\($0)" } ?? "nil")")
            } else {
                try require(d.state == .ok, "\(what): \(id) state \(d.state.rawValue), expected ok")
            }
        }
    }

    static func waitDevice(_ c: SmokeClient, since: Int, _ id: String, _ state: DeviceHealth, timeoutMs: Int) async -> Int? {
        let t0 = MonotonicClock.nowMs()
        let hit = await c.wait(since: since, timeoutMs: timeoutMs) {
            if case .devicesState(let s) = $0 { return s.devices.first { $0.id == id }?.state == state }
            return false
        }
        return hit.map { Int($0.atMs - t0) }
    }

    // MARK: devices-health

    static func devicesHealth(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        let c = try await consoleClient(ctx, "Smoke Devices")
        defer { c.close() }
        try checkSimDevices(c.welcome?.snapshot.devices, "welcome")
        do {
            let m = c.mark()
            try await dbg.offline(true)
            guard let down = await waitDevice(c, since: m, "mixer", .offline, timeoutMs: 6000) else {
                throw fail("no devices.state with mixer offline")
            }
            let m2 = c.mark()
            try await dbg.offline(false)
            guard let up = await waitDevice(c, since: m2, "mixer", .ok, timeoutMs: 8000) else {
                throw fail("no devices.state with mixer back ok")
            }
            try await waitIdle(dbg)
            return "6 devices sim, lighting unconfirmed, mixer offline in \(down) ms, ok again in \(up) ms"
        } catch {
            do { try await dbg.offline(false) } catch let e {
                FileHandle.standardError.write(Data("smoke: devices-health restore failed (\(errorCode(e)))\n".utf8))
            }
            throw error
        }
    }

    // MARK: config-apply

    static func configApply(_ ctx: Ctx) async throws -> String {
        let dbg = Debug(ctx: ctx)
        try await resetSim(dbg)
        // A client connected before Apply proves the restart happened: the old server drops it.
        let before = try await consoleClient(ctx, "Smoke Before Apply")
        defer { before.close() }
        let (s, _) = try await dbg.json("POST", "/debug/apply")
        try require(s == 202, "idle apply returned \(s), expected 202")
        let t0 = MonotonicClock.nowMs()
        while !before.isClosed {
            if ms(since: t0) > 10_000 { throw fail("old session still open 10 s after apply") }
            await sleepMs(50)
        }
        let back = try await dbg.waitHealthy(timeoutMs: 15_000) + ms(since: t0)
        let c = try await consoleClient(ctx, "Smoke After Apply")
        defer { c.close() }
        try checkSimDevices(c.welcome?.snapshot.devices, "welcome after apply")
        try require(c.welcome?.snapshot.ptt.state == .idle, "ptt \(c.welcome?.snapshot.ptt.state.rawValue ?? "nil") after apply")
        try await expectStrip(dbg, 0, "talkback strip not muted after apply")
        return "202, healthy in \(back) ms, welcome lists 6 devices, strip muted"
    }
}
