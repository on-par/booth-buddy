// Lighting cues over OSC/UDP, or per cue over an optional send-only MIDI output. Fire and forget: the console never
// confirms, so state is only ever "sent, unconfirmed". Nothing here fires a cue on its own; the optional MIDI monitor
// input only updates `observed`.
import Foundation
import BoothProtocol
import BoothSupport

public final class OSCLightingService: LightingService, DebugRouteProvider, @unchecked Sendable {
    static let dedupeWindowMs: Int64 = 300
    static let noteOffDelayMs: UInt64 = 100
    static let echoWindowMs: Int64 = 500

    private let baseConfig: BrainConfig.Lighting
    private let simulated: Bool
    private let client: UDPClient
    private let simMIDI: SimMIDIOutput?
    private let log = Log("Lighting")
    private let lock = SimpleLock()
    // Guarded by lock.
    private var config: BrainConfig.Lighting
    private weak var hub: BrainHub?
    private var midiOut: LightingMIDIOutput?
    private var monitor: CoreMIDIMonitor?
    private var lastCueId: String?
    private var lastSentMs: Int64?
    private var lastAction: String?
    private var lastSentBy: String?
    private var observed: LightObserved?
    private var lastClaim: (key: String, atMs: Int64)?
    private var recentNotes: [(channel: Int, note: Int, atMs: Int64)] = []

    public init(config: BrainConfig.Lighting, host: String, port: UInt16, simulated: Bool) {
        self.config = config; baseConfig = config; self.simulated = simulated
        simMIDI = simulated ? SimMIDIOutput() : nil
        client = UDPClient(host: host, port: port, queue: DispatchQueue(label: "booth.lighting.udp"))
    }

    public func start(hub: BrainHub) {
        let midi = config.midi
        var out: LightingMIDIOutput? = simMIDI
        var mon: CoreMIDIMonitor?
        if !simulated, midi.enabled {
            if let d = midi.destination, !d.isEmpty { out = CoreMIDIOutput(destinationName: d) }
            if let s = midi.monitorSource, !s.isEmpty {
                mon = CoreMIDIMonitor(sourceName: s) { [weak self] bytes in self?.observe(bytes) }
            }
        }
        lock.lock(); self.hub = hub; midiOut = out; monitor = mon; lock.unlock()
        client.start()
        mon?.start()
        let detail = simulated ? "Lighting simulator" : (midi.enabled ? "last sent only (OSC + MIDI)" : "last sent only")
        hub.publish(link: LinkStatus(id: .lighting, status: simulated ? .sim : .connected, detail: detail))
        publishState()
    }

    public func stop() {
        client.stop()
        lock.lock(); let out = midiOut, mon = monitor; midiOut = nil; monitor = nil; lock.unlock()
        mon?.stop(); out?.stop()
    }

    // MARK: Commands

    public func trigger(cueId: String) async throws { try await fire(cueId: cueId, by: nil) }
    public func trigger(cueId: String, by: String) async throws { try await fire(cueId: cueId, by: by) }
    public func next() async throws { try await step("next", by: nil) }
    public func next(by: String) async throws { try await step("next", by: by) }
    public func previous(by: String) async throws { try await step("previous", by: by) }

    /// Stars / unstars one cue. The router persists the same change to config.json.
    public func setPinned(cueId: String, pinned: Bool) throws {
        lock.lock()
        guard let i = config.cues.firstIndex(where: { $0.id == cueId }) else {
            lock.unlock()
            log.warn("pin refused reason=unknown_cue id=\(cueId)")
            throw ServiceError("Unknown cue")
        }
        config.cues[i].pinned = pinned ? true : nil
        lock.unlock()
        publishState()
    }

    private enum Plan { case osc(String, [OSCArgument]); case midi(MIDIRoute) }
    private struct MIDIRoute { var out: LightingMIDIOutput; var channel: Int; var note: Int }

