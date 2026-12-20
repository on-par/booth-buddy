// The console's single source of truth. Reduces ServerMessages from a ConsoleLink and exposes actions.
// Views read ConsoleStore only; they never call a service. Main actor.
import Foundation
import Observation

public struct ConsoleAlert: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let level: AlertLevel
    public let text: String
    public let at: Date
}

@MainActor
@Observable
public final class ConsoleStore {
    public enum Connection: Equatable {
        case connecting
        case live
        case disconnected(String)
        case rejected(HelloRejectReason)
    }

    public let link: ConsoleLink
    public private(set) var connection: Connection = .connecting
    public private(set) var welcome: Welcome?
    public private(set) var snapshot = BoothSnapshot()
    /// mixer.meters, aligned to snapshot.mixer.channels.
    public private(set) var meters: [Double] = []
    public private(set) var levels = MixerLevels()
    public private(set) var chats: [String: [ChatMessage]] = [:]
    /// New messages per channel from others while that channel was not the one shown in Comms.
    public private(set) var unread: [String: Int] = [:]
    /// The chat channel the Comms panel is showing (its messages never count as unread).
    @ObservationIgnored public var openChatId: String?
    public private(set) var flight: [FlightEntry] = []
    public private(set) var alerts: [ConsoleAlert] = []
    /// Last time each message area updated ("mixer", "pp", "pco", "atem", "lighting", "devices", ...). For stale dimming.
    public private(set) var updatedAt: [String: Date] = [:]
    /// Last ack per command type, for panels that show the result of their last action.
    public private(set) var lastAck: [String: Ack] = [:]

    @ObservationIgnored private var pending: [String: CheckedContinuation<Ack, Never>] = [:]
    @ObservationIgnored private var procPending: [String: MixerSetProcessing] = [:]
    @ObservationIgnored private var procLastSend: [String: Int64] = [:]
    @ObservationIgnored private var procScheduled: Set<String> = []
    @ObservationIgnored private let log = Log("ConsoleStore")
    private static let ackTimeoutMs = 5000

    public init(link: ConsoleLink) {
        self.link = link
        link.onEvent = { [weak self] e in MainActor.assumeIsolated { self?.handle(e) } }
    }

    public func start() { link.start() }
    public func stop() { link.stop() }

    // MARK: Derived

    public var isConnected: Bool { connection == .live }
    public var isLocalHost: Bool { link.isLocalHost }
    public var brainName: String { welcome?.brainName ?? "Booth Brain" }
    public var simMode: Bool { welcome?.simMode ?? false }
    public var permissions: Set<String> { Set(welcome?.permissions ?? []) }
    public var onAir: Bool { snapshot.ptt.state == .open && snapshot.ptt.confirmed }
    public var devices: [DeviceStatus] { snapshot.devices ?? [] }
    public var strips: [MixerStrip] { snapshot.strips ?? [] }

    /// Permission group check (e.g. "atem.cut"). Unknown until welcome: false.
    public func can(_ group: String) -> Bool { permissions.contains(group) }

    /// Brain-clock now, for atMs on guarded commands.
    public func brainNowMs() -> Int64 { nowMs() + link.clockOffsetMs }

    /// true when `area` has not updated for `seconds` (or never). Disconnected = always stale.
    public func isStale(_ area: String, after seconds: TimeInterval = 10) -> Bool {
        guard isConnected, let t = updatedAt[area] else { return true }
        return Date().timeIntervalSince(t) > seconds
    }

    // MARK: Commands (no offline queue: disconnected = immediate failure)

