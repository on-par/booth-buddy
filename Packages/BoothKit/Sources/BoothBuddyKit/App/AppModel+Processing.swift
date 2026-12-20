// Channel processing for the Mixer surface's channel sheet: trim, low cut and the 4-band EQ.
// The sheet tells the Brain which strip it shows (mixer.inspect); the Brain reads it and keeps it fresh. Knob turns
// stream mixer.setProcessing touch values at most every 40 ms (latest wins), then the exact final value on release
// (read back by the Brain). Writes need mixer.processing (console role by default); phones without it see values only.
import Foundation
import BoothProtocol
import BoothSupport

extension AppModel {
    /// Processing the Brain has read for a strip, or nil before the first read.
    public func processing(_ s: MixerStrip) -> MixerProcessing? {
        snapshot.processing?.first { $0.kind == s.kind && $0.index == s.index }
    }

    public func hasProcessing(_ s: MixerStrip) -> Bool {
        X32Processing.supports(s.kind) && !isLockedTalkback(s) && has("mixer.processing")
    }

    public func canEditProcessing(_ s: MixerStrip) -> Bool {
        mixerLive && hasProcessing(s) && can("mixer.processing")
    }

    /// The channel sheet opened (strip) or closed (nil).
    public func inspect(_ s: MixerStrip?) {
        inspectedStrip = s?.id
        guard isConnected else { return }
        send(.mixerInspect(MixerInspect(strip: s?.id)))
    }

    /// After a reconnect: the Brain forgot what this phone was looking at.
    func resendInspect() {
        guard let id = inspectedStrip, isConnected else { return }
        send(.mixerInspect(MixerInspect(strip: id)))
    }

    public func setProcessing(_ s: MixerStrip, _ control: ProcessingControl, band: Int?, value: Double, touch: Bool) {
        guard canEditProcessing(s) else { return }
        let key = "\(s.id)|\(control.rawValue)|\(band ?? 0)"
        let cmd = MixerSetProcessing(kind: s.kind, index: s.index, control: control, band: band, value: value,
                                     touch: touch ? true : nil)
        if !touch {
            procPending[key] = nil
            send(.mixerSetProcessing(cmd)) { [weak self] a in
                guard let self, !a.ok else { return }
                Haptics.error()
                let why = Self.plainText(code: a.code.flatMap(AckCode.init(rawValue:)), type: "mixer.setProcessing", error: a.error)
                self.showNotice("Not changed. \(why)")
            }
            return
        }
        procPending[key] = cmd
        let wait = Self.faderSendGapMs - (MonotonicClock.nowMs() - (procLastSend[key] ?? 0))
        if wait <= 0 { flushProcessing(key) } else if procScheduled.insert(key).inserted {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wait))) { [weak self] in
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
}
