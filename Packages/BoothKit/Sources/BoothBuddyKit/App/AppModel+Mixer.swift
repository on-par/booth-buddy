// Banked mixer state and commands for the Audio tab's Mixer surface.
// Every write is a typed mixer.setStrip through the Brain's CommandRouter and X32WritePolicy; nothing here builds an
// OSC address. Faders stream touch values at most every 40 ms (25 Hz), then send the exact final value on release
// (read back by the Brain). The local value is shown while dragging and for a short echo window after release; a
// refused write snaps the thumb back to the board value with an amber notice.
import Foundation
import BoothProtocol
import BoothSupport

extension AppModel {
    static let faderSendGapMs: Int64 = 40
    static let faderEchoHoldMs = 400
    static let levelsStaleMs: Int64 = 3000
    /// Background grace before an armed Main LR disarms.
    static let backgroundDisarmSec = 3.0
    static let talkbackSetupText = "Set up a talkback channel in BoothBrain Devices on Mac"

    // MARK: Talkback opt-in

    /// False when the Brain says talkback is off (opt-in, no strip). A Brain that predates opt-in counts as on.
    public var talkbackConfigured: Bool { config.talkbackEnabled ?? true }

    /// Tapping Hold to Talk while talkback is not set up.
    public func showTalkbackSetup() {
        Haptics.light()
        showNotice(Self.talkbackSetupText)
    }

    // MARK: Strips

    /// The strip as the Brain reports it, or a default ("Ch 05", unmuted unknown) before mixer.strips arrives.
    public func mixerStrip(_ kind: StripKind, _ index: Int) -> MixerStrip {
        if let s = snapshot.strips?.first(where: { $0.kind == kind && $0.index == index }) { return s }
        if kind == .ch, let c = snapshot.mixer.channels.first(where: { $0.id == index }) {
            return MixerStrip(kind: .ch, index: index, name: c.name, muted: c.muted, fader: c.fader)
        }
        if kind == .dca, let d = snapshot.mixer.dcas?.first(where: { $0.id == index }) {
            return MixerStrip(kind: .dca, index: index, name: d.name, muted: d.muted, fader: d.fader)
        }
        return MixerStrip(kind: kind, index: index, name: Self.defaultStripName(kind, index), muted: false, fader: 0)
    }

    static func defaultStripName(_ kind: StripKind, _ index: Int) -> String {
        switch kind {
        case .ch: return String(format: "Ch %02d", index)
        case .auxin: return String(format: "Aux %02d", index)
        case .bus: return String(format: "Bus %02d", index)
        case .dca: return "DCA \(index)"
        case .main: return "Main LR"
        case .mutegroup: return "Mute \(index)"
        }
    }

    public var mainStrip: MixerStrip { mixerStrip(.main, 1) }

    /// The talkback strip, locked by the Brain (only while talkback is on).
    public func isLockedTalkback(_ s: MixerStrip) -> Bool { s.locked == true && s.kind != .main }

    /// Connected with the console reachable. Otherwise the mixer dims and ignores touches.
    public var mixerLive: Bool { isConnected && mixerOnline }

    /// Permission group the Brain checks for a write (mirrors CommandRouter).
    private func group(_ kind: StripKind, _ index: Int, fader: Bool) -> String {
        if kind == .ch, snapshot.mixer.channels.contains(where: { $0.id == index }) { return "mixer.mics" }
        if kind == .dca && !fader { return "mixer.dca" }
        return "mixer.full"
    }

    public func canMute(_ s: MixerStrip) -> Bool {
        guard mixerLive, !isLockedTalkback(s) else { return false }
        if s.kind == .main { return mainArmed && can("mixer.full") }
        return can(group(s.kind, s.index, fader: false))
    }

    public func canFader(_ s: MixerStrip) -> Bool {
        guard mixerLive, !isLockedTalkback(s), s.kind != .mutegroup else { return false }
        if s.kind == .main { return mainArmed && can("mixer.full") }
        return can(group(s.kind, s.index, fader: true))
    }

    /// Phones without mixer.full see aux, buses, DCA faders and mute groups read-only.
    public var mixerFullControl: Bool { can("mixer.full") }

    public func soloIndex(_ s: MixerStrip) -> Int? { X32Solo.index(s.kind, s.index) }

    public func isSoloed(_ s: MixerStrip) -> Bool { soloIndex(s).map(solos.contains) ?? false }

    public func canSolo(_ s: MixerStrip) -> Bool {
        mixerLive && !isLockedTalkback(s) && soloIndex(s) != nil && can("mixer.solo")
    }