    private func fire(cueId: String, by: String?) async throws {
        lock.lock(); let cfg = config, out = midiOut; lock.unlock()
        guard let cue = cfg.cues.first(where: { $0.id == cueId }) else {
            log.warn("unknown cue id=\(cueId)")
            throw ServiceError("Unknown cue")
        }
        let plan = try makePlan(cue, cfg, out)
        guard claim("cue.\(cue.id)") else {
            log.debug("deduped cue id=\(cue.id)")
            return
        }
        switch plan {
        case .osc(let address, let args):
            client.send(OSCMessage(address, args).encoded())
        case .midi(let r):
            do { try await sendNote(r) } catch { release("cue.\(cue.id)"); throw error }
        }
        sent(cueId: cue.id, action: "cue", by: by)
        record("Cue: \(cue.name) sent", by: by)
    }

    private func step(_ action: String, by: String?) async throws {
        lock.lock(); let cfg = config; lock.unlock()
        guard let addr = action == "next" ? cfg.nextAddress : cfg.previousAddress, !addr.isEmpty else {
            log.warn("lighting \(action) refused reason=not_configured")
            throw ServiceError("\(action == "next" ? "Next" : "Previous") cue is not configured", code: .unsupported)
        }
        guard claim(action) else {
            log.debug("deduped lighting \(action)")
            return
        }
        client.send(OSCMessage(addr).encoded())
        // The console decides which cue is now live; we never guess.
        sent(cueId: nil, action: action, by: by)
        record("Lighting \(action) sent", by: by)
    }

    private func makePlan(_ cue: BrainConfig.LightCueConfig, _ cfg: BrainConfig.Lighting, _ out: LightingMIDIOutput?) throws -> Plan {
        switch cue.transport ?? "osc" {
        case "osc":
            return .osc(try Self.oscAddress(cue, cfg), (cue.args ?? []).map { .float(Float($0)) })
        case "midi":
            return .midi(try midiRoute(cue, cfg.midi, out))
        default:
            log.warn("cue refused id=\(cue.id) reason=unknown_transport")
            throw ServiceError("Cue \(cue.name) has an unknown transport")
        }
    }

    /// A non-empty raw address always wins; otherwise the Lightkey preset builds it from page + cue name.
    static func oscAddress(_ cue: BrainConfig.LightCueConfig, _ cfg: BrainConfig.Lighting) throws -> String {
        if !cue.address.isEmpty { return cue.address }
        guard cfg.preset == "lightkey" else { throw ServiceError("Cue \(cue.name) has no OSC address") }
        let page = cue.page ?? cfg.page, name = cue.cue ?? cue.name
        // UNVERIFIED on hardware: Lightkey's /live/{page}/cue/{cue}/activate format, and how it matches page and cue
        // names containing spaces or punctuation. Names are sent verbatim; a "/" would split the path, an OSC pattern
        // character (* ? [ ] { } # ,) would match other cues and a control character (NUL) would cut it short, so
        // all of them are refused here too (the importer already rejects them; config.json can be hand-edited).
        func usable(_ s: String) -> Bool {
            !s.isEmpty && !s.contains("/") && !s.contains(where: { LightkeyCatalog.oscSpecial.contains($0) })
                && !LightkeyCatalog.hasControl(s)
        }
        guard usable(page), usable(name) else {
            Log("Lighting").warn("cue refused id=\(cue.id) reason=bad_osc_name")
            throw ServiceError("Cue \(cue.name): page or cue name cannot be used in an OSC address")
        }
        return "/live/\(page)/cue/\(name)/activate"
    }

