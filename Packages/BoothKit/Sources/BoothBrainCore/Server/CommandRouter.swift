// The ONE command path. Phones, the Host window (LoopbackLink) and Remote Consoles all land here.
// Pipeline: paired peer -> permission(role -> group) -> confirm gate -> freshness(atMs) -> dedupe
//           -> per-device serial executor -> service call -> ack{ok, code, error} -> flight record with actor.
// No client-supplied OSC address ever reaches a service: every message is a typed command.
import Foundation

/// Role -> permission groups, confirm and freshness rules. Pure values; built from BrainConfig.
public struct CommandPolicy: Sendable {
    public static let allGroups = ["mixer.mics", "mixer.full", "pp.basic", "pp.jump", "pco", "lighting", "listen", "ptt",
                                   "ptt.kill", "chat", "flight", "atem.preview", "atem.cut", "atem.macro", "atem.stream",
                                   "mixer.solo", "mixer.names", "mixer.dca", "mixer.layout", "mixer.processing"]
    /// mixer.processing (trim, low cut, EQ of inputs and aux inputs; never headamps) is console-only by default.
    /// mixer.solo (monitor solo, never the room mix), mixer.names (scribble strips), mixer.dca (DCA mute only, the
    /// phone confirms first) and mixer.layout (Live-tab strip list) were added after v1 for the phone's Audio and Live tabs.
    public static let producerDefault = ["mixer.mics", "pp.basic", "pco", "lighting", "listen", "ptt", "ptt.kill", "chat",
                                         "flight", "atem.preview", "mixer.solo", "mixer.names", "mixer.dca", "mixer.layout"]
    /// Commands older (or further ahead) than this on the Brain clock are refused with stale_command.
    public static let maxCommandAgeMs: Int64 = 2000
    public static let dedupeWindowMs: Int64 = 300

    public var permissions: [String: [String]]
    public var allowMain: Bool
    public var atemArmed: Bool
    /// The talkback strip as (kind, index), e.g. (.ch, 32). Never writable outside TalkbackGuard.
    /// nil when talkback is off (opt-in) or the strip cannot be parsed (the console policy then fails closed).
    public var talkbackStrip: (StripKind, Int)?
    public var micChannels: Set<Int>
    /// False when talkback is off (talkback.enabled false or no strip): presses are refused talkback_disabled.
    public var talkbackActive: Bool

    public init(config: BrainConfig) {
        var perms = ["producer": Self.producerDefault, "console": Self.allGroups]
        for (role, groups) in config.permissions ?? [:] { perms[role.lowercased()] = groups }
        permissions = perms
        allowMain = config.mixer.allowMain
        atemArmed = config.atemMode == .sim || config.atem.controlArmed
        micChannels = Set(config.mixer.channels.map(\.ch))
        talkbackActive = config.talkbackActive
        talkbackStrip = config.talkbackStripPrefix.flatMap(Self.parseStrip)
    }

    /// "/ch/32" -> (.ch, 32), "/auxin/07" -> (.auxin, 7).
    public static func parseStrip(_ prefix: String) -> (StripKind, Int)? {
        let parts = prefix.lowercased().split(separator: "/").map(String.init)
        guard parts.count == 2, let kind = StripKind(rawValue: parts[0]), let n = Int(parts[1]) else { return nil }
        return (kind, n)
    }

    /// Unknown roles act as producer.
    public func groups(forRole role: String) -> [String] {
        permissions[role.lowercased()] ?? permissions["producer"] ?? Self.producerDefault
    }

    /// Within maxCommandAgeMs of the Brain clock either way. Never subtracts the client value, so an
    /// extreme atMs (e.g. Int64.min) is refused instead of trapping on overflow.
    public static func isFresh(_ atMs: Int64?, now: Int64 = nowMs()) -> Bool {
        guard let at = atMs else { return false }
        return at >= now - maxCommandAgeMs && at <= now + maxCommandAgeMs
    }

    public func isTalkbackStrip(_ kind: StripKind, _ index: Int) -> Bool {
        guard let t = talkbackStrip else { return false }
        return t.0 == kind && t.1 == index
    }

    /// The talkback strip's solo switch (X32Solo index).
    public var talkbackSolo: Int? { talkbackStrip.flatMap { X32Solo.index($0.0, $0.1) } }
}

