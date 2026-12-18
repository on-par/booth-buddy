// Remote Console and one-Host-per-booth cases. Subprocesses use the boothbrain binary next to boothsmoke and ports
// derived from ctx, and are always terminated; temp files are removed.
import Foundation
import Network
import BoothProtocol
import BoothSupport
import BoothTransport

extension Smoke {
    static let remoteCases: [Case] = [("remote-console", remoteConsole), ("host-guard", hostGuard)]

    // MARK: remote-console

    static func remoteConsole(_ ctx: Ctx) async throws -> String {
        let c = try await consoleClient(ctx, "Smoke Remote")
        defer { c.close() }
        let w = try unwrap(c.welcome, "no welcome")
        let perms = Set(w.permissions ?? [])
        for g in ["atem.cut", "mixer.full", "pp.jump", "ptt.kill"] {
            try require(perms.contains(g), "console permissions missing \(g)")
        }
        let devices = w.snapshot.devices ?? []
        try require(!devices.isEmpty, "welcome has no devices")

        let kill = await c.command(.pttKill)
        try require(kill?.ok == true, "ptt.kill: \(kill?.code ?? "no ack")")
        let base = try await Debug(ctx: ctx).state().pp.slideIndex
        let next = await c.command(.ppTrigger(PPTrigger(action: .next)))
        try require(next?.ok == true, "pp.trigger next: \(next?.code ?? "no ack")")
        await sleepMs(350) // outside the 300 ms dedupe window
        let prev = await c.command(.ppTrigger(PPTrigger(action: .previous)))
        try require(prev?.ok == true, "pp.trigger previous: \(prev?.code ?? "no ack")")
        let back = try await Debug(ctx: ctx).state().pp.slideIndex
        try require(back == base, "slide not restored \(base ?? -1) -> \(back ?? -1)")

        guard let bin = boothbrainBinary() else {
            return "perms=\(perms.count) devices=\(devices.count) kill+trigger ok; CLI skipped (no boothbrain binary)"
        }
        let host = ctx.host, port = String(ctx.port)
        let ok = try await runCLI(bin, ["--remote-check", host, "--port", port, "--code", ctx.code], timeoutMs: 12_000)
        try require(ok.status == 0, "--remote-check exit \(ok.status): \(ok.output.suffix(200))")
        try require(ok.output.contains("remote-check ok") && ok.output.contains("permissions=\(perms.count)"),
                    "--remote-check summary: \(ok.output.suffix(200))")
        let badCode = ctx.code == "999999" ? "999998" : "999999"
        let bad = try await runCLI(bin, ["--remote-check", host, "--port", port, "--code", badCode], timeoutMs: 12_000)
        try require(bad.status != 0 && bad.output.contains("bad_code"), "--remote-check wrong code: exit \(bad.status) \(bad.output.suffix(200))")
        return "perms=\(perms.count) devices=\(devices.count) kill+trigger ok; CLI ok, wrong code -> bad_code"
    }

    // MARK: host-guard

