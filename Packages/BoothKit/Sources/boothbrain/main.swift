// CLI: boothbrain [--sim] [--code 000000] [--port 7777] [--http-port 7778] [--ptt-max 30] [--config path]
//                 [--sim-port-base 20000] [--allow-second-host] [--verbose]
//      boothbrain --remote-check <host> [--port 7777] [--code 000000]   (headless Remote Console check; no devices)
import Foundation
import BoothBrainCore

func usage() -> Never {
    FileHandle.standardError.write(Data("""
    usage: boothbrain [--sim] [--code <6 digits>] [--port <n>] [--http-port <n>] [--ptt-max <sec>] [--config <path>]
                      [--sim-port-base <n>] [--allow-second-host] [--verbose]
           boothbrain --remote-check <host> [--port <n>] [--code <6 digits>] [--verbose]
             Connects to a Host as a Remote Console, waits for welcome and a flight.list ack, prints one
             summary line and exits 0 (1 on rejection, failure or a 10 s timeout). Starts no devices.

    """.utf8))
    exit(2)
}

var options = BrainLaunchOptions()
var remoteCheckHost: String?
var args = Array(CommandLine.arguments.dropFirst())
func value() -> String {
    guard !args.isEmpty else { usage() }
    return args.removeFirst()
}
func intValue() -> Int {
    guard let n = Int(value()) else { usage() }
    return n
}
while !args.isEmpty {
    switch args.removeFirst() {
    case "--sim": options.forceSim = true
    case "--code":
        let c = value()
        guard c.count == 6, c.allSatisfy(\.isNumber) else { usage() }
        options.code = c
    case "--port": options.port = intValue()
    case "--http-port": options.httpPort = intValue()
    case "--ptt-max": options.pttMaxSec = intValue()
    case "--config": options.configPath = value()
    case "--sim-port-base": options.simPortBase = intValue()
    case "--allow-second-host": options.allowSecondHost = true
    case "--remote-check": remoteCheckHost = value()
    case "--verbose": Log.stderrLevel = .debug
    case "-h", "--help": usage()
    default: usage()
    }
}

let log = Log("boothbrain")
setvbuf(stdout, nil, _IOLBF, 0)

if let host = remoteCheckHost {
    guard let port = UInt16(exactly: options.port ?? 7777) else { usage() }
    runRemoteCheck(host: host, port: port, code: options.code ?? "000000")
}

/// Never returns. Uses only RemoteLink: no BrainRuntime, no services.
func runRemoteCheck(host: String, port: UInt16, code: String) -> Never {
    func finish(_ status: Int32, _ line: String) -> Never {
        if status == 0 { print(line) } else { FileHandle.standardError.write(Data("remote-check failed: \(line)\n".utf8)) }
        exit(status)
    }
    let hello = Hello(clientId: "remote-check-" + UUID().uuidString.prefix(8), name: "remote-check", role: "console", code: code)
    let link = RemoteLink(host: host, port: port, hello: hello)
    let flightId = "remote-check-flight"
    var summary = ""
    var lastReason = "no answer"
    link.onEvent = { e in
        switch e {
        case .connecting:
            break
        case .welcome(let w):
            let devices = (w.snapshot.devices ?? []).map { "\($0.id):\($0.state.rawValue)\($0.mode == .sim ? "/sim" : "")" }
            summary = "remote-check ok brain=\"\(w.brainName)\" host=\((w.hostId ?? "-").prefix(8)) sim=\(w.simMode) "
                + "permissions=\(w.permissions?.count ?? 0) devices=\(devices.isEmpty ? "-" : devices.joined(separator: ","))"
            link.send(.flightList, id: flightId)
        case .message(.ack(let a)) where a.id == flightId:
            link.stop()
            if a.ok { finish(0, summary) }
            finish(1, "flight.list refused code=\(a.code ?? "-") \(a.error ?? "")")
        case .message:
            break
        case .rejected(let r):
            finish(1, "hello rejected (\(r.rawValue))")
        case .disconnected(let reason):
            lastReason = reason
            log.debug("remote-check disconnected reason=\(reason)")
        }
    }
    DispatchQueue.main.async { link.start() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
        finish(1, summary.isEmpty ? "timeout waiting for welcome (last: \(lastReason))" : "timeout waiting for flight.list ack")
    }
    dispatchMain()
}

Task {
    do {
        try await BrainRuntime.shared.start(options)
        let rt = BrainRuntime.shared
        print("Booth Brain ready. pairing code: \(rt.pairingCode)  ws port: \(rt.config.port)  http: 127.0.0.1:\(rt.config.httpPort)  sim: \(rt.simMode)")
    } catch {
        log.error("boot failed error=\(errorCode(error)) detail=\((error as? ServiceError)?.message ?? "-")")
        exit(1)
    }
}

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        log.info("signal \(sig) received, shutting down")
        Task {
            await BrainRuntime.shared.shutdown()
            exit(0)
        }
    }
    src.resume()
    signalSources.append(src)
}
dispatchMain()