    /// Sends a command and waits for its ack (5 s). Never queues.
    @discardableResult
    public func perform(_ message: ClientMessage) async -> Ack {
        let id = "c-" + UUID().uuidString.prefix(12)
        guard isConnected else {
            log.debug("command refused type=\(message.type) reason=disconnected")
            return record(Ack(id: id, ok: false, error: "Not connected to the Host", code: "disconnected"), message)
        }
        let ack: Ack = await withCheckedContinuation { c in
            pending[id] = c
            link.send(message, id: id)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.ackTimeoutMs)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let c = self.pending.removeValue(forKey: id) else { return }
                    self.log.warn("ack timeout type=\(message.type) id=\(id)")
                    c.resume(returning: Ack(id: id, ok: false, error: "No reply from the Host", code: "timeout"))
                }
            }
        }
        return record(ack, message)
    }

    /// Fire-and-forget (fader drags). Dropped when disconnected.
    public func send(_ message: ClientMessage) {
        guard isConnected else { return }
        link.send(message, id: nil)
    }

    private func record(_ ack: Ack, _ message: ClientMessage) -> Ack {
        lastAck[message.type] = ack
        if !ack.ok && ack.code != AckCode.confirmRequired.rawValue {
            push(.warn, "\(message.type): \(ack.error ?? ack.code ?? "failed")")
        }
        return ack
    }

    // MARK: Convenience actions used by several panels

    public func killTalkback() async { await perform(.pttKill) }
    public func setMute(channel: Int, muted: Bool) async { await perform(.mixerSetMute(SetMute(channel: channel, muted: muted))) }
    public func slide(_ action: SlideAction) async { await perform(.ppTrigger(PPTrigger(action: action))) }
    public func stageMessage(_ text: String) async {
        if text.isEmpty { await perform(.ppClearStageMessage) } else { await perform(.ppStageMessage(StageMessage(text: text))) }
    }
    public func advancePlan(_ direction: Direction) async {
        await perform(.pcoAdvance(PCOAdvance(direction: direction, expectItemId: snapshot.pco.currentItemId, atMs: brainNowMs())))
    }
    public func fireCue(_ cueId: String) async { await perform(.lightingTrigger(LightingTrigger(cueId: cueId))) }
    /// Remembered so a reconnect or Apply (new Hub) re-subscribes; otherwise meters freeze while looking live.
    @ObservationIgnored private var wantsLevels = false
    @ObservationIgnored private var wantsFocus: [String]?
    @ObservationIgnored private var inspectedStrip: String?
    public func subscribeLevels(_ on: Bool, focus: [String]? = nil) {
        wantsLevels = on
        if let focus { wantsFocus = focus.isEmpty ? nil : focus }
        send(.mixerSubscribe(MixerSubscribe(levels: on, focus: focus)))
    }

    /// Knob / curve drags stream at most every 40 ms per control (latest wins); the release is sent and acked.
    public func setProcessing(_ cmd: MixerSetProcessing) {
        let key = "\(cmd.kind.rawValue)/\(cmd.index)|\(cmd.control.rawValue)|\(cmd.band ?? 0)"
        guard cmd.touch == true else {
            procPending[key] = nil
            Task { await perform(.mixerSetProcessing(cmd)) }
            return
        }
        procPending[key] = cmd
        let now = MonotonicClock.nowMs()
        let wait = 40 - (now - (procLastSend[key] ?? 0))
        if wait <= 0 { flushProcessing(key); return }
        guard procScheduled.insert(key).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wait))) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.procScheduled.remove(key)
                self.flushProcessing(key)
            }
        }
    }

    private func flushProcessing(_ key: String) {
        guard let cmd = procPending.removeValue(forKey: key) else { return }
        procLastSend[key] = MonotonicClock.nowMs()
        send(.mixerSetProcessing(cmd))
    }
    public func requestFlight() { send(.flightList) }
    /// Processing the Brain has read for a strip, if any.
    public func processing(_ kind: StripKind, _ index: Int) -> MixerProcessing? {
        snapshot.processing?.first { $0.kind == kind && $0.index == index }
    }
    /// Tells the Brain which strip the channel inspector shows (nil = none).
    public func inspect(_ strip: MixerStrip?) {
        inspectedStrip = strip.map { "\($0.kind.rawValue)/\($0.index)" }
        send(.mixerInspect(MixerInspect(strip: inspectedStrip)))
    }
    public func sendChat(_ text: String, channelId: String = "booth") async {
        await perform(.chatSend(ChatSend(channelId: channelId, text: text, clientMsgId: UUID().uuidString)))
    }
    /// "dm:<a>:<b>" with this console, the same id the phones and ChatStore use.
    public func dmChannel(with clientId: String) -> String { ChatStore.dmChannelId(link.clientId, clientId) }
    /// Shows a channel: clears its unread count and loads its history (DMs are not loaded on welcome).
    public func openChat(_ channelId: String) {
        openChatId = channelId
        unread[channelId] = 0
        send(.chatHistory(ChatHistoryRequest(channelId: channelId)))
    }
    public func dismissAlert(_ id: UUID) { alerts.removeAll { $0.id == id } }

    // MARK: Reduce

    private func handle(_ e: ConsoleLinkEvent) {
        switch e {
        case .connecting:
            if connection != .live { connection = .connecting }
        case .welcome(let w):
            welcome = w
            snapshot = w.snapshot
            connection = .live
            let now = Date()
            for k in ["mixer", "pp", "pco", "atem", "lighting", "devices", "ptt", "links"] { updatedAt[k] = now }
            link.send(.flightList, id: nil)
            link.send(.chatHistory(ChatHistoryRequest(channelId: "booth")), id: nil)
            if let open = openChatId, open != "booth" { link.send(.chatHistory(ChatHistoryRequest(channelId: open)), id: nil) }
            if wantsLevels { link.send(.mixerSubscribe(MixerSubscribe(levels: true, focus: wantsFocus)), id: nil) }
            if let s = inspectedStrip { link.send(.mixerInspect(MixerInspect(strip: s)), id: nil) }
        case .message(let m):
            reduce(m)
        case .disconnected(let reason):
            connection = .disconnected(reason)
            failPending("Disconnected from the Host")
        case .rejected(let r):
            connection = .rejected(r)
            failPending("Pairing rejected")
        }
    }

    private func failPending(_ text: String) {
        let all = pending
        pending.removeAll()
        for (id, c) in all { c.resume(returning: Ack(id: id, ok: false, error: text, code: "disconnected")) }
    }

    private func touch(_ area: String) { updatedAt[area] = Date() }

    private func push(_ level: AlertLevel, _ text: String) {
        alerts.insert(ConsoleAlert(level: level, text: text, at: Date()), at: 0)
        if alerts.count > 20 { alerts.removeLast(alerts.count - 20) }
    }

    private func reduce(_ m: ServerMessage) {
        switch m {
        case .welcome(let w): handle(.welcome(w))
        case .helloRejected(let r): handle(.rejected(r.reason))
        case .pong: break
        case .ack(let a):
            if let c = pending.removeValue(forKey: a.id) { c.resume(returning: a) }
        case .mixerState(let s): snapshot.mixer = s; touch("mixer")
        case .mixerMeters(let s): meters = s.l; touch("meters")
        case .mixerStrips(let s): snapshot.strips = s.strips; touch("mixer")
        case .mixerLevels(let l): levels = l; touch("levels")
        case .mixerProcessing(let l): snapshot.processing = l.strips; touch("processing")
        case .ppThumbnail(let t): snapshot.ppThumbnail = t.jpeg == nil ? nil : t; touch("ppThumb")
        case .ppState(let s): snapshot.pp = s; touch("pp")
        case .pcoState(let s): snapshot.pco = s; touch("pco")
        case .teamState(let s): snapshot.team = s; touch("pco")
        case .atemState(let s): snapshot.atem = s; touch("atem")
        case .lightingState(let s): snapshot.lighting = s; touch("lighting")
        case .links(let l): snapshot.links = l.links; touch("links")
        case .devicesState(let d): snapshot.devices = d.devices; touch("devices")
        case .presence(let p): snapshot.presence = p.peers
        case .listenState: break
        case .pttState(let s): snapshot.ptt = s; touch("ptt")
        case .pttDenied(let d): push(.warn, "Talkback denied: \(d.reason.plainText)")
        case .chatMessage(let msg):
            var list = chats[msg.channelId] ?? []
            guard !list.contains(where: { $0.id == msg.id }) else { break }
            list.append(msg)
            chats[msg.channelId] = list
            if msg.channelId != openChatId && msg.fromClientId != link.clientId { unread[msg.channelId, default: 0] += 1 }
        case .chatHistory(let h): chats[h.channelId] = h.messages
        case .flightEntry(let e):
            guard !flight.contains(where: { $0.id == e.id }) else { break }
            flight.insert(e, at: 0)
        case .flightList(let l): flight = l.entries.sorted { $0.ts > $1.ts }
        case .flightExportData: break
        case .alert(let a): push(a.level, a.text)
        case .unknown(let t): log.debug("ignored message type=\(t)")
        }
    }
}
