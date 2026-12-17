// CLI: boothbrain [--sim] [--code 000000] [--port 7777] [--http-port 7778] [--ptt-max 30] [--config path]
//                 [--sim-port-base 20000] [--allow-second-host] [--verbose]
import Foundation
import BoothBrainCore

func usage() -> Never {
    FileHandle.standardError.write(Data("""
    usage: boothbrain [--sim] [--code <6 digits>] [--port <n>] [--http-port <n>] [--ptt-max <sec>] [--config <path>]
                      [--sim-port-base <n>] [--allow-second-host] [--verbose]

    """.utf8))
    exit(2)
}

var options = BrainLaunchOptions()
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
    case "--verbose": Log.stderrLevel = .debug
    case "-h", "--help": usage()
    default: usage()
    }
}

let log = Log("boothbrain")
setvbuf(stdout, nil, _IOLBF, 0)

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
