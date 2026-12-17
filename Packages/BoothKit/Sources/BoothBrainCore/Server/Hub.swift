// LANE A owns the body. Frozen surface: init(brainName:simMode:clientConfig:flight:), BrainHub conformance,
// snapshot(), clientCount. STUB.
import Foundation

public final class Hub: BrainHub, @unchecked Sendable {
    public let brainName: String
    public let simMode: Bool
    public let clientConfig: ClientConfig
    private let flight: FlightService
    private let q = DispatchQueue(label: "booth.hub")
    private var state = SampleData.snapshot()

    public init(brainName: String, simMode: Bool, clientConfig: ClientConfig, flight: FlightService) {
        self.brainName = brainName; self.simMode = simMode; self.clientConfig = clientConfig; self.flight = flight
    }

    public func snapshot() -> BoothSnapshot { q.sync { state } }
    public var clientCount: Int { 0 }

    public func publish(mixer: MixerState) { q.async { self.state.mixer = mixer } }
    public func publish(meters: [Double]) {}
    public func publish(pp: PPState) { q.async { self.state.pp = pp } }
    public func publish(pco: PCOState) { q.async { self.state.pco = pco } }
    public func publish(team: TeamState) { q.async { self.state.team = team } }
    public func publish(atem: ATEMState) { q.async { self.state.atem = atem } }
    public func publish(lighting: LightingState) { q.async { self.state.lighting = lighting } }
    public func publish(link: LinkStatus) {}
    public func publish(ptt: PTTState) { q.async { self.state.ptt = ptt } }
    public func record(_ draft: FlightDraft) { _ = flight.append(draft) }
    public func alert(_ level: AlertLevel, _ text: String) {}
    public func send(_ message: ServerMessage, to clientId: String) {}
    public func sendBinary(_ data: Data, to clientId: String) {}
    public func broadcast(_ message: ServerMessage) {}
}
