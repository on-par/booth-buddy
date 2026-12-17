// Simulated Planning Center plan: nine-item Sunday rundown, advance/previous move the current item.
import Foundation

public final class SimPlanService: PlanService, @unchecked Sendable {
    private let queue = DispatchQueue(label: "boothbrain.simplan")
    private var state = SampleData.pco(current: 1)
    private var hub: BrainHub?

    public init() {}

    public func start(hub: BrainHub) {
        queue.sync {
            self.hub = hub
            hub.publish(link: LinkStatus(id: .pco, status: .sim, detail: "PCO simulator"))
            hub.publish(pco: state)
            hub.publish(team: SampleData.team)
        }
    }

    public func stop() { queue.sync { hub = nil } }

    public func advance(_ direction: Direction) async throws {
        try queue.sync {
            guard let hub else { throw ServiceError("PCO simulator not started") }
            let cur = state.currentIndex ?? 0
            let next = direction == .next ? cur + 1 : cur - 1
            guard next >= 0, next < state.items.count else {
                throw ServiceError(direction == .next ? "Already at the last item" : "Already at the first item")
            }
            for i in state.items.indices {
                state.items[i].status = i < next ? .done : (i == next ? .current : .upcoming)
            }
            state.currentIndex = next
            state.currentItemId = state.items[next].id
            state.liveStartMs = nowMs()
            hub.publish(pco: state)
            hub.record(FlightDraft(kind: .auto, source: .pco, text: "PCO: \(state.items[next].title)"))
        }
    }

    public func takeControl() async throws {}
}
