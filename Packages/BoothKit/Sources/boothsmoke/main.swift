// boothsmoke <case|all> --host 127.0.0.1 --port 7777 --http-port 7778 --code 000000 [--mcp-port 7414 --mcp-token T]
// Cases live in SmokeCases.swift (the original set) and Cases/*.swift (one file per area).
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

/// Every case in run order: the original cases first, then core, then each area's cases, restarts last.
let registry: [Smoke.Case] = Smoke.all + Smoke.coreCases + Smoke.presentationCases + Smoke.planCases
    + Smoke.lightingCases + Smoke.mixerCases + Smoke.switcherCases + Smoke.configCases + Smoke.remoteCases
    + Smoke.processingCases + Smoke.mcpCases
    + Smoke.coreLastCases

func usage() -> Never {
    let names = registry.map(\.name).joined(separator: ", ")
    FileHandle.standardError.write(Data("usage: boothsmoke <case|all> [--host H] [--port N] [--http-port N] [--code NNNNNN] [--mcp-port N --mcp-token T]\ncases: \(names)\n".utf8))
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else { usage() }
let selection = args.removeFirst()
var ctx = Ctx(host: "127.0.0.1", port: 7777, httpPort: 7778, code: "000000")
while !args.isEmpty {
    let flag = args.removeFirst()
    guard !args.isEmpty else { usage() }
    let v = args.removeFirst()
    switch flag {
    case "--host": ctx.host = v
    case "--port": guard let n = UInt16(v) else { usage() }; ctx.port = n
    case "--http-port": guard let n = UInt16(v) else { usage() }; ctx.httpPort = n
    case "--code": ctx.code = v
    case "--mcp-port": guard let n = Int(v) else { usage() }; ctx.mcpPort = n
    case "--mcp-token": ctx.mcpToken = v
    default: usage()
    }
}

let selected: [Smoke.Case]
if selection == "all" {
    selected = registry
} else if let one = registry.first(where: { $0.name == selection }) {
    selected = [one]
} else {
    usage()
}

var failures = 0
for c in selected {
    let t0 = Date()
    do {
        let detail = try await withThrowingTaskGroup(of: String.self) { group -> String in
            group.addTask { try await c.run(ctx) }
            group.addTask {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw fail("case exceeded 60 s")
            }
            let r = try await group.next()!
            group.cancelAll()
            return r
        }
        print("PASS \(c.name) (\(detail))")
    } catch let e as SmokeFailure {
        failures += 1
        print("FAIL \(c.name): \(e.reason)")
    } catch {
        failures += 1
        print("FAIL \(c.name): \(error)")
    }
    _ = t0
}
print(failures == 0 ? "ALL PASS (\(selected.count))" : "\(failures) of \(selected.count) FAILED")
exit(failures == 0 ? 0 : 1)
