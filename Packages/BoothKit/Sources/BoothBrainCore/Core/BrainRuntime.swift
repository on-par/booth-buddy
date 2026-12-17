// Composition root. Builds every service from BrainConfig, choosing the real adapter pointed at a local
// simulator server, or an in-process sim. Coordinator-owned.
//
// Boot order: config -> hub + flight -> mixer (sim server first if sim) -> await talkback.bootForceMute()
//             -> audio -> other adapters -> WebSocket listener + Bonjour. Clients cannot connect before the
//             force-mute attempt completes.
@_exported import BoothProtocol
@_exported import BoothSupport
import Foundation

public struct BrainLaunchOptions: Sendable {
    /// Force every simulator on (CLI --sim).
    public var forceSim = false
    public var code: String?
    public var port: Int?
    public var httpPort: Int?
    public var pttMaxSec: Int?
    public var configPath: String?
    public init() {}
}

public final class BrainRuntime: @unchecked Sendable {
    public static let shared = BrainRuntime()

    public private(set) var config = BrainConfig()
    public private(set) var hub: Hub?
    public private(set) var services: BrainServices?
    public private(set) var pairingCode = "000000"
    public private(set) var isRunning = false
    public private(set) var simMode = true

    private var server: BrainServer?
    private var debug: DebugRoutes?
    private var simX32: SimX32Server?
    private var simPP: SimProPresenterServer?
    private var simLighting: SimLightingSink?
    private var activity: NSObjectProtocol?
    private let log = Log("BrainRuntime")

    public init() {}

