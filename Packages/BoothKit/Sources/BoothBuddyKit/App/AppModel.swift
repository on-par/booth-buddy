// The single source of truth for the iPhone UI. FROZEN public surface (coordinator). LANE J owns the bodies.
// Screens read AppModel from the environment and never touch Net or Audio directly.
// UI state comes only from Brain messages: "on air" shows only on a confirmed ptt.state `open`.
import Foundation
import Observation
import BoothProtocol
import BoothSupport

public enum ConnectionState: Equatable, Sendable {
    case searching
    case connecting
    case connected(name: String)
    case needsPairing
    case offline(reason: String)

    public var isConnected: Bool { if case .connected = self { return true }; return false }
}

public enum PTTUIState: Equatable, Sendable {
    case idle
    case opening
    case onAir
    case closing
    case denied(PTTDenyReason)
}

public struct DiscoveredBrain: Equatable, Sendable, Identifiable, Hashable {
    public var id: String { name + "|" + (host ?? "") + ":\(port ?? 0)" }
    public var name: String
    /// Bonjour service name (when discovered) or nil for a manual host.
    public var serviceName: String?
    public var host: String?
    public var port: UInt16?
    public init(name: String, serviceName: String? = nil, host: String? = nil, port: UInt16? = nil) {
        self.name = name; self.serviceName = serviceName; self.host = host; self.port = port
    }
}

public enum MicPermission: Equatable, Sendable { case undetermined, granted, denied }

public struct AppAlert: Equatable, Sendable, Identifiable {
    public var id: String
    public var level: AlertLevel
    public var text: String
    public var ts: Int64
    public init(id: String = UUID().uuidString, level: AlertLevel, text: String, ts: Int64 = nowMs()) {
        self.id = id; self.level = level; self.text = text; self.ts = ts
    }
}

@Observable
public final class AppModel {
    // MARK: Connection
    public var connection: ConnectionState = .searching
    public var discovered: [DiscoveredBrain] = []
    public var simMode = false
    /// serverTime - localTime, ms. Add to local time to get Brain time.
    public var clockOffsetMs: Int64 = 0
    /// Shown when the socket drops (e.g. "Disconnected — talkback auto-muted by Booth Brain").
    public var banner: String?

    // MARK: Booth state
    public var snapshot: BoothSnapshot
    public var meters: [Double] = []
    public var config: ClientConfig

    // MARK: Talkback
    public var ptt: PTTState = PTTState()
    public var pttUI: PTTUIState = .idle
    public var selectedTargetId: String = "band"

    // MARK: Listen-in
    public var listen: ListenState = ListenState()
    public var selectedMixId: String = "foh"
    public var listenDelayMs: Int?
    public var outputRouteOK = true
    public var outputRouteName = "iPhone"
    public var micPermission: MicPermission = .undetermined

    // MARK: Comms
    public var chats: [String: [ChatMessage]] = [:]
    public var unread: [String: Int] = [:]
    public var flight: [FlightEntry] = []
    public var alerts: [AppAlert] = []
    public var me: Peer

    /// - Parameter preview: true fills everything from SampleData and never touches the network or audio.
    public init(preview: Bool = false) {
        self.snapshot = SampleData.snapshot()
        self.config = SampleData.clientConfig
        self.me = Peer(clientId: "local", name: "Producer", role: "producer", online: true)
        if preview {
            connection = .connected(name: "Booth Mac")
            simMode = true
            meters = SampleData.mixer.channels.map { $0.muted ? 0 : 0.6 }
            chats = ["booth": SampleData.chat()]
            unread = ["booth": 2]
            flight = SampleData.flight()
            listen = ListenState(active: true, mixId: "foh")
            listenDelayMs = 300
        }
    }

    /// Starts discovery and auto-connect. Call once from the root view.
    public func start() {}

    // MARK: Derived helpers (stable; UI lanes may use freely)

    public var isConnected: Bool { connection.isConnected }
    public var brainName: String { if case .connected(let n) = connection { return n }; return "Booth Brain" }
    /// Brain-clock "now" in epoch ms.
    public var brainNowMs: Int64 { nowMs() + clockOffsetMs }
    public var currentItem: PlanItem? {
        guard let i = snapshot.pco.currentIndex, snapshot.pco.items.indices.contains(i) else { return nil }
        return snapshot.pco.items[i]
    }
    /// Seconds remaining for the current PCO item (negative = over), computed on the Brain clock.
    public func remainingSec(at brainNow: Int64? = nil) -> Int? {
        guard let item = currentItem, let start = snapshot.pco.liveStartMs else { return nil }
        let now = brainNow ?? brainNowMs
        return item.lengthSec - Int((now - start) / 1000)
    }
    public func level(for channel: Int) -> Double {
        guard let i = snapshot.mixer.channels.firstIndex(where: { $0.id == channel }), meters.indices.contains(i) else { return 0 }
        return meters[i]
    }
    public func link(_ id: LinkID) -> LinkStatus? { snapshot.links.first { $0.id == id } }
    public var selectedTarget: TalkTarget? {
        selectedTargetId == "all" ? TalkTarget(id: "all", name: "All", detail: "Every talk target")
            : config.talkTargets.first { $0.id == selectedTargetId }
    }
    public var selectedMix: ListenMix? { config.listenMixes.first { $0.id == selectedMixId } }
    public var onlinePeers: [Peer] { snapshot.presence.filter { $0.online && $0.clientId != me.clientId } }
    public static func dmChannel(_ a: String, _ b: String) -> String { "dm:" + [a, b].sorted().joined(separator: ":") }

    // MARK: Actions (LANE J fills bodies)

    public func toggleMute(channel: Int) {}
    public func advancePCO() {}
    public func previousPCO() {}
    public func takePCOControl() {}
    public func triggerSlide(_ action: SlideAction) {}
    public func sendStageMessage(_ text: String) {}
    public func clearStageMessage() {}
    public func triggerCue(_ id: String) {}
    public func nextCue() {}
    public func setListen(_ on: Bool) {}
    public func selectMix(_ id: String) { selectedMixId = id }
    public func selectTarget(_ id: String) { selectedTargetId = id }
    public func pttPress() {}
    public func pttRelease() {}
    public func requestMicPermission() {}
    public func sendChat(channelId: String, text: String) {}
    public func openChat(_ channelId: String) { unread[channelId] = 0 }
    public func logFlight(kind: FlightLogKind, text: String) {}
    public func exportFlight() async -> URL? { nil }
    public func connect(to brain: DiscoveredBrain) {}
    public func connectManual(host: String, port: UInt16) {}
    public func submitPairingCode(_ code: String) {}
    public func dismissAlert(_ id: String) { alerts.removeAll { $0.id == id } }
    /// Called when the scene leaves .active (releases talkback).
    public func sceneBecameInactive() { pttRelease() }
}