public final class CommandRouter: @unchecked Sendable {
    public let policy: CommandPolicy
    private let hub: Hub
    private let services: BrainServices
    /// Saves a runtime edit (pins, Live strips) to config.json. Called after the service accepted it.
    private let persist: (@escaping @Sendable (inout BrainConfig) -> Void) -> Void
    private let log = Log("Router")

    private let lock = SimpleLock()
    private var lanes: [String: SerialLane] = [:]
    private var recentKeys: [String: Int64] = [:]
    private var recentIds: [String: Int64] = [:]
    private var pendingTouch: [String: (SetStrip, String?)] = [:]
    /// Main LR arm per client id: last arm or Main LR write (monotonic ms). Expires after MixerArmMain.idleTimeoutMs.
    private var mainArmed: [String: Int64] = [:]

    public init(hub: Hub, services: BrainServices, policy: CommandPolicy,
                persist: @escaping (@escaping @Sendable (inout BrainConfig) -> Void) -> Void = { _ in
                    Log("Router").debug("runtime edit not saved reason=no_persist")
                }) {
        self.hub = hub; self.services = services; self.policy = policy; self.persist = persist
    }

    /// One parsed command: what it needs and what it does.
    private struct Spec {
        var group: String?
        var device: String?
        var needsConfirm = false
        var confirmed: Bool?
        /// Guarded commands must carry atMs.
        var guarded = false
        var atMs: Int64?
        var dedupeKey: String?
        var flight: (FlightSource, String)?
        var op: (() async throws -> Void)?
    }

    // MARK: Entry point

    public func route(_ env: ClientEnvelope, from peer: Peer) {
        let id = env.id
        switch env.message {
        case .hello:
            return
        case .ping(let p):
            reply(.pong(Pong(n: p.n, serverTimeMs: nowMs())), to: peer)
            return
        case .unknown(let t):
            log.debug("unknown message client=\(peer.clientId.prefix(8)) type=\(t)")
            ack(id, peer, code: .unknownType, error: "unknown_type")
            return
        default:
            break
        }
        guard let spec = makeSpec(env.message, peer: peer, id: id) else { return }

        if let g = spec.group, !policy.groups(forRole: peer.role).contains(g) {
            return refuse(id, peer, env.message, .notPermitted, "Not permitted for role \(peer.role)")
        }
        if spec.needsConfirm && spec.confirmed != true {
            return refuse(id, peer, env.message, .confirmRequired, "Confirm required")
        }
        if spec.guarded || spec.atMs != nil {
            guard CommandPolicy.isFresh(spec.atMs) else {
                return refuse(id, peer, env.message, .staleCommand, "Command too old; not sent")
            }
        }
        if isDuplicate(spec: spec, id: id, peer: peer) {
            log.debug("deduped type=\(env.message.type) client=\(peer.clientId.prefix(8))")
            return ack(id, peer, ok: true, code: .deduped)
        }
        guard let op = spec.op else { return }
        let label = env.message.type
        let message = env.message
        let run: () async -> Void = { [weak self] in
            guard let self else { return }
            // Re-check freshness when the lane reaches it: a command queued behind slow writes must not run late (C3).
            if (spec.guarded || spec.atMs != nil) && !CommandPolicy.isFresh(spec.atMs) {
                self.forget(spec: spec, id: id, peer: peer)
                return self.refuse(id, peer, message, .staleCommand, "Command too old; not sent")
            }
            do {
                try await op()
                self.ack(id, peer, ok: true)
                if let (src, text) = spec.flight {
                    self.hub.record(FlightDraft(kind: .auto, source: src, text: text, author: peer.name))
                }
            } catch {
                let se = error as? ServiceError
                self.log.warn("command failed op=\(label) client=\(peer.clientId.prefix(8)) code=\(se?.code?.rawValue ?? errorCode(error))")
                // A failed command must not swallow a corrected retry as "deduped".
                self.forget(spec: spec, id: id, peer: peer)
                self.ack(id, peer, code: se?.code, error: se?.message ?? errorCode(error))
            }
        }
        if let device = spec.device { lane(device).run(run) } else { Task { await run() } }
    }

    // MARK: Command table