    /// Advertises a fake non-sim Host, then proves a non-sim boothbrain refuses to start, and starts with the override.
    static func hostGuard(_ ctx: Ctx) async throws -> String {
        guard let bin = boothbrainBinary() else { throw fail("boothbrain binary not found next to boothsmoke") }
        let wsPort = Int(ctx.port) + 5000, httpPort = wsPort + 1, fakePort = wsPort + 2
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("boothsmoke-guard-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Non-sim: one live device pointed at TEST-NET (send-only lighting), everything else off.
        let config = """
        {"brainName":"Smoke Guard","sim":{"mixer":false,"propresenter":false,"pco":false,"atem":false,"lighting":false,"audio":false},
         "mixer":{"mode":"off"},"propresenter":{"mode":"off"},"pco":{"mode":"off"},"atem":{"mode":"off"},
         "lighting":{"mode":"live","host":"192.0.2.41"},"audio":{"mode":"off"}}
        """
        let configURL = dir.appendingPathComponent("config.json")
        try Data(config.utf8).write(to: configURL)

        let fakeId = UUID().uuidString
        let fake = try await FakeHost.start(port: UInt16(fakePort), id: fakeId)
        defer { fake.stop() }

        let brainArgs = ["--config", configURL.path, "--port", String(wsPort), "--http-port", String(httpPort),
                         "--code", "246810", "--sim-port-base", String(wsPort + 1000)]
        let refused = try await runCLI(bin, brainArgs, timeoutMs: 10_000)
        try require(refused.status != 0, "second non-sim Host started (exit \(refused.status))")
        try require(refused.output.contains("already running"), "no refusal reason: \(refused.output.suffix(300))")
        let sawFake = refused.output.contains(String(fakeId.prefix(8)))

        let logURL = dir.appendingPathComponent("allowed.log")
        let p = try launch(bin, brainArgs + ["--allow-second-host"], log: logURL)
        defer { stop(p) }
        let dbg = Debug(ctx: Ctx(host: "127.0.0.1", port: UInt16(wsPort), httpPort: UInt16(httpPort), code: "246810"))
        do { _ = try await dbg.waitHealthy(timeoutMs: 10_000) } catch {
            let out = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            throw fail("override did not start: \(out.suffix(300))")
        }
        try require(p.isRunning, "override Host exited")
        let (_, health) = try await dbg.json("GET", "/health")
        try require((health["sim"] as? Bool) == false, "override Host is not a non-sim Host: \(health)")
        return "refused\(sawFake ? " (saw fake id)" : "") then started with --allow-second-host"
    }

    // MARK: Helpers

    static func boothbrainBinary() -> URL? {
        let u = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("boothbrain")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    static func launch(_ bin: URL, _ args: [String], log: URL) throws -> Process {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try FileHandle(forWritingTo: log)
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return p
    }

    /// SIGTERM, then SIGKILL after 5 s.
    static func stop(_ p: Process) {
        guard p.isRunning else { return }
        p.terminate()
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); p.waitUntilExit() }
    }

    /// Runs to exit (killed after `timeoutMs`). Returns the exit status and combined stdout+stderr.
    static func runCLI(_ bin: URL, _ args: [String], timeoutMs: Int) async throws -> (status: Int32, output: String) {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("boothsmoke-cli-\(UUID().uuidString.prefix(8)).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let p = try launch(bin, args, log: log)
        let deadline = MonotonicClock.nowMs() + Int64(timeoutMs)
        while p.isRunning && MonotonicClock.nowMs() < deadline { await sleepMs(50) }
        let timedOut = p.isRunning
        stop(p)
        let out = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if timedOut { throw fail("boothbrain \(args.first ?? "") did not exit within \(timeoutMs) ms: \(out.suffix(200))") }
        return (p.terminationStatus, out)
    }
}

/// A Bonjour advertisement that looks like a live Host (TXT role=host, sim=0). Accepts and drops connections.
final class FakeHost: @unchecked Sendable {
    private let listener: NWListener

    private init(_ l: NWListener) { listener = l }

    static func start(port: UInt16, id: String) async throws -> FakeHost {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw fail("bad fake host port") }
        let l = try NWListener(using: .tcp, on: p)
        l.service = NWListener.Service(name: "Smoke Fake Host \(id.prefix(4))", type: WSParameters.bonjourType, domain: nil,
                                       txtRecord: NWTXTRecord(["v": "1", "id": id, "role": "host", "sim": "0"]))
        l.newConnectionHandler = { $0.cancel() }
        final class Flag: @unchecked Sendable { var registered = false; var failed: String? }
        let flag = Flag()
        let q = DispatchQueue(label: "smoke.fakehost")
        l.serviceRegistrationUpdateHandler = { change in
            if case .add = change { q.async { flag.registered = true } }
        }
        l.stateUpdateHandler = { st in
            if case .failed(let e) = st { q.async { flag.failed = errorCode(e) } }
        }
        l.start(queue: q)
        let host = FakeHost(l)
        let deadline = MonotonicClock.nowMs() + 5000
        while MonotonicClock.nowMs() < deadline {
            let (ok, err) = q.sync { (flag.registered, flag.failed) }
            if let err { host.stop(); throw fail("fake host listener failed \(err)") }
            if ok { return host }
            await sleepMs(20)
        }
        host.stop()
        throw fail("fake host not registered on Bonjour within 5 s")
    }

    func stop() { listener.cancel() }
}