    /// Displayed fader position: the local drag value while touching / just released, else the board value.
    public func faderValue(_ s: MixerStrip) -> Double { faderOverrides[s.id] ?? s.fader }

    // MARK: Levels

    /// Meter level 0...1 for a strip, or nil when the console sends no meter for it (DCAs, mute groups, or a Brain
    /// that does not meter aux inputs). Stale levels read 0 (dark).
    public func meterLevel(_ s: MixerStrip) -> Double? {
        let arr: [Double]?
        switch s.kind {
        case .ch: arr = levels.ch
        case .auxin: arr = levels.aux
        case .bus: arr = levels.bus
        case .main: return levelsStale ? 0 : (levels.main.max() ?? 0)
        case .dca, .mutegroup: return nil
        }
        guard let arr else { return nil }
        if levelsStale { return 0 }
        return arr.indices.contains(s.index - 1) ? arr[s.index - 1] : 0
    }

    /// Main L and R (0...1). Dark when stale.
    public var mainLR: (l: Double, r: Double) {
        guard !levelsStale, levels.main.count >= 2 else { return (0, 0) }
        return (levels.main[0], levels.main[1])
    }

    public var anyMuteGroupEngaged: Bool {
        (snapshot.strips ?? []).contains { $0.kind == .mutegroup && $0.muted }
    }

    // MARK: Visibility and focus

    /// The Mixer surface appeared / disappeared. Subscribes to levels with the current bank as focus.
    public func setMixerVisible(_ on: Bool) {
        guard mixerVisible != on else { return }
        mixerVisible = on
        sendMixerSubscription()
    }

    public func selectBank(_ bank: MixerBank) {
        guard bank != mixerBank else { return }
        Haptics.light()
        mixerBank = bank
        mixerPage = 0
        if mixerVisible { sendMixerSubscription() }
    }

    func sendMixerSubscription() {
        guard isConnected else { return }
        let focus = mixerVisible ? mixerBank.stripIds + ["main/1"] : []
        send(.mixerSubscribe(MixerSubscribe(levels: mixerVisible, focus: focus)))
    }

    // MARK: Mute and solo

    /// Single tap in Mixer mode: instant toggle with a light haptic. Main LR goes through confirmMainMute instead.
    public func toggleStripMute(_ s: MixerStrip) {
        guard canMute(s), s.kind != .main else { return }
        Haptics.light()
        send(.mixerSetStrip(SetStrip(kind: s.kind, index: s.index, muted: !s.muted)))
    }

    public func toggleStripSolo(_ s: MixerStrip) {
        guard canSolo(s), let i = soloIndex(s) else { return }
        Haptics.light()
        toggleSolo(i)
    }

    /// Mute group pad. Engaging a critical group is only called after its 1 s hold.
    public func setMuteGroup(_ index: Int, engaged: Bool) {
        let s = mixerStrip(.mutegroup, index)
        guard canMute(s) else { return }
        Haptics.light()
        send(.mixerSetStrip(SetStrip(kind: .mutegroup, index: index, muted: engaged)))
    }

    public func isCriticalMuteGroup(_ index: Int) -> Bool { config.criticalMuteGroups?.contains(index) == true }

    // MARK: Faders