    private func makeSpec(_ m: ClientMessage, peer: Peer, id: String?) -> Spec? {
        let s = services
        var spec = Spec()
        switch m {
        case .hello, .ping, .unknown:
            return nil

        // Mixer
        case .mixerSetMute(let c):
            if policy.isTalkbackStrip(.ch, c.channel) { refuseLocked(id, peer, m); return nil }
            spec.group = "mixer.mics"; spec.device = "mixer"
            spec.op = { try await s.mixer.setMute(channel: c.channel, muted: c.muted) }
        case .mixerSetFader(let c):
            if policy.isTalkbackStrip(.ch, c.channel) { refuseLocked(id, peer, m); return nil }
            spec.group = "mixer.mics"; spec.device = "mixer"
            spec.op = { try await s.mixer.setFader(channel: c.channel, value: c.fader) }
        case .mixerSetStrip(let c):
            if policy.isTalkbackStrip(c.kind, c.index) { refuseLocked(id, peer, m); return nil }
            spec.group = c.kind == .ch && policy.micChannels.contains(c.index) ? "mixer.mics" : "mixer.full"
            // A DCA mute on its own (the Live strips chip) is its own group; DCA faders stay mixer.full.
            if c.kind == .dca && c.fader == nil && c.muted != nil { spec.group = "mixer.dca" }
            spec.device = "mixer"
            spec.atMs = c.atMs
            if c.kind == .main {
                guard policy.allowMain else {
                    refuse(id, peer, m, .notArmed, "Main LR control is disarmed (mixer.allowMain)")
                    return nil
                }
                spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true
                spec.flight = (.mixer, "Main \(c.muted.map { $0 ? "muted" : "unmuted" } ?? "fader")")
                // Per-session arm (mixer.armMain), checked after permission and confirm so those answer first.
                guard permitted(spec, peer, m, id) else { return nil }
                guard c.confirmed == true else {
                    refuse(id, peer, m, .confirmRequired, "Confirm required")
                    return nil
                }
                guard touchMainArm(peer.clientId) else {
                    refuse(id, peer, m, .notArmed, "Arm Main LR first")
                    return nil
                }
                if c.touch == true {
                    // Armed Main LR fader drag: same latest-wins path as other strips, still fresh-checked.
                    guard CommandPolicy.isFresh(c.atMs) else {
                        refuse(id, peer, m, .staleCommand, "Command too old; not sent")
                        return nil
                    }
                    coalesceTouch(c, id: id, peer: peer)
                    return nil
                }
            }
            if c.touch == true && c.kind != .main {
                // Fader drag: latest wins per strip, never queued behind itself.
                guard permitted(spec, peer, m, id) else { return nil }
                if c.atMs != nil && !CommandPolicy.isFresh(c.atMs) {
                    refuse(id, peer, m, .staleCommand, "Command too old; not sent")
                    return nil
                }
                coalesceTouch(c, id: id, peer: peer)
                return nil
            }
            spec.op = { try await s.mixer.setStrip(c) }
        case .mixerSubscribe(let c):
            hub.setLevelsSubscription(clientId: peer.clientId, on: c.levels)
            if let f = c.focus { s.mixer.setFocus(clientId: peer.clientId, strips: f) }
            ack(id, peer, ok: true)
            return nil
        case .mixerInspect(let c):
            // Read-only: any paired client may look at a channel's processing.
            s.mixer.inspect(clientId: peer.clientId, strip: c.strip)
            ack(id, peer, ok: true)
            return nil
        case .mixerSetProcessing(let c):
            if policy.isTalkbackStrip(c.kind, c.index) { refuseLocked(id, peer, m); return nil }
            spec.group = "mixer.processing"; spec.device = "mixer"
            if c.touch == true {
                // Knob turn: latest wins in the service, never queued behind the mixer lane.
                guard permitted(spec, peer, m, id) else { return nil }
                let mixer = s.mixer
                Task { [weak self] in
                    do { try await mixer.setProcessing(c); self?.ack(id, peer, ok: true) } catch {
                        let se = error as? ServiceError
                        self?.ack(id, peer, code: se?.code, error: se?.message ?? errorCode(error))
                    }
                }
                return nil
            }
            spec.op = { try await s.mixer.setProcessing(c) }
        case .mixerArmMain(let c):
            guard permitted(Spec(group: "mixer.full"), peer, m, id) else { return nil }
            if c.armed {
                guard policy.allowMain else {
                    refuse(id, peer, m, .notArmed, "Main LR control is disarmed (mixer.allowMain)")
                    return nil
                }
                lock.lock(); mainArmed[peer.clientId] = MonotonicClock.nowMs(); lock.unlock()
                log.info("main armed client=\(peer.clientId.prefix(8))")
                hub.record(FlightDraft(kind: .auto, source: .mixer, text: "Main LR armed", author: peer.name))
            } else {
                disarmMain(peer.clientId, reason: "client")
            }
            ack(id, peer, ok: true)
            return nil
        case .mixerSetSolo(let c):
            if let tb = policy.talkbackSolo, tb == c.index { refuseLocked(id, peer, m); return nil }
            spec.group = "mixer.solo"; spec.device = "mixer"; spec.dedupeKey = "mixer.solo.\(c.index).\(c.on)"
            spec.op = { try await s.mixer.setSolo(index: c.index, on: c.on) }
        case .mixerClearSolo:
            spec.group = "mixer.solo"; spec.device = "mixer"; spec.dedupeKey = "mixer.clearSolo"
            spec.op = { try await s.mixer.clearSolo() }
        case .mixerRefreshNames:
            // Read-only, on its own lane so a slow console never delays mutes behind it.
            spec.group = "mixer.names"; spec.device = "mixer.read"; spec.dedupeKey = "mixer.refreshNames"
            spec.op = { _ = try await s.mixer.refreshNames() }
        case .mixerRename(let c):
            if policy.isTalkbackStrip(.ch, c.channel) { refuseLocked(id, peer, m); return nil }
            if BrainRuntime.isTalking(s.talkback.currentState.state) {
                refuse(id, peer, m, .talkbackActive, "Talkback is open. Rename after it closes")
                return nil
            }
            spec.group = "mixer.names"; spec.device = "mixer"
            spec.flight = (.mixer, "Ch \(c.channel) renamed")
            spec.op = {
                // Re-checked when the lane runs: talkback may have opened while this waited.
                if BrainRuntime.isTalking(s.talkback.currentState.state) {
                    throw ServiceError("Talkback is open. Rename after it closes", code: .talkbackActive)
                }
                try await s.mixer.rename(channel: c.channel, name: c.name)
            }
        case .mixerSetLiveStrips(let c):
            spec.group = "mixer.layout"; spec.device = "config"
            let persist = self.persist
            let talkback = policy.talkbackStrip
            spec.op = {
                let ids: [String]? = c.strips.isEmpty ? nil : c.strips
                try s.mixer.setLiveStrips(ids)
                let stored = X32MixerService.liveStripsForConfig(ids, talkback: talkback)
                persist { $0.mixer.liveStrips = stored }
            }

        // Presentation
        case .ppTrigger(let c):
            spec.group = "pp.basic"; spec.device = "propresenter"; spec.dedupeKey = "pp.trigger.\(c.action.rawValue)"
            spec.op = { try await s.presentation.trigger(c.action) }
        case .ppStageMessage(let c):
            spec.group = "pp.basic"; spec.device = "propresenter"
            spec.op = { try await s.presentation.setStageMessage(c.text, from: peer.name) }
        case .ppClearStageMessage:
            spec.group = "pp.basic"; spec.device = "propresenter"
            spec.op = { try await s.presentation.clearStageMessage() }
        case .ppTriggerIndex(let c):
            spec.group = "pp.jump"; spec.device = "propresenter"; spec.dedupeKey = "pp.index.\(c.index)"
            spec.flight = (.propresenter, "Slide jump to \(c.index + 1)")
            spec.op = { try await s.presentation.trigger(index: c.index, presentationUUID: c.presentationUUID) }
        case .ppTimer(let c):
            spec.group = "pp.basic"; spec.device = "propresenter"; spec.dedupeKey = "pp.timer.\(c.timerId).\(c.op.rawValue)"
            spec.op = { try await s.presentation.timer(id: c.timerId, op: c.op) }

        // Planning Center
        case .pcoAdvance(let c):
            spec.group = "pco"; spec.device = "pco"; spec.atMs = c.atMs
            spec.dedupeKey = "pco.advance.\(c.direction.rawValue).\(c.expectItemId ?? "-")"
            spec.op = { try await s.plan.advance(c.direction, expectItemId: c.expectItemId) }
        case .pcoTakeControl:
            // Legacy = pco.control{take} without confirm. Never releases.
            spec.group = "pco"; spec.device = "pco"
            spec.op = { try await s.plan.control(.take, confirmed: false) }
        case .pcoControl(let c):
            spec.group = "pco"; spec.device = "pco"
            spec.flight = (.pco, c.action == .take ? "PCO Live control taken" : "PCO Live control released")
            spec.op = { try await s.plan.control(c.action, confirmed: c.confirmed == true) }

        // Lighting
        case .lightingTrigger(let c):
            spec.group = "lighting"; spec.device = "lighting"; spec.dedupeKey = "lighting.cue.\(c.cueId)"
            spec.op = { try await s.lighting.trigger(cueId: c.cueId, by: peer.name) }
        case .lightingNext:
            spec.group = "lighting"; spec.device = "lighting"; spec.dedupeKey = "lighting.next"
            spec.op = { try await s.lighting.next(by: peer.name) }
        case .lightingPrevious:
            spec.group = "lighting"; spec.device = "lighting"; spec.dedupeKey = "lighting.previous"
            spec.op = { try await s.lighting.previous(by: peer.name) }
        case .lightingSetPinned(let c):
            spec.group = "lighting"; spec.device = "config"
            let persist = self.persist
            spec.op = {
                try s.lighting.setPinned(cueId: c.cueId, pinned: c.pinned)
                persist { cfg in
                    if let i = cfg.lighting.cues.firstIndex(where: { $0.id == c.cueId }) {
                        cfg.lighting.cues[i].pinned = c.pinned ? true : nil
                    }
                }
            }

        // Switcher. Every write is not_armed unless atem.controlArmed (the simulator is always armed).
        case .atemSetPreview(let c):
            spec.group = "atem.preview"; spec.device = "atem"
            spec.dedupeKey = "atem.preview.\(c.input)"
            spec.op = { try await s.switcher.setPreview(input: c.input) }
        case .atemSetProgram(let c):
            spec.group = "atem.cut"; spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true; spec.device = "atem"
            spec.atMs = c.atMs; spec.dedupeKey = "atem.program.\(c.input)"
            spec.flight = (.atem, "Program set to input \(c.input)")
            spec.op = { try await s.switcher.setProgram(input: c.input, expectProgram: c.expectProgram) }
        case .atemCut(let c), .atemAuto(let c):
            let isCut: Bool = { if case .atemCut = m { return true }; return false }()
            spec.group = "atem.cut"; spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true; spec.device = "atem"
            spec.atMs = c.atMs; spec.dedupeKey = isCut ? "atem.cut" : "atem.auto"
            spec.flight = (.atem, isCut ? "Cut" : "Auto transition")
            spec.op = isCut
                ? { try await s.switcher.cut(expectProgram: c.expectProgram, expectPreview: c.expectPreview) }
                : { try await s.switcher.auto(expectProgram: c.expectProgram, expectPreview: c.expectPreview) }
        case .atemMacro(let c):
            spec.group = "atem.macro"; spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true; spec.device = "atem"
            spec.atMs = c.atMs; spec.dedupeKey = "atem.macro.\(c.index)"
            spec.flight = (.atem, "Macro \(c.index + 1) run")
            spec.op = { try await s.switcher.runMacro(index: c.index) }
        case .atemStream(let c):
            spec.group = "atem.stream"; spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true; spec.device = "atem"
            spec.atMs = c.atMs; spec.dedupeKey = "atem.stream.\(c.on)"
            spec.flight = (.atem, c.on ? "Stream start" : "Stream stop")
            spec.op = { try await s.switcher.setStreaming(c.on, expectStreaming: c.expectStreaming) }
        case .atemRecord(let c):
            spec.group = "atem.stream"; spec.needsConfirm = true; spec.confirmed = c.confirmed; spec.guarded = true; spec.device = "atem"
            spec.atMs = c.atMs; spec.dedupeKey = "atem.record.\(c.on)"
            spec.flight = (.atem, c.on ? "Record start" : "Record stop")
            spec.op = { try await s.switcher.setRecording(c.on, expectRecording: c.expectRecording) }

        // Talkback. ptt.hb / ptt.end are never gated: closing must always work.
        case .pttBegin(let c):
            guard permitted(Spec(group: "ptt"), peer, m, id) else { return nil }
            s.talkback.begin(clientId: peer.clientId, name: peer.name, pressId: c.pressId, targetId: c.targetId)
            guard policy.talkbackActive else {
                // Talkback is off: the service already sent ptt.denied (detail talkback_disabled).
                refuse(id, peer, m, .talkbackDisabled, "Talkback is off on Booth Brain")
                return nil
            }
            ack(id, peer, ok: true)
            return nil
        case .pttHeartbeat(let c):
            s.talkback.heartbeat(clientId: peer.clientId, pressId: c.pressId, seq: c.seq)
            ack(id, peer, ok: true)
            return nil
        case .pttEnd(let c):
            s.talkback.end(clientId: peer.clientId, pressId: c.pressId)
            ack(id, peer, ok: true)
            return nil
        case .pttKill:
            // Never needs confirm. Only ever closes.
            guard permitted(Spec(group: "ptt.kill"), peer, m, id) else { return nil }
            s.talkback.operatorKill(by: peer.name)
            ack(id, peer, ok: true)
            return nil

        // Audio, comms
        case .listenStart(let c):
            guard permitted(Spec(group: "listen"), peer, m, id) else { return nil }
            reply(.listenState(s.listen.setListener(clientId: peer.clientId, mixId: c.mixId)), to: peer)
            ack(id, peer, ok: true)
            return nil
        case .listenStop:
            reply(.listenState(s.listen.setListener(clientId: peer.clientId, mixId: nil)), to: peer)
            ack(id, peer, ok: true)
            return nil
        case .chatSend(let c):
            guard permitted(Spec(group: "chat"), peer, m, id) else { return nil }
            deliverChat(s.chat.send(from: peer, channelId: c.channelId, text: c.text, clientMsgId: c.clientMsgId))
            ack(id, peer, ok: true)
            return nil
        case .chatHistory(let c):
            let messages = canRead(channel: c.channelId, clientId: peer.clientId) ? s.chat.history(channelId: c.channelId) : []
            reply(.chatHistory(ChatHistory(channelId: c.channelId, messages: messages)), to: peer)
            ack(id, peer, ok: true)
            return nil
        case .flightLog(let c):
            guard permitted(Spec(group: "flight"), peer, m, id) else { return nil }
            hub.record(FlightDraft(kind: c.kind == .issue ? .issue : .moment, source: .producer, text: c.text, author: peer.name))
            ack(id, peer, ok: true)
            return nil
        case .flightList:
            guard permitted(Spec(group: "flight"), peer, m, id) else { return nil }
            reply(.flightList(FlightList(entries: s.flight.today())), to: peer)
            ack(id, peer, ok: true)
            return nil
        case .flightExport:
            guard permitted(Spec(group: "flight"), peer, m, id) else { return nil }
            let day = CommandRouter.dayFormatter.string(from: Date())
            reply(.flightExportData(FlightExportData(format: "csv", filename: "flight-\(day).csv", text: s.flight.exportCSV())), to: peer)
            ack(id, peer, ok: true)
            return nil
        }
        if spec.group?.hasPrefix("atem.") == true && !policy.atemArmed {
            refuse(id, peer, m, .notArmed, "Switcher control is disarmed (atem.controlArmed)")
            return nil
        }
        return spec
    }

