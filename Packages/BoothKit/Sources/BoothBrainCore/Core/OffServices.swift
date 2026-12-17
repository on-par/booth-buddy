// Devices in mode "off": no network traffic at all. Commands fail with a plain reason; links show disabled.
import Foundation

private func off(_ what: String) -> ServiceError { ServiceError("\(what) is turned off on this Host", code: .unsupported) }

/// Console gate with no console: never confirms anything, so talkback can never open.
public final class NullConsoleGate: TalkbackConsoleGate, @unchecked Sendable {
    public init() {}
    public func forceMute() async -> Bool { false }
    public func preflight(buses: [Int]) async throws { throw TalkbackGateError.consoleOffline }
    public func open(buses: [Int]) async throws { throw TalkbackGateError.consoleOffline }
    public func close() async -> Bool { false }
    public var isStripOpenCached: Bool? { nil }
    public var onUnsafeChange: (() -> Void)?
}

public final class OffMixerService: MixerService, @unchecked Sendable {
    public let gate: TalkbackConsoleGate = NullConsoleGate()
    public init() {}
    public func start(hub: BrainHub) { hub.publish(link: LinkStatus(id: .mixer, status: .disabled, detail: "Mixer off")) }
    public func stop() {}
    public func setMute(channel: Int, muted: Bool) async throws { throw off("Mixer") }
    public func setFader(channel: Int, value: Double) async throws { throw off("Mixer") }
    public func setStrip(_ command: SetStrip) async throws { throw off("Mixer") }
    public var isOnline: Bool { false }
}

public final class OffPresentationService: PresentationService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) {
        hub.publish(link: LinkStatus(id: .propresenter, status: .disabled, detail: "ProPresenter off"))
    }
    public func stop() {}
    public func trigger(_ action: SlideAction) async throws { throw off("ProPresenter") }
    public func setStageMessage(_ text: String, from: String?) async throws { throw off("ProPresenter") }
    public func clearStageMessage() async throws { throw off("ProPresenter") }
}

public final class OffPlanService: PlanService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) { hub.publish(link: LinkStatus(id: .pco, status: .disabled, detail: "Planning Center off")) }
    public func stop() {}
    public func advance(_ direction: Direction) async throws { throw off("Planning Center") }
    public func takeControl() async throws { throw off("Planning Center") }
    public func control(_ action: PCOControlAction, confirmed: Bool) async throws { throw off("Planning Center") }
}

public final class OffLightingService: LightingService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) { hub.publish(link: LinkStatus(id: .lighting, status: .disabled, detail: "Lighting off")) }
    public func stop() {}
    public func trigger(cueId: String) async throws { throw off("Lighting") }
    public func next() async throws { throw off("Lighting") }
    public func previous(by: String) async throws { throw off("Lighting") }
}

public final class OffSwitcherService: SwitcherService, @unchecked Sendable {
    public init() {}
    public func start(hub: BrainHub) { hub.publish(link: LinkStatus(id: .atem, status: .disabled, detail: "Switcher off")) }
    public func stop() {}
}