    /// Starts the Brain. Safe to call once; later calls are ignored while running.
    public func start(_ options: BrainLaunchOptions = BrainLaunchOptions()) async throws {
        guard !isRunning else { return }
        isRunning = true
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Booth Brain is serving the booth")

        // 1. Config
        let configURL = options.configPath.map { URL(fileURLWithPath: $0) } ?? BrainConfig.defaultPath
        var cfg = BrainConfig.load(from: configURL)
        if options.forceSim { cfg.sim = BrainConfig.Sim() }
        if let p = options.port { cfg.port = p }
        if let p = options.httpPort { cfg.httpPort = p }
        if let m = options.pttMaxSec { cfg.talkback.maxSeconds = m }
        config = cfg
        simMode = !cfg.sim.anyReal
        pairingCode = resolvePairingCode(cfg: &config, explicit: options.code, configURL: configURL)
        let dir = BrainConfig.supportDirectory

        // 2. Hub + flight
        let flight = FlightRecorder(directory: dir)
        let hub = Hub(brainName: cfg.brainName, simMode: simMode, clientConfig: cfg.clientConfig(), flight: flight)
        self.hub = hub
        let chat = ChatStore(directory: dir)

        // 3. Mixer (sim server first)
        var simConsole: SimConsoleDebug?
        let mixerHost: String
        let mixerPort: UInt16
        if cfg.sim.mixer {
            let sim = SimX32Server(port: BrainConfig.simX32Port, talkbackStrip: cfg.talkback.stripPrefix)
            try sim.start()
            simX32 = sim
            simConsole = sim
            mixerHost = "127.0.0.1"; mixerPort = BrainConfig.simX32Port
        } else {
            mixerHost = cfg.mixer.host; mixerPort = UInt16(clamping: cfg.mixer.port)
        }
        let mixer = X32MixerService(host: mixerHost, port: mixerPort, config: cfg, simulated: cfg.sim.mixer)
        mixer.start(hub: hub)

        // 4. Talkback (guard + Brain audio sink), force-mute BEFORE clients can connect
        let sink = TalkbackPlayout(deviceUID: cfg.talkback.outputDeviceUID, outputChannel: cfg.talkback.outputChannel)
        let guardian = TalkbackGuard(config: cfg.talkback, enabled: cfg.talkback.enabled,
                                     armed: cfg.talkbackEffectivelyArmed, maxSeconds: cfg.talkback.maxSeconds,
                                     gate: mixer.gate, sink: sink, hub: hub, mixerOnline: { [weak mixer] in mixer?.isOnline ?? false })
        await waitForMixer(mixer, timeoutMs: 1500)
        await guardian.bootForceMute()

        // 5. Audio
        sink.start(hub: hub)
        let listen = ListenInEngine(config: cfg.listen, simulated: cfg.sim.audio)
        listen.start(hub: hub)

        // 6. Other adapters
        let presentation: PresentationService
        if cfg.sim.propresenter {
            let s = SimProPresenterServer(port: BrainConfig.simProPresenterPort)
            try s.start()
            simPP = s
            presentation = ProPresenterService(host: "127.0.0.1", port: Int(BrainConfig.simProPresenterPort), simulated: true)
        } else {
            presentation = ProPresenterService(host: cfg.propresenter.host, port: cfg.propresenter.port, simulated: false)
        }
        let lighting: LightingService
        if cfg.sim.lighting {
            let s = SimLightingSink(port: BrainConfig.simLightingPort)
            try s.start()
            simLighting = s
            lighting = OSCLightingService(config: cfg.lighting, host: "127.0.0.1", port: BrainConfig.simLightingPort, simulated: true)
        } else {
            lighting = OSCLightingService(config: cfg.lighting, host: cfg.lighting.host,
                                          port: UInt16(clamping: cfg.lighting.port), simulated: false)
        }
        let plan: PlanService = cfg.sim.pco ? SimPlanService() : PCOPlanService(config: cfg.pco, secrets: SecretStore())
        let switcher: SwitcherService
        if cfg.sim.atem || cfg.atem.mode == .sim {
            switcher = SimSwitcherService()
        } else {
            switcher = ATEMSwitcherService(host: cfg.atem.host, mode: cfg.atem.mode)
        }
        presentation.start(hub: hub)
        lighting.start(hub: hub)
        plan.start(hub: hub)
        switcher.start(hub: hub)

        let services = BrainServices(mixer: mixer, presentation: presentation, plan: plan, switcher: switcher,
                                     lighting: lighting, listen: listen, talkbackSink: sink, talkback: guardian,
                                     chat: chat, flight: flight, simConsole: simConsole)
        self.services = services

        // 7. WebSocket listener + Bonjour, then loopback debug routes
        let pairing = Pairing(code: pairingCode)
        let server = BrainServer(port: UInt16(clamping: cfg.port), brainName: cfg.brainName, hub: hub,
                                 services: services, pairing: pairing)
        try server.start()
        self.server = server
        let debug = DebugRoutes(port: UInt16(clamping: cfg.httpPort), hub: hub, services: services, simMode: simMode)
        try debug.start()
        self.debug = debug

        hub.record(FlightDraft(kind: .auto, source: .system, text: simMode ? "Booth Brain started (simulators)" : "Booth Brain started"))
        log.info("Booth Brain '\(cfg.brainName)' up ws=\(cfg.port) http=127.0.0.1:\(cfg.httpPort) sim=\(simMode) pairing=\(pairingCode)")
    }

    /// Mutes talkback and stops everything. Always awaits the talkback shutdown first.
    public func shutdown() async {
        guard isRunning else { return }
        await services?.talkback.shutdown()
        server?.stop()
        debug?.stop()
        if let s = services {
            s.switcher.stop(); s.plan.stop(); s.lighting.stop(); s.presentation.stop()
            s.listen.stop(); s.talkbackSink.stop(); s.mixer.stop()
        }
        simX32?.stop(); simPP?.stop(); simLighting?.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        isRunning = false
        log.info("Booth Brain stopped")
    }

    private func waitForMixer(_ mixer: MixerService, timeoutMs: Int) async {
        let deadline = MonotonicClock.nowMs() + Int64(timeoutMs)
        while !mixer.isOnline && MonotonicClock.nowMs() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if !mixer.isOnline { log.warn("mixer not online before boot force-mute timeoutMs=\(timeoutMs)") }
    }

    /// Sim mode: 000000 unless --code. Any real integration: a random persisted 6-digit code.
    private func resolvePairingCode(cfg: inout BrainConfig, explicit: String?, configURL: URL) -> String {
        if let c = explicit, c.count == 6, c.allSatisfy(\.isNumber) { return c }
        if simMode { return "000000" }
        if let c = cfg.pairingCode, c.count == 6, c.allSatisfy(\.isNumber) { return c }
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        cfg.pairingCode = code
        cfg.save(to: configURL)
        return code
    }
}