    // MARK: Main LR arm

    /// True (and refreshed) when this client armed Main LR within the idle timeout. An expired arm is removed.
    private func touchMainArm(_ clientId: String) -> Bool {
        let now = MonotonicClock.nowMs()
        lock.lock()
        guard let at = mainArmed[clientId] else { lock.unlock(); return false }
        guard now - at < MixerArmMain.idleTimeoutMs else {
            mainArmed[clientId] = nil
            lock.unlock()
            log.info("main disarmed client=\(clientId.prefix(8)) reason=idle")
            return false
        }
        mainArmed[clientId] = now
        lock.unlock()
        return true
    }

    private func disarmMain(_ clientId: String, reason: String) {
        lock.lock(); let was = mainArmed.removeValue(forKey: clientId) != nil; lock.unlock()
        if was { log.info("main disarmed client=\(clientId.prefix(8)) reason=\(reason)") }
    }

    /// A session closed: its Main LR arm and mixer focus end with it.
    public func clientDisconnected(_ clientId: String) {
        disarmMain(clientId, reason: "disconnect")
        services.mixer.clientGone(clientId)
    }

    // MARK: Helpers

    private func permitted(_ spec: Spec, _ peer: Peer, _ m: ClientMessage, _ id: String?) -> Bool {
        guard let g = spec.group, !policy.groups(forRole: peer.role).contains(g) else { return true }
        refuse(id, peer, m, .notPermitted, "Not permitted for role \(peer.role)")
        return false
    }

