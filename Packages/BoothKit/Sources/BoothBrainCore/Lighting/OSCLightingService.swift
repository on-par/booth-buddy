// Lighting cues over OSC/UDP (fire and forget; no feedback from the console).
import Foundation

public final class OSCLightingService: LightingService, @unchecked Sendable {
    private let config: BrainConfig.Lighting
    private let simulated: Bool
    private let client: UDPClient
    private let log = Log("Lighting")
    private let lock = SimpleLock()
    private weak var hub: BrainHub?
    private var lastCueId: String?
    private var lastSentMs: Int64?

    public init(config: BrainConfig.Lighting, host: String, port: UInt16, simulated: Bool) {
        self.config = config; self.simulated = simulated
        client = UDPClient(host: host, port: port, queue: DispatchQueue(label: "booth.lighting.udp"))
    }

    public func start(hub: BrainHub) {
        lock.lock(); self.hub = hub; lock.unlock()
        client.start()
        hub.publish(link: LinkStatus(id: .lighting, status: simulated ? .sim : .connected,
                                     detail: simulated ? "Lighting simulator" : "last sent only"))
        publishState()
    }

    public func stop() { client.stop() }

    public func trigger(cueId: String) async throws {
        guard let cue = config.cues.first(where: { $0.id == cueId }) else {
            log.warn("unknown cue id=\(cueId)")
            throw ServiceError("Unknown cue")
        }
        let args = (cue.args ?? []).map { OSCArgument.float(Float($0)) }
        client.send(OSCMessage(cue.address, args).encoded())
        sent(cueId: cue.id)
        record("Cue: \(cue.name)")
    }

    public func next() async throws {
        guard let addr = config.nextAddress, !addr.isEmpty else {
            log.warn("next cue unavailable reason=no_address")
            throw ServiceError("Next cue not configured")
        }
        client.send(OSCMessage(addr).encoded())
        lock.lock()
        let cues = config.cues
        var nextId: String?
        if let cur = lastCueId, let i = cues.firstIndex(where: { $0.id == cur }) {
            if i + 1 < cues.count { nextId = cues[i + 1].id } else { nextId = cur }
        } else {
            nextId = cues.first?.id
        }
        lock.unlock()
        sent(cueId: nextId)
        let name = cues.first(where: { $0.id == nextId })?.name ?? "next"
        record("Cue: \(name) (next)")
    }

    private func sent(cueId: String?) {
        lock.lock(); lastCueId = cueId; lastSentMs = nowMs(); lock.unlock()
        publishState()
    }

    private func publishState() {
        lock.lock()
        let s = LightingState(cues: config.cues.map { LightCue(id: $0.id, name: $0.name, subtitle: $0.subtitle) },
                              lastCueId: lastCueId, lastSentMs: lastSentMs, confirmed: false)
        let h = hub
        lock.unlock()
        h?.publish(lighting: s)
    }

    private func record(_ text: String) {
        lock.lock(); let h = hub; lock.unlock()
        h?.record(FlightDraft(kind: .auto, source: .lighting, text: text))
    }
}
