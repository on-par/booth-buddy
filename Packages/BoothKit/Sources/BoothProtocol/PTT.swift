// Push-to-talk wire models. FROZEN at contracts-v1.
import Foundation

public enum PTTPhase: String, Codable, Equatable, Sendable {
    case idle, opening, open, closing, fault
}

public enum PTTDenyReason: String, Codable, Equatable, Sendable, CaseIterable {
    case busy
    case notArmed = "not_armed"
    case disabled
    case consoleOffline = "console_offline"
    case mainsRouted = "mains_routed"
    case invalidTarget = "invalid_target"
    case readbackFailed = "readback_failed"
    case notPaired = "not_paired"
    case audioUnavailable = "audio_unavailable"

    /// Plain-words explanation for the phone UI.
    public var plainText: String {
        switch self {
        case .busy: return "Someone else is talking"
        case .notArmed: return "Talkback not armed on Booth Brain"
        case .disabled: return "Talkback is disabled"
        case .consoleOffline: return "Console offline"
        case .mainsRouted: return "Blocked: talkback strip is routed to mains"
        case .invalidTarget: return "Unknown talk target"
        case .readbackFailed: return "Console did not confirm. Not on air"
        case .notPaired: return "Not paired with Booth Brain"
        case .audioUnavailable: return "Brain audio output unavailable"
        }
    }
}

public enum PTTCloseReason: String, Codable, Equatable, Sendable, CaseIterable {
    case released
    case heartbeatLost = "heartbeat_lost"
    case disconnected
    case maxDuration = "max_duration"
    case unsafeRouting = "unsafe_routing"
    case consoleOffline = "console_offline"
    case brainShutdown = "brain_shutdown"
    /// contracts-v2: an operator pressed Kill talkback.
    case operatorKill = "operator_kill"
}

public struct PTTState: Codable, Equatable, Sendable {
    public var state: PTTPhase
    public var holderClientId: String?
    public var holderName: String?
    public var targetId: String?
    public var pressId: String?
    public var openedAtMs: Int64?
    public var maxDurationSec: Int
    public var confirmed: Bool
    public var lastCloseReason: PTTCloseReason?
    public init(state: PTTPhase = .idle, holderClientId: String? = nil, holderName: String? = nil, targetId: String? = nil,
                pressId: String? = nil, openedAtMs: Int64? = nil, maxDurationSec: Int = 30, confirmed: Bool = false,
                lastCloseReason: PTTCloseReason? = nil) {
        self.state = state; self.holderClientId = holderClientId; self.holderName = holderName; self.targetId = targetId
        self.pressId = pressId; self.openedAtMs = openedAtMs; self.maxDurationSec = maxDurationSec
        self.confirmed = confirmed; self.lastCloseReason = lastCloseReason
    }

    /// Lenient: an unknown close reason decodes as nil instead of failing the whole state.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        state = try c.decode(PTTPhase.self, forKey: .state)
        holderClientId = try c.decodeIfPresent(String.self, forKey: .holderClientId)
        holderName = try c.decodeIfPresent(String.self, forKey: .holderName)
        targetId = try c.decodeIfPresent(String.self, forKey: .targetId)
        pressId = try c.decodeIfPresent(String.self, forKey: .pressId)
        openedAtMs = try c.decodeIfPresent(Int64.self, forKey: .openedAtMs)
        maxDurationSec = try c.decode(Int.self, forKey: .maxDurationSec)
        confirmed = try c.decode(Bool.self, forKey: .confirmed)
        if let raw = try c.decodeIfPresent(String.self, forKey: .lastCloseReason) {
            lastCloseReason = PTTCloseReason(rawValue: raw)
            if lastCloseReason == nil { ProtocolDiagnostics.log("debug lenient-decode type=PTTCloseReason raw=\(raw)") }
        }
    }
}