    private func refuseLocked(_ id: String?, _ peer: Peer, _ m: ClientMessage) {
        refuse(id, peer, m, .lockedTalkback, "Talkback strip is controlled by Booth Brain")
    }

    private func refuse(_ id: String?, _ peer: Peer, _ m: ClientMessage, _ code: AckCode, _ text: String) {
        log.info("refused type=\(m.type) client=\(peer.clientId.prefix(8)) code=\(code.rawValue)")
        ack(id, peer, code: code, error: text)
    }

    private func reply(_ message: ServerMessage, to peer: Peer) { hub.send(message, to: peer.clientId) }

    private func ack(_ id: String?, _ peer: Peer, ok: Bool = false, code: AckCode? = nil, error: String? = nil) {
        guard let id else { return }
        hub.send(.ack(Ack(id: id, ok: ok, error: ok ? nil : (error ?? "failed"), code: code?.rawValue)), to: peer.clientId)
    }

    /// Same command id from the same client (a retry), or the same dedupe key from anyone within 300 ms.
    private func isDuplicate(spec: Spec, id: String?, peer: Peer) -> Bool {
        guard spec.device != nil else { return false }
        let now = MonotonicClock.nowMs()
        lock.lock(); defer { lock.unlock() }
        if recentIds.count > 512 { recentIds = recentIds.filter { now - $0.value < 10_000 } }
        if recentKeys.count > 256 { recentKeys = recentKeys.filter { now - $0.value < CommandPolicy.dedupeWindowMs } }
        if let id {
            let k = peer.clientId + "|" + id
            if let t = recentIds[k], now - t < 10_000 { return true }
            recentIds[k] = now
        }
        if let key = spec.dedupeKey {
            if let t = recentKeys[key], now - t < CommandPolicy.dedupeWindowMs { return true }
            recentKeys[key] = now
        }
        return false
    }