    private func midiRoute(_ cue: BrainConfig.LightCueConfig, _ midi: BrainConfig.LightingMIDI,
                           _ out: LightingMIDIOutput?) throws -> MIDIRoute {
        guard midi.enabled else {
            log.warn("cue refused id=\(cue.id) reason=midi_off")
            throw ServiceError("MIDI output is off", code: .unsupported)
        }
        let channel = cue.midiChannel ?? midi.channel
        guard let note = cue.midiNote, (1...16).contains(channel), (0...127).contains(note) else {
            log.warn("cue refused id=\(cue.id) reason=bad_midi_note")
            throw ServiceError("Cue \(cue.name) needs a MIDI channel 1-16 and a note 0-127")
        }
        // A reserved channel OR a reserved note collides with ProPresenter's MIDI cues.
        if cue.shareWithProPresenter != true,
           midi.reservedChannels.contains(channel) || midi.reservedNotes.contains(note) {
            log.warn("cue refused id=\(cue.id) code=midi_collision ch=\(channel) note=\(note)")
            throw ServiceError("MIDI ch \(channel) note \(note) is reserved for ProPresenter", code: .midiCollision)
        }
        guard let out else {
            log.warn("cue refused id=\(cue.id) reason=no_midi_destination")
            throw ServiceError("No MIDI destination configured", code: .unsupported)
        }
        return MIDIRoute(out: out, channel: channel, note: note)
    }

    /// Note-on, then note-off 100 ms later. Awaited on the lighting serial executor, so cues never interleave.
    private func sendNote(_ r: MIDIRoute) async throws {
        let ch = UInt8(r.channel - 1), note = UInt8(r.note)
        try r.out.send([0x90 | ch, note, 127])
        lock.lock()
        let now = MonotonicClock.nowMs()
        recentNotes.removeAll { now - $0.atMs > Self.echoWindowMs }
        recentNotes.append((r.channel, r.note, now))
        lock.unlock()
        do { try await Task.sleep(nanoseconds: Self.noteOffDelayMs * 1_000_000) } catch {
            log.debug("midi note-off delay cut short ch=\(r.channel) note=\(r.note) error=\(errorCode(error))")
        }
        do { try r.out.send([0x80 | ch, note, 0]) } catch {
            log.warn("midi note-off failed ch=\(r.channel) note=\(r.note) error=\(errorCode(error))")
        }
    }

    // MARK: Monitor (observe only)

    /// Observed input never reaches any output and never fires a cue. Our own notes echoed back within 500 ms are ignored.
    func observe(_ bytes: [UInt8]) {
        let e = MIDIEvent(bytes: bytes, atMs: nowMs())
        lock.lock()
        let now = MonotonicClock.nowMs()
        let isNote = e.kind == "noteOn" || e.kind == "noteOff"
        let echo = isNote && recentNotes.contains { $0.channel == e.channel && $0.note == e.data1 && now - $0.atMs <= Self.echoWindowMs }
        if !echo { observed = LightObserved(text: e.text, ts: e.atMs) }
        lock.unlock()
        if echo { log.debug("midi monitor ignored echo ch=\(e.channel) note=\(e.data1)"); return }
        publishState()
    }

    // MARK: State

    /// Service-level 300 ms dedupe of the same cue (the router dedupes too; this keeps direct double calls safe).
    private func claim(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = MonotonicClock.nowMs()
        if let c = lastClaim, c.key == key, now - c.atMs < Self.dedupeWindowMs { return false }
        lastClaim = (key, now)
        return true
    }

    private func release(_ key: String) {
        lock.lock(); if lastClaim?.key == key { lastClaim = nil }; lock.unlock()
    }

    private func sent(cueId: String?, action: String, by: String?) {
        lock.lock(); lastCueId = cueId; lastAction = action; lastSentBy = by; lastSentMs = nowMs(); lock.unlock()
        publishState()
    }

    private func publishState() {
        lock.lock()
        let cfg = config
        let s = LightingState(cues: cfg.cues.map {
                                  LightCue(id: $0.id, name: $0.name, subtitle: $0.subtitle, transport: $0.transport ?? "osc",
                                           page: $0.page.flatMap { $0.isEmpty ? nil : $0 },
                                           isPinned: $0.pinned == true ? true : nil,
                                           confirmBeforeFire: ($0.confirmBeforeFire ?? LightkeyCatalog.looksDestructive($0.name)) ? true : nil)
                              },
                              lastCueId: lastCueId, lastSentMs: lastSentMs, confirmed: false,
                              lastAction: lastAction, lastSentBy: lastSentBy, observed: observed,
                              nextConfigured: !(cfg.nextAddress ?? "").isEmpty,
                              previousConfigured: !(cfg.previousAddress ?? "").isEmpty)
        let h = hub
        lock.unlock()
        h?.publish(lighting: s)
    }

