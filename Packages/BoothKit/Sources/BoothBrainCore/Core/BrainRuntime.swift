// Composition root. Builds every service from BrainConfig, choosing the real adapter pointed at a local
// simulator server, an in-process sim, or an "off" stand-in.
//
// Boot order: config -> HostGuard -> hub + flight -> mixer (sim server first if sim)
//             -> await talkback.bootForceMute() -> audio -> other adapters -> router -> WebSocket listener + Bonjour.
// Clients cannot connect before the force-mute attempt completes. The same order runs on every restart/Apply.
// Talkback is opt-in: with talkback off (talkback.enabled false or no strip) DisabledTalkbackService stands in and the
// Brain sends no boot, reconnect or shutdown mute to any strip.
// start() is fail-clean: anything it started is torn down (listeners awaited) before the error is rethrown.
@_exported import BoothProtocol
@_exported import BoothSupport
import BoothMCP
import Foundation

public struct BrainLaunchOptions: Sendable {
    /// Force every simulator on (CLI --sim).
    public var forceSim = false
    public var code: String?
    public var port: Int?
    public var httpPort: Int?
    public var pttMaxSec: Int?
    public var configPath: String?
    public var simPortBase: Int?
    /// Start even if HostGuard sees another non-sim Host (CLI --allow-second-host).
    public var allowSecondHost = false
    public init() {}
}

public final class BrainRuntime: @unchecked Sendable {
    public static let shared = BrainRuntime()

    // Written only under `lifecycle`, read from the main thread (console UI) and service queues: each is lock-guarded.
    @Guarded public private(set) var config = BrainConfig()
    @Guarded public private(set) var configURL = BrainConfig.defaultPath
    @Guarded public private(set) var hub: Hub?
    @Guarded public private(set) var services: BrainServices?
    @Guarded public private(set) var router: CommandRouter?
    @Guarded public private(set) var pairingCode = "000000"
    @Guarded public private(set) var isRunning = false
    /// True only once boot has fully finished (force-mute done, router and listeners up) and until teardown begins.
    /// The Host window attaches on this, so it never shows "connected" while its commands would be dropped.
    @Guarded public private(set) var isServing = false
    @Guarded public private(set) var simMode = true
    @Guarded public private(set) var hostId = UUID().uuidString
    /// Set when the last start() failed (plain words, no secrets).
    @Guarded public private(set) var lastError: String?

    private var options = BrainLaunchOptions()
    private var server: BrainServer?
    private var debug: DebugRoutes?
    private var mcp: MCPServer?
    private var simX32: SimX32Server?
    private var simPP: SimProPresenterServer?
    private var simLighting: SimLightingSink?
    private var activity: NSObjectProtocol?
    private let lifecycle = AsyncMutex()
    /// Stops for services started during a boot that failed before `services` was assigned (run newest first).
    private var bootCleanup: [() async -> Void] = []
    private let log = Log("BrainRuntime")

    public init() {}

    /// Starts the Brain. Ignored while running.
    public func start(_ options: BrainLaunchOptions = BrainLaunchOptions()) async throws {
        await lifecycle.acquire()
        defer { lifecycle.release() }
        guard !isRunning else { return }
        self.options = options
        do {
            try await boot(options)
            lastError = nil
        } catch {
            lastError = (error as? ServiceError)?.message ?? errorCode(error)
            log.error("boot failed error=\(errorCode(error)); tearing down")
            await teardown()
            throw error
        }
    }

    /// Mutes talkback and stops everything. Always awaits the talkback shutdown (force-mute) first.
    public func shutdown() async {
        await lifecycle.acquire()
        defer { lifecycle.release() }
        await teardown()
    }

    public enum ApplyResult: Equatable, Sendable {
        case applied
        /// Talkback was not idle and the operator did not confirm closing it.
        case refusedTalkbackOpen
    }