    private func forget(spec: Spec, id: String?, peer: Peer) {
        lock.lock(); defer { lock.unlock() }
        if let id { recentIds[peer.clientId + "|" + id] = nil }
        if let key = spec.dedupeKey { recentKeys[key] = nil }
    }

    private func lane(_ device: String) -> SerialLane {
        lock.lock(); defer { lock.unlock() }
        if let l = lanes[device] { return l }
        let l = SerialLane()
        lanes[device] = l
        return l
    }

    /// Keeps only the newest pending touch value per strip; superseded ones are acked ok/deduped.
    private func coalesceTouch(_ c: SetStrip, id: String?, peer: Peer) {
        let key = "\(c.kind.rawValue)/\(c.index)"
        lock.lock()
        let previous = pendingTouch[key]
        pendingTouch[key] = (c, id)
        lock.unlock()
        if let previous {
            if let pid = previous.1 { ack(pid, peer, ok: true, code: .deduped) }
            return   // a run is already queued; it will pick up the newest value
        }
        let mixer = services.mixer
        lane("mixer").run { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let latest = self.pendingTouch.removeValue(forKey: key)
            self.lock.unlock()
            guard let (cmd, cid) = latest else { return }
            do {
                try await mixer.setStrip(cmd)
                self.ack(cid, peer, ok: true)
            } catch {
                let se = error as? ServiceError
                self.log.debug("touch failed strip=\(key) code=\(se?.code?.rawValue ?? errorCode(error))")
                self.ack(cid, peer, code: se?.code, error: se?.message ?? errorCode(error))
            }
        }
    }

    // MARK: Chat

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "dm:<clientA>:<clientB>" is private to those two clients.
    private static func dmParticipants(_ channelId: String) -> [String]? {
        guard channelId.hasPrefix("dm:") else { return nil }
        let parts = channelId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return [] }
        return [parts[1], parts[2]]
    }

    private func canRead(channel: String, clientId: String) -> Bool {
        guard let who = CommandRouter.dmParticipants(channel) else { return true }
        return who.contains(clientId)
    }

    private func deliverChat(_ msg: ChatMessage) {
        if let who = CommandRouter.dmParticipants(msg.channelId) {
            for c in Set(who) { hub.send(.chatMessage(msg), to: c) }
        } else {
            hub.broadcast(.chatMessage(msg))
        }
    }
}

/// Runs async operations strictly one at a time, in submission order.
final class SerialLane: @unchecked Sendable {
    private let lock = SimpleLock()
    private var tail: Task<Void, Never>?

    func run(_ op: @escaping () async -> Void) {
        lock.lock()
        let prev = tail
        tail = Task {
            await prev?.value
            await op()
        }
        lock.unlock()
    }
}