    /// Finger moved: show the value now, send at most every 40 ms (latest wins).
    public func faderChanged(_ s: MixerStrip, to value: Double) {
        let id = s.id
        guard canFader(s), !faderRejected.contains(id) else { return }
        let v = min(1, max(0, value))
        faderOverrides[id] = v
        faderPending[id] = v
        let now = MonotonicClock.nowMs()
        let wait = Self.faderSendGapMs - (now - (faderLastSend[id] ?? 0))
        if wait <= 0 {
            flushFader(s)
        } else if faderScheduled.insert(id).inserted {
            let gen = faderGeneration[id, default: 0]
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wait))) { [weak self] in
                guard let self else { return }
                self.faderScheduled.remove(id)
                guard self.faderGeneration[id, default: 0] == gen else { return }
                self.flushFader(s)
            }
        }
    }

    private func flushFader(_ s: MixerStrip) {
        let id = s.id
        guard let v = faderPending.removeValue(forKey: id) else { return }
        faderLastSend[id] = MonotonicClock.nowMs()
        var cmd = SetStrip(kind: s.kind, index: s.index, fader: v, touch: true)
        if s.kind == .main { cmd.confirmed = true; cmd.atMs = brainNowMs; extendMainArm() }
        send(.mixerSetStrip(cmd)) { [weak self] a in
            guard let self, !a.ok else { return }
            self.faderRefused(s, a)
        }
    }

    /// Finger up: cancel any queued touch value and send the exact final value (read back by the Brain).
    public func faderEnded(_ s: MixerStrip, at value: Double) {
        let id = s.id
        faderGeneration[id, default: 0] += 1
        faderPending[id] = nil
        if faderRejected.remove(id) != nil {
            faderOverrides[id] = nil
            return
        }
        guard canFader(s) else {
            faderOverrides[id] = nil
            return
        }
        let v = min(1, max(0, value))
        faderOverrides[id] = v
        let gen = faderGeneration[id, default: 0]
        var cmd = SetStrip(kind: s.kind, index: s.index, fader: v, touch: false)
        if s.kind == .main { cmd.confirmed = true; cmd.atMs = brainNowMs; extendMainArm() }
        send(.mixerSetStrip(cmd)) { [weak self] a in
            guard let self else { return }
            if !a.ok {
                self.faderRefused(s, a)
                self.faderRejected.remove(id)
                return
            }
            // Brief local echo suppression, then show the board value again.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.faderEchoHoldMs)) { [weak self] in
                guard let self, self.faderGeneration[id, default: 0] == gen else { return }
                self.faderOverrides[id] = nil
            }
        }
    }

    /// A refused fader write: drop the local value (the thumb snaps back to the board) and say why, once per drag.
    private func faderRefused(_ s: MixerStrip, _ a: Ack) {
        let id = s.id
        guard !faderRejected.contains(id) else { return }
        faderRejected.insert(id)
        faderOverrides[id] = nil
        faderPending[id] = nil
        log.info("fader write refused strip=\(id) code=\(a.code ?? "none")")
        Haptics.error()
        let why = Self.plainText(code: a.code.flatMap(AckCode.init(rawValue:)), type: "mixer.setStrip", error: a.error)
        showNotice("Fader not changed. \(why)")
        if s.kind == .main, a.code == AckCode.notArmed.rawValue { mainArmedUntil = nil }
    }

    // MARK: Main LR

    public var mainAllowed: Bool { config.allowMain == true }
    public var mainArmed: Bool { (mainArmedUntil.map { $0 > Date() }) ?? false }

    /// After the 1.5 s hold. The Brain owns the arm; the phone mirrors its 15 s idle timer.
    public func armMain() {
        guard mainAllowed, mixerLive, can("mixer.full") else { return }
        send(.mixerArmMain(MixerArmMain(armed: true))) { [weak self] a in
            guard let self else { return }
            if a.ok {
                Haptics.heavy()
                self.extendMainArm()
            } else {
                self.log.info("main arm refused code=\(a.code ?? "none")")
                self.mainArmedUntil = nil
                self.showNotice(Self.plainText(code: a.code.flatMap(AckCode.init(rawValue:)), type: "mixer.armMain", error: a.error))
            }
        }
    }

    /// Sheet closed, idle timeout, background or disconnect. Safe to call when not armed.
    public func disarmMain() {
        guard mainArmedUntil != nil else { return }
        mainArmedUntil = nil
        if isConnected { send(.mixerArmMain(MixerArmMain(armed: false))) }
    }

    func extendMainArm() {
        mainArmedUntil = Date().addingTimeInterval(Double(MixerArmMain.idleTimeoutMs) / 1000)
    }

    /// Armed Main LR mute / unmute, sent after the phone's own confirmation.
    public func setMainMuted(_ muted: Bool) {
        let s = mainStrip
        guard canMute(s) else { return }
        Haptics.light()
        extendMainArm()
        send(.mixerSetStrip(SetStrip(kind: .main, index: 1, muted: muted, confirmed: true, atMs: brainNowMs)))
    }

    // MARK: Housekeeping

    /// Called every second from the model's tick.
    func mixerTick() {
        let stale = MonotonicClock.nowMs() - levelsAtMono > Self.levelsStaleMs
        if stale != levelsStale { levelsStale = stale }
        if let until = mainArmedUntil, until <= Date() {
            log.info("main disarmed reason=idle")
            disarmMain()
        }
    }

    /// New session or disconnect: no arm, no local fader values, levels dark.
    func resetMixerSession() {
        mainArmedUntil = nil
        faderOverrides = [:]
        faderPending = [:]
        faderRejected = []
        levelsStale = true
        levels = MixerLevels()
    }

    func scheduleBackgroundDisarm() {
        guard mainArmedUntil != nil else { return }
        backgroundToken += 1
        let token = backgroundToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.backgroundDisarmSec) { [weak self] in
            guard let self, self.backgroundToken == token else { return }
            self.log.info("main disarmed reason=background")
            self.disarmMain()
        }
    }
}