    /// Apply = save `config` (if given), shutdown() (awaits force-mute), then start() with the same launch options.
    /// Refused while talkback is not idle unless `confirmCloseTalkback`, which closes talkback first (operator_kill).
    public func apply(config newConfig: BrainConfig? = nil, confirmCloseTalkback: Bool, by actor: String) async throws -> ApplyResult {
        if let t = services?.talkback, BrainRuntime.isTalking(t.currentState.state) {
            guard confirmCloseTalkback else {
                log.info("apply refused reason=talkback_open by=\(actor)")
                return .refusedTalkbackOpen
            }
            t.operatorKill(by: actor)
            let deadline = MonotonicClock.nowMs() + 3000
            while BrainRuntime.isTalking(t.currentState.state) && MonotonicClock.nowMs() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if BrainRuntime.isTalking(t.currentState.state) { log.warn("apply: talkback not idle after kill state=\(t.currentState.state.rawValue)") }
        }
        if let newConfig { newConfig.save(to: configURL) }
        hub?.record(FlightDraft(kind: .auto, source: .system, text: "Configuration applied; restarting", author: actor))
        await shutdown()
        try await start(options)
        return .applied
    }

    /// opening, open or closing: a talker exists or the strip may still be live.
    public static func isTalking(_ phase: PTTPhase) -> Bool { phase == .opening || phase == .open || phase == .closing }

    // MARK: Boot / teardown (lifecycle lock held)

