// Apply for the Devices tab and the Settings window: save + restart through BrainRuntime, with the talkback rule.
// Apply never closes an open talkback without the operator confirming it first.
import Foundation
import Observation

@MainActor @Observable
public final class ConfigApplier {
    public enum Phase: Equatable { case idle, applying, applied, failed(String) }

    public var phase: Phase = .idle
    /// Set when the Brain refused because talkback is open; the view shows the confirm dialog.
    public var confirmTalkback = false
    private var pending: BrainConfig?

    public init() {}

    /// The config to edit: the running Brain's, else the file the Brain loads.
    public static func editableConfig() -> BrainConfig {
        let rt = BrainRuntime.shared
        return rt.isRunning ? rt.config : BrainConfig.load(from: rt.configURL)
    }

    public func apply(_ config: BrainConfig, confirmed: Bool = false) {
        guard phase != .applying else { return }
        phase = .applying
        Task {
            do {
                switch try await BrainRuntime.shared.apply(config: config, confirmCloseTalkback: confirmed, by: "Host") {
                case .applied:
                    phase = .applied
                case .refusedTalkbackOpen:
                    pending = config
                    confirmTalkback = true
                    phase = .idle
                }
            } catch {
                Log("Devices").warn("apply failed error=\(errorCode(error))")
                phase = .failed(BrainRuntime.shared.lastError ?? errorCode(error))
            }
        }
    }

    public func confirmAndApply() {
        guard let p = pending else { return }
        pending = nil
        apply(p, confirmed: true)
    }

    public func cancelConfirm() { pending = nil }
}

extension BrainConfig {
    /// Copies the Brain-wide keys the Settings window owns. Settings and the Devices tab each keep their own copy,
    /// so each applies only its own keys onto a fresh config and never saves the other's stale values.
    mutating func takeBrainSettings(from o: BrainConfig) {
        brainName = o.brainName; port = o.port; httpPort = o.httpPort
        // talkback.enabled / talkback.strip belong to the Devices tab (Mixer card), not to Settings.
        talkback.maxSeconds = o.talkback.maxSeconds; talkback.armed = o.talkback.armed
        listen.mixes = o.listen.mixes
        mcp = o.mcp
    }

    /// Keeps edits made while the Devices tab was open (phone pins, Live strips): they are saved by the router, so a
    /// draft loaded earlier must not overwrite them. Pins carry over by cue id.
    mutating func takeRuntimeEdits(from o: BrainConfig) {
        mixer.liveStrips = o.mixer.liveStrips
        let pins = Dictionary(o.lighting.cues.map { ($0.id, $0.pinned) }, uniquingKeysWith: { a, _ in a })
        for i in lighting.cues.indices {
            if let p = pins[lighting.cues[i].id] { lighting.cues[i].pinned = p }
        }
    }

    /// Effective Off/Sim/Live for a device id.
    func mode(_ id: String) -> DeviceMode { deviceModes[id] ?? .off }

    /// Writes the per-device mode key and keeps the legacy `sim` flag in step (atem's flag overrides its mode).
    mutating func setMode(_ id: String, _ m: DeviceMode) {
        let isSim = m == .sim
        switch id {
        case "mixer": mixer.mode = m; sim.mixer = isSim
        case "propresenter": propresenter.mode = m; sim.propresenter = isSim
        case "pco": pco.mode = m; sim.pco = isSim
        case "lighting": lighting.mode = m; sim.lighting = isSim
        case "atem":
            sim.atem = isSim
            switch m {
            case .sim: atem.mode = .sim
            case .off: atem.mode = .off
            case .live: if atem.mode != .bridge { atem.mode = .native }
            }
        case "audio":
            sim.audio = isSim
            audio.mode = m == .sim ? .sim : (m == .off ? .off : .device)
        default:
            Log("Devices").warn("set mode ignored device=\(id)")
        }
    }
}
