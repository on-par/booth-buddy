// Simulated Planning Center plan: nine-item Sunday rundown, advance/previous move the current item.
// PCO Live controller model: nobody at start; the Brain takes and releases it; a debug route sets another person.
import Foundation

public final class SimPlanService: PlanService, DebugRouteProvider, @unchecked Sendable {
    enum Controller: String { case none, me, other }

    static let meId = "sim-brain", meName = "Booth Brain"
    static let otherId = "sim-other", otherName = "Marcus"

    private let queue = DispatchQueue(label: "boothbrain.simplan")
    private var state = SampleData.pco(current: 1)
    private var controller = Controller.none
    private var hub: BrainHub?
    private let log = Log("SimPlan")

    public init() { applyController() }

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
        try await advance(direction, expectItemId: nil)
    }

    public func advance(_ direction: Direction, expectItemId: String?) async throws {
        try queue.sync {
            guard let hub else { throw ServiceError("PCO simulator not started") }
            if let expectItemId, expectItemId != state.currentItemId {
                throw ServiceError("Plan changed; try again", code: .staleState)
            }
            if controller == .other { throw ServiceError("Controlled by \(Self.otherName)", code: .notController) }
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

    /// Legacy pco.takeControl: the take path only, never a toggle.
    public func takeControl() async throws { try await control(.take, confirmed: false) }

    public func control(_ action: PCOControlAction, confirmed: Bool) async throws {
        try queue.sync {
            switch action {
            case .take:
                if controller == .me { return }
                if controller == .other && !confirmed {
                    throw ServiceError("\(Self.otherName) controls PCO Live", code: .confirmRequired)
                }
                setController(.me)
            case .release:
                guard controller == .me else { throw ServiceError("Not the PCO Live controller", code: .notController) }
                setController(.none)
            }
        }
    }

    // MARK: Debug (sim only, loopback)

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        // POST /debug/pco/controller?who=other|none|me
        server.route("POST", "/debug/pco/controller") { [weak self] req in
            guard let self else { return .notFound }
            guard let who = req.query["who"].flatMap(Controller.init(rawValue:)) else {
                return .text("who must be other, none or me", status: 400)
            }
            self.queue.sync { self.setController(who) }
            return DebugRoutes.jsonObject(["ok": true, "who": who.rawValue])
        }
    }

    /// On queue.
    private func setController(_ c: Controller) {
        controller = c
        applyController()
        log.debug("sim controller=\(c.rawValue)")
        hub?.publish(pco: state)
    }

    private func applyController() {
        switch controller {
        case .none: (state.controllerId, state.controllerName) = (nil, nil)
        case .me: (state.controllerId, state.controllerName) = (Self.meId, Self.meName)
        case .other: (state.controllerId, state.controllerName) = (Self.otherId, Self.otherName)
        }
        state.controllerIsMe = controller == .me
        state.canControl = true
    }
}