    private func boot(_ options: BrainLaunchOptions) async throws {
        isRunning = true
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Booth Brain is serving the booth")

        // 1. Config
        let url = options.configPath.map { URL(fileURLWithPath: $0) } ?? BrainConfig.defaultPath
        configURL = url
        var cfg = BrainConfig.load(from: url)
        if options.forceSim { cfg.forceAllSim() }
        if let p = options.port { cfg.port = p }
        if let p = options.httpPort { cfg.httpPort = p }
        if let m = options.pttMaxSec { cfg.talkback.maxSeconds = m }
        if let b = options.simPortBase { cfg.simPortBase = b }
        config = cfg
        simMode = cfg.allSimulated
        hostId = cfg.hostId ?? hostId
        pairingCode = resolvePairingCode(cfg: &config, explicit: options.code, configURL: url)
        // Data (flight log, chat) lives next to an explicit config file, else in Application Support.
        let dir = options.configPath != nil ? url.deletingLastPathComponent() : BrainConfig.supportDirectory

        // 2. One Host per booth
        if let reason = await HostGuard.check(HostGuard.Context(hostId: hostId, brainName: cfg.brainName, simMode: simMode,
                                                                override: options.allowSecondHost)) {
            throw ServiceError(reason)
        }

        // 3. Hub + flight
        let flight = FlightRecorder(directory: dir)
        let policy = CommandPolicy(config: cfg)
        let hub = Hub(brainName: cfg.brainName, simMode: simMode, clientConfig: cfg.clientConfig(), flight: flight,
                      hostId: hostId, deviceModes: cfg.deviceModes, permissionsFor: { policy.groups(forRole: $0) })
        self.hub = hub
        let chat = ChatStore(directory: dir)
        var providers: [DebugRouteProvider] = []

        // 4. Mixer (sim server first)
        var simConsole: SimConsoleDebug?
        let mixer: MixerService
        switch cfg.mixerMode {
        case .sim:
            // The simulator seeds its talkback strip unmuted and on LR (boot must fix it); with talkback off that is
            // simply an ordinary open channel.
            let sim = SimX32Server(port: cfg.simX32Port, talkbackStrip: cfg.talkbackStripPrefix ?? "/ch/32")
            try sim.start()
            simX32 = sim
            simConsole = sim
            if let p = (sim as AnyObject) as? DebugRouteProvider { providers.append(p) }
            mixer = X32MixerService(host: "127.0.0.1", port: cfg.simX32Port, config: cfg, simulated: true)
        case .live:
            mixer = X32MixerService(host: cfg.mixer.host, port: UInt16(clamping: cfg.mixer.port), config: cfg, simulated: false)
        case .off:
            mixer = OffMixerService()
        }
        if cfg.mixerMode == .sim, let p = mixer as? DebugRouteProvider { providers.append(p) }
        mixer.start(hub: hub)
        bootCleanup.append { mixer.stop() }

        // 5. Talkback (guard + Brain audio sink), force-mute BEFORE clients can connect
        let sink: TalkbackAudioSink
        switch cfg.audioMode {
        case .device: sink = TalkbackPlayout(deviceUID: cfg.talkback.outputDeviceUID, outputChannel: cfg.talkback.outputChannel)
        case .sim: sink = SimTalkbackSink()
        case .off: sink = OffTalkbackSink()
        }
        let guardian: TalkbackService
        if cfg.talkbackActive {
            var tb = cfg.talkback
            tb.strip = cfg.talkbackStripSetting
            guardian = TalkbackGuard(config: tb, enabled: true,
                                     armed: cfg.talkbackEffectivelyArmed, maxSeconds: cfg.talkback.maxSeconds,
                                     gate: mixer.gate, sink: sink, hub: hub,
                                     mixerOnline: { [weak mixer] in mixer?.isOnline ?? false },
                                     audioLive: cfg.audioMode == .device)
        } else {
            log.info("talkback off (enabled=\(cfg.talkbackEnabled) strip=\(cfg.talkbackStripSetting == nil ? "unset" : "set")): "
                     + "no talkback strip locked or muted")
            guardian = DisabledTalkbackService(hub: hub, maxSeconds: cfg.talkback.maxSeconds)
        }
        bootCleanup.append { await guardian.shutdown() }
        if !cfg.talkbackActive {
            await guardian.bootForceMute()
        } else if cfg.mixerMode != .off {
            await waitForMixer(mixer, timeoutMs: 1500)
            await guardian.bootForceMute()
        } else {
            log.info("mixer off: no talkback strip to force-mute; talkback stays refused")
        }

        // 6. Audio
        sink.start(hub: hub)
        bootCleanup.append { sink.stop() }
        let listen: ListenInService
        switch cfg.audioMode {
        case .device: listen = ListenInEngine(config: cfg.listen, simulated: false)
        case .sim: listen = ListenInEngine(config: cfg.listen, simulated: true)
        case .off: listen = OffListenService()
        }
        listen.start(hub: hub)
        bootCleanup.append { listen.stop() }

        // 7. Other adapters
        let presentation: PresentationService
        switch cfg.propresenterMode {
        case .sim:
            let s = SimProPresenterServer(port: cfg.simProPresenterPort)
            try s.start()
            simPP = s
            if let p = (s as AnyObject) as? DebugRouteProvider { providers.append(p) }
            presentation = ProPresenterService(host: "127.0.0.1", port: Int(cfg.simProPresenterPort), simulated: true)
        case .live:
            presentation = ProPresenterService(host: cfg.propresenter.host, port: cfg.propresenter.port, simulated: false)
        case .off:
            presentation = OffPresentationService()
        }
        let lighting: LightingService
        switch cfg.lightingMode {
        case .sim:
            let s = SimLightingSink(port: cfg.simLightingPort)
            try s.start()
            simLighting = s
            if let p = (s as AnyObject) as? DebugRouteProvider { providers.append(p) }
            lighting = OSCLightingService(config: cfg.lighting, host: "127.0.0.1", port: cfg.simLightingPort, simulated: true)
        case .live:
            lighting = OSCLightingService(config: cfg.lighting, host: cfg.lighting.host,
                                          port: UInt16(clamping: cfg.lighting.port), simulated: false)
        case .off:
            lighting = OffLightingService()
        }
        let plan: PlanService
        switch cfg.pcoMode {
        case .sim: plan = SimPlanService()
        case .live: plan = PCOPlanService(config: cfg.pco, secrets: SecretStore())
        case .off: plan = OffPlanService()
        }
        let switcher: SwitcherService
        switch cfg.atemMode {
        case .sim: switcher = SimSwitcherService()
        case .live: switcher = ATEMSwitcherService(host: cfg.atem.host, mode: cfg.atem.mode, controlArmed: cfg.atem.controlArmed)
        case .off: switcher = OffSwitcherService()
        }
        // Sim adapters may expose their own loopback debug routes.
        if cfg.propresenterMode == .sim, let p = presentation as? DebugRouteProvider { providers.append(p) }
        if cfg.lightingMode == .sim, let p = lighting as? DebugRouteProvider { providers.append(p) }
        if cfg.pcoMode == .sim, let p = plan as? DebugRouteProvider { providers.append(p) }
        if cfg.atemMode == .sim, let p = switcher as? DebugRouteProvider { providers.append(p) }
        presentation.start(hub: hub)
        lighting.start(hub: hub)
        plan.start(hub: hub)
        switcher.start(hub: hub)

        let services = BrainServices(mixer: mixer, presentation: presentation, plan: plan, switcher: switcher,
                                     lighting: lighting, listen: listen, talkbackSink: sink, talkback: guardian,
                                     chat: chat, flight: flight, simConsole: simConsole)
        self.services = services
        bootCleanup = []
        let router = CommandRouter(hub: hub, services: services, policy: policy,
                                   persist: { [weak self] edit in self?.persistRuntimeEdit(edit) })
        self.router = router

        // 8. WebSocket listener + Bonjour, then loopback debug routes
        let txt = ["v": "\(boothProtocolVersion)", "id": hostId, "role": "host", "sim": simMode ? "1" : "0"]
        let server = BrainServer(port: UInt16(clamping: cfg.port), brainName: cfg.brainName, hub: hub,
                                 services: services, router: router, pairing: Pairing(code: pairingCode), txt: txt)
        self.server = server
        try server.start()
        let debug = DebugRoutes(port: UInt16(clamping: cfg.httpPort), hub: hub, services: services, simMode: simMode,
                                runtime: self, providers: providers)
        self.debug = debug
        try debug.start()
        startMCP(hub: hub, mixer: mixer)

        isServing = true
        hub.record(FlightDraft(kind: .auto, source: .system, text: simMode ? "Booth Brain started (simulators)" : "Booth Brain started"))
        log.info("Booth Brain '\(cfg.brainName)' up ws=\(cfg.port) http=127.0.0.1:\(cfg.httpPort) sim=\(simMode) pairing=\(pairingCode)")
    }