    private func record(_ text: String, by: String?) {
        lock.lock(); let h = hub; lock.unlock()
        h?.record(FlightDraft(kind: .auto, source: .lighting, text: text, author: by))
    }

    // MARK: Sim-only debug routes (registered only when lighting runs in sim mode)

    /// Sim-only test setup: extra preset / raw / MIDI cues, next + previous addresses, MIDI on with ProPresenter
    /// reserving channel 1 and note 60. Loaded only through the loopback debug route below, never in live mode.
    static func simTestConfig(_ base: BrainConfig.Lighting) -> BrainConfig.Lighting {
        var c = base
        c.cues += [
            .init(id: "lx-preset", name: "Blue", address: "", page: "Stage", cue: "Blue Wash"),
            .init(id: "lx-preset-default", name: "Wash", address: ""),
            .init(id: "lx-raw", name: "Raw", address: "/raw/test/1", page: "Stage", cue: "Ignored"),
            .init(id: "lx-midi", name: "MIDI cue", address: "", transport: "midi", midiNote: 64),
            .init(id: "lx-midi-resch", name: "Reserved ch", address: "", transport: "midi", midiChannel: 1, midiNote: 65),
            .init(id: "lx-midi-resnote", name: "Reserved note", address: "", transport: "midi", midiNote: 60),
            .init(id: "lx-midi-shared", name: "Shared", address: "", transport: "midi", midiChannel: 1, midiNote: 60,
                  shareWithProPresenter: true),
        ]
        c.nextAddress = "/sim/next"
        c.previousAddress = "/sim/previous"
        c.midi.enabled = true
        c.midi.reservedChannels = [1]
        c.midi.reservedNotes = [60]
        return c
    }

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        guard simulated, let sim = simMIDI else { return }
        // POST /debug/lighting/testcues?on=1 loads simTestConfig; on=0 restores the configured cues.
        server.route("POST", "/debug/lighting/testcues") { [weak self] req in
            guard let self else { return .notFound }
            let on = req.query["on"] == "1" || req.query["on"] == "true"
            self.lock.lock()
            self.config = on ? Self.simTestConfig(self.baseConfig) : self.baseConfig
            self.lastClaim = nil
            self.lock.unlock()
            self.publishState()
            return .json(Data(#"{"ok":true}"#.utf8))
        }
        server.route("GET", "/debug/midi/sent") { _ in .json(MessageCodec.json(["events": sim.sent()])) }
        server.route("POST", "/debug/midi/reset") { [weak self] _ in
            sim.reset()
            self?.lock.lock(); self?.observed = nil; self?.recentNotes.removeAll(); self?.lock.unlock()
            self?.publishState()
            return .json(Data(#"{"ok":true}"#.utf8))
        }
        // POST /debug/midi/observe?channel=1&note=60&velocity=100 feeds the monitor input as CoreMIDI would.
        server.route("POST", "/debug/midi/observe") { [weak self] req in
            guard let ch = req.query["channel"].flatMap(Int.init), (1...16).contains(ch),
                  let note = req.query["note"].flatMap(Int.init), (0...127).contains(note) else {
                return .text("need channel 1-16 and note 0-127", status: 400)
            }
            let vel = min(max(req.query["velocity"].flatMap(Int.init) ?? 100, 0), 127)
            self?.observe([0x90 | UInt8(ch - 1), UInt8(note), UInt8(vel)])
            return .json(Data(#"{"ok":true}"#.utf8))
        }
    }
}
