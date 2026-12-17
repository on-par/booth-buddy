// LANE E. Simulated switcher: PGM/PVW swap every 20 s, running stream/record durations, 1 Hz publish.
import Foundation

public final class SimSwitcherService: SwitcherService, @unchecked Sendable {
    private let queue = DispatchQueue(label: "booth.atem.sim")
    private var timer: DispatchSourceTimer?
    private var hub: BrainHub?
    private var program = 1
    private var preview = 2
    private var startedAt = Date()
    private var ticks = 0
    private let recordStartSec = 42 * 60 + 18   // 42:18, as in the mockup
    private let streamStartSec = 42 * 60 + 5

    public init() {}

    public func start(hub: BrainHub) {
        queue.async { [self] in
            guard timer == nil else { return }
            self.hub = hub
            startedAt = Date(); ticks = 0; program = 1; preview = 2
            hub.publish(link: LinkStatus(id: .atem, status: .sim, detail: "ATEM simulator"))
            publish()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil; hub = nil
        }
    }

    private func tick() {
        ticks += 1
        if ticks % 20 == 0 {
            swap(&program, &preview)
            hub?.record(FlightDraft(kind: .auto, source: .atem, text: "Program: CAM\(program)"))
        }
        publish()
    }

    private func publish() {
        var s = SampleData.atem()
        let elapsed = Int(Date().timeIntervalSince(startedAt))
        s.model = "ATEM Mini Pro ISO"
        s.programInput = program
        s.previewInput = preview
        s.streaming = true
        s.recording = true
        s.streamDurationSec = streamStartSec + elapsed
        s.recordDurationSec = recordStartSec + elapsed
        s.asOfMs = Int64(Date().timeIntervalSince1970 * 1000)
        hub?.publish(atem: s)
    }
}