    /// Optional extra: a failure here is logged and never stops the booth from starting.
    private func startMCP(hub: Hub, mixer: MixerService) {
        guard config.mcp.enabled else { return }
        if (config.mcp.token ?? "").count < MCPEndpoint.minTokenLength {
            let token = MCPEndpoint.newToken()
            persistRuntimeEdit { $0.mcp.token = token }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let source = BrainMCPSource(brainName: config.brainName, simulated: simMode, hub: hub, mixer: mixer)
        guard let server = MCPServer(config: config.mcp, source: source, version: version) else { return }
        do {
            try server.start()
            mcp = server
        } catch {
            log.warn("mcp not started port=\(config.mcp.port) error=\(errorCode(error))")
        }
    }

    /// Tears down whatever is up. Talkback first (closes and force-mutes with read-back), then listeners (awaited).
    private func teardown() async {
        guard isRunning else { return }
        isServing = false
        // A boot that failed part-way: stop what it started (talkback before the mixer it mutes through).
        let partial = bootCleanup
        bootCleanup = []
        for stop in partial.reversed() { await stop() }
        await services?.talkback.shutdown()
        await server?.stop()
        await debug?.stop()
        await mcp?.stop()
        if let s = services {
            s.switcher.stop(); s.plan.stop(); s.lighting.stop(); s.presentation.stop()
            s.listen.stop(); s.talkbackSink.stop(); s.mixer.stop()
        }
        simX32?.stop(); simPP?.stop(); simLighting?.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        server = nil; debug = nil; mcp = nil; simX32 = nil; simPP = nil; simLighting = nil; activity = nil
        services = nil; router = nil; hub = nil
        isRunning = false
        log.info("Booth Brain stopped")
    }

    /// Runtime edits (Lightkey pins, Live strips) without a restart: applied to the file as it is on disk (never the
    /// CLI overrides held in memory) and to the running config. Skipped, logged, when the file is missing or broken.
    private let persistLock = SimpleLock()
    func persistRuntimeEdit(_ edit: (inout BrainConfig) -> Void) {
        persistLock.lock(); defer { persistLock.unlock() }
        let url = configURL
        if var disk = BrainConfig.loadExisting(from: url) {
            edit(&disk)
            disk.save(to: url)
        }
        var live = config
        edit(&live)
        config = live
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

/// FIFO async mutex: start/shutdown/apply never interleave.
final class AsyncMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if locked { waiters.append(c); lock.unlock() } else { locked = true; lock.unlock(); c.resume() }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty { locked = false; lock.unlock(); return }
        let next = waiters.removeFirst()
        lock.unlock()
        next.resume()
    }
}
