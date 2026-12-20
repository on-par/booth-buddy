// X32/M32 mixer adapter: paced strip sync, /xremote echoes, meters and levels at 10 Hz, strip writes through
// X32WritePolicy with read-back. The talkback strip is read-only here; only the talkback gate writes it.
// Also: solo switches (read into mixer.state, written through checkSolo), scribble-strip names (paced refresh and
// rename through checkName, read back), DCAs and the Live-tab strip list in mixer.state.
// Talkback is opt-in: with talkback off (no strip) there is no gate on the console at all (NullConsoleGate), nothing
// is locked, and this service never writes a strip for talkback.
// Focus: phones tell the Brain which strips they show (mixer.subscribe focus). Those, the Live strips and the mute
// groups are re-read first and on a short paced cycle; the cycle pauses while the talkback strip is open so the
// talkback gate's own queries are never queued behind it.
import Foundation

public final class X32MixerService: MixerService, DebugRouteProvider, @unchecked Sendable {
    public let gate: TalkbackConsoleGate
    public var isOnline: Bool { client.isOnline }

    private struct Key: Hashable { let kind: StripKind; let index: Int }
    /// groupOn stores a mute group as on = not engaged, so `muted = !on` holds for every kind.
    private enum Field { case name, on, groupOn, fader }
    private struct Strip {
        var name: String?
        var on: Bool?
        var fader: Double?
        var role: String?
    }
    private struct Touch {
        var lastSendMono: Int64 = 0
        var pending: Double?
        var scheduled = false
        var generation = 0
    }

    static let syncBatch = 20
    static let syncBatchGapMs = 50
    static let touchGapMs: Int64 = 50
    static let meterSilenceMs: Int64 = 3000
    /// Focus re-read: every focusCycleTicks meter ticks (100 ms each), at most focusBatch addresses per cycle.
    static let focusCycleTicks = 20
    static let focusBatch = 24
    /// A client's focus is dropped when it has not been renewed for this long (or when the client disconnects).
    static let focusTTLMs: Int64 = 120_000
    private static let kindOrder: [StripKind] = [.ch, .auxin, .bus, .dca, .main, .mutegroup]

    private let client: X32Client
    private let host: String
    private let port: UInt16
    private let simulated: Bool
    private let policy: X32WritePolicy
    private let talkback: Key?
    private let stripChannel: Int?
    private let order: [Int]
    private let keys: [Key]
    private let fields: [String: (Key, Field)]
    /// Never includes the talkback strip's mix/on or its LR/mono assigns: the gate reads those itself, and a reply to
    /// our query could otherwise answer the gate's read-back with an older value.
    private let syncAddresses: [String]
    private let groupAddresses: [String]
    private let log = Log("X32Mixer")
    private let q = DispatchQueue(label: "booth.x32.mixer")

    // q-confined state.
    private weak var hub: BrainHub?
    private var strips: [Key: Strip] = [:]
    private var synced: Set<String> = []
    private var lastPublished: MixerState?
    private var lastStrips: [MixerStrip]?
    private var publishPending = false
    private var latestMeters: [Double]?
    private var lastMeterMono: Int64 = 0
    private var latestLevels: [Double]?
    private var lastLevelsMono: Int64 = 0
    private var onlineSinceMono: Int64 = 0
    private var lastHealth: (DeviceHealth, String)?
    private var lastOkMs: Int64?
    private var touches: [Key: Touch] = [:]
    private var groupValues: [String: Int] = [:]
    private var groupChecked = false
    private var meterTimer: DispatchSourceTimer?
    private var resyncTimer: DispatchSourceTimer?
    private var syncGeneration = 0
    private var started = false
    /// Solo switches seen on (X32Solo index). soloKnown once any solo switch answered.
    private var solos: Set<Int> = []
    private var soloKnown = false
    private var liveStrips: [String]?
    /// Client id -> focused strips and when they were set (mixer.subscribe focus).
    private var focus: [String: (keys: [Key], atMono: Int64)] = [:]
    private var focusCursor = 0
    private var tickCount = 0
    /// Channel processing read so far, per strip (q).
    private var processing: [Key: MixerProcessing] = [:]
    private var lastProcessing: [MixerProcessing]?
    /// Client id -> the strip its channel view shows (mixer.inspect).
    private var inspected: [String: Key] = [:]
    private var inspectCursor = 0
    /// Knob turns: latest value per processing address, at most one send every touchGapMs.
    private var procTouches: [String: Touch] = [:]
    /// Processing address -> (strip, control, band).
    private let procFields: [String: (Key, ProcessingControl, Int?)]

    public init(host: String, port: UInt16, config: BrainConfig, simulated: Bool) {
        self.host = host
        self.port = port
        self.simulated = simulated
        // nil when talkback is off: no strip is locked and no talkback gate is built.
        let prefix = config.talkbackStripPrefix
        let pol = X32WritePolicy(talkbackStrip: prefix, allowMain: config.mixer.allowMain)
        policy = pol
        let tb = pol.talkback.map { Key(kind: $0.0, index: $0.1) }
        talkback = tb
        let stripCh = tb?.kind == .ch ? tb?.index : nil
        stripChannel = stripCh
        var seen = Set<Int>()
        var chans: [Int] = []
        var initial: [Key: Strip] = [:]
        for c in config.mixer.channels where (1...32).contains(c.ch) && c.ch != stripCh && seen.insert(c.ch).inserted {
            chans.append(c.ch)
            initial[Key(kind: .ch, index: c.ch)] = Strip(role: c.role)
        }
        order = chans
        strips = initial

        var ks: [Key] = []
        var fs: [String: (Key, Field)] = [:]
        var sync: [String] = []
        for kind in Self.kindOrder {
            guard let range = X32WritePolicy.ranges[kind] else { continue }
            for i in range {
                let k = Key(kind: kind, index: i)
                ks.append(k)
                let a = Self.readAddresses(k)
                let locked = pol.isTalkback(kind, i)
                if let n = a.name { fs[n] = (k, .name); sync.append(n) }
                fs[a.on] = (k, kind == .mutegroup ? .groupOn : .on)
                if !locked { sync.append(a.on) }
                if let f = a.fader { fs[f] = (k, .fader); sync.append(f) }
            }
        }
        keys = ks
        fields = fs
        var pf: [String: (Key, ProcessingControl, Int?)] = [:]
        for kind in [StripKind.ch, .auxin] {
            for i in X32WritePolicy.ranges[kind] ?? 1...1 {
                for c in ProcessingControl.allCases {
                    for b in (c.isBand ? X32Processing.bandRange.map { Optional($0) } : [nil]) {
                        if let a = X32WritePolicy.processingAddress(kind, i, c, band: b) { pf[a] = (Key(kind: kind, index: i), c, b) }
                    }
                }
            }
        }
        procFields = pf
        // Solo switches are read-only here unless written through X32WritePolicy.checkSolo.
        // UNVERIFIED on a console: /-stat/solosw/NN answers a query and echoes through /xremote.
        sync += X32Solo.range.compactMap { X32Solo.address($0) }
        syncAddresses = sync
        liveStrips = Self.normalizeLiveStrips(config.mixer.liveStrips, talkback: tb)
        groupAddresses = tb.map { [Self.base($0) + "/grp/dca", Self.base($0) + "/grp/mute"] } ?? []

        let cl = X32Client(host: host, port: port)
        client = cl
        if let prefix {
            gate = X32TalkbackGate(stripPrefix: prefix, client: cl)
        } else {
            gate = NullConsoleGate()
            Log("X32Mixer").info("talkback off: no talkback strip locked or written")
        }
    }

    // MARK: Addresses

    private static func base(_ k: Key) -> String {
        switch k.kind {
        case .ch: return String(format: "/ch/%02d", k.index)
        case .auxin: return String(format: "/auxin/%02d", k.index)
        case .bus: return String(format: "/bus/%02d", k.index)
        case .dca: return "/dca/\(k.index)"
        case .main: return "/main/st"
        case .mutegroup: return "/config/mute/\(k.index)"
        }
    }

    /// Read addresses per strip. UNVERIFIED on a console: dca on/fader without /mix, /config/mute/N for mute groups.
    private static func readAddresses(_ k: Key) -> (name: String?, on: String, fader: String?) {
        let b = base(k)
        switch k.kind {
        case .ch, .auxin, .bus, .main: return (b + "/config/name", b + "/mix/on", b + "/mix/fader")
        case .dca: return (b + "/config/name", b + "/on", b + "/fader")
        case .mutegroup: return (nil, b, nil)
        }
    }

    private static func defaultName(_ k: Key) -> String {
        switch k.kind {
        case .ch: return String(format: "Ch %02d", k.index)
        case .auxin: return String(format: "Aux %02d", k.index)
        case .bus: return String(format: "Bus %02d", k.index)
        case .dca: return "DCA \(k.index)"
        case .main: return "Main LR"
        case .mutegroup: return "Mute \(k.index)"
        }
    }

    // MARK: MixerService

    public func start(hub: BrainHub) {
        client.addHandler { [weak self] msg in self?.q.async { self?.apply(msg) } }
        client.addOnlineHandler { [weak self] online in self?.q.async { self?.onlineChanged(online) } }
        q.async { [self] in
            guard !started else { return }
            started = true
            self.hub = hub
            publishLink(online: false)
            if client.isOnline { onlineChanged(true) }

            let mt = DispatchSource.makeTimerSource(queue: q)
            mt.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
            mt.setEventHandler { [weak self] in self?.tick() }
            meterTimer = mt
            mt.resume()

            let rt = DispatchSource.makeTimerSource(queue: q)
            rt.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(1))
            rt.setEventHandler { [weak self] in
                guard let self, self.client.isOnline else { return }
                self.beginSync()
            }
            resyncTimer = rt
            rt.resume()
        }
        client.start()
    }

    public func stop() {
        q.async { [self] in
            started = false
            meterTimer?.cancel(); meterTimer = nil
            resyncTimer?.cancel(); resyncTimer = nil
            syncGeneration += 1
            touches.removeAll()
        }
        client.stop()
    }

    public func setMute(channel: Int, muted: Bool) async throws {
        try checkLegacy(channel)
        try await writeMute(Key(kind: .ch, index: channel), muted)
    }

    public func setFader(channel: Int, value: Double) async throws {
        try checkLegacy(channel)
        try await writeFader(Key(kind: .ch, index: channel), value)
    }

    public func setStrip(_ c: SetStrip) async throws {
        let k = Key(kind: c.kind, index: c.index)
        if policy.isTalkback(c.kind, c.index) { throw lockedError(k) }
        guard X32WritePolicy.ranges[c.kind]?.contains(c.index) == true else {
            log.info("setStrip refused reason=out_of_range kind=\(c.kind.rawValue) index=\(c.index)")
            throw ServiceError("No \(c.kind.rawValue) \(c.index) on this console")
        }
        if c.kind == .main && !policy.allowMain {
            throw ServiceError("Main LR control is disarmed (mixer.allowMain)", code: .notArmed)
        }
        guard c.muted != nil || c.fader != nil else { throw ServiceError("Nothing to change") }
        if c.fader != nil && c.kind == .mutegroup { throw ServiceError("Mute groups have no fader") }
        if groupHoldsTalkback(c.kind, c.index) {
            log.warn("write refused reason=talkback_group kind=\(c.kind.rawValue) index=\(c.index)")
            throw ServiceError("\(Self.defaultName(k)) contains the talkback strip. Remove the assignment on the console",
                               code: .lockedTalkback)
        }
        if let f = c.fader {
            if c.touch == true { try touch(k, f) } else { try await writeFader(k, f) }
        }
        if let m = c.muted { try await writeMute(k, m) }
    }

    /// True when the boot group check read the talkback strip as a member of this DCA or mute group: a write there
    /// would move the talkback strip. Unknown (not read yet) is false; the boot check warns about it separately.
    private func groupHoldsTalkback(_ kind: StripKind, _ index: Int) -> Bool {
        guard kind == .dca || kind == .mutegroup, groupAddresses.count == 2, (1...8).contains(index) else { return false }
        let addr = groupAddresses[kind == .dca ? 0 : 1]
        guard let mask = q.sync(execute: { groupValues[addr] }) else { return false }
        return mask & (1 << (index - 1)) != 0
    }

    // MARK: Solo

    public func setSolo(index: Int, on: Bool) async throws {
        guard let addr = X32Solo.address(index) else {
            log.info("solo refused reason=out_of_range index=\(index)")
            throw ServiceError("No solo switch \(index) on this console")
        }
        try checkSoloWritable(addr)
        guard client.isOnline else { throw ServiceError("Console offline") }
        client.set(addr, .int(on ? 1 : 0))
        guard let v = await readBack(addr, { Int($0.rounded()) == (on ? 1 : 0) }) else {
            log.warn("solo not confirmed index=\(index)")
            throw ServiceError("Console did not confirm the solo change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    /// /-stat/clear/solo, then every switch still on is turned off one by one and read back.
    /// UNVERIFIED on a console: /-stat/clear/solo as the clear-all address.
    public func clearSolo() async throws {
        try checkSoloWritable(X32Solo.clearAddress)
        guard client.isOnline else { throw ServiceError("Console offline") }
        client.set(X32Solo.clearAddress, .int(1))
        await Self.pause(ms: 60, what: "clear solo")
        var still: [Int] = []
        for i in X32Solo.range {
            guard let a = X32Solo.address(i), let v = await client.query(a, timeoutMs: 150), let d = v.doubleValue else { continue }
            q.async { [self] in apply(OSCMessage(a, [v])) }
            if d >= 0.5 { still.append(i) }
        }
        // The talkback strip's switch is never written (checkSolo refuses it); every other switch is tried even when
        // one fails, so a single refusal never leaves later buses / DCAs soloed.
        var failed: [Int] = []
        for i in still where i != policy.talkbackSolo {
            log.debug("clear solo fallback index=\(i)")
            do { try await setSolo(index: i, on: false) } catch {
                log.warn("clear solo fallback failed index=\(i) error=\(errorCode(error))")
                failed.append(i)
            }
        }
        if let tb = policy.talkbackSolo, still.contains(tb) {
            log.info("clear solo left talkback switch index=\(tb)")
        }
        if !failed.isEmpty { throw ServiceError("Console did not clear \(failed.count) solo switch(es)") }
    }

    private func checkSoloWritable(_ address: String) throws {
        switch policy.checkSolo(address) {
        case .allow: return
        case .talkback:
            log.warn("solo refused reason=talkback address=\(address)")
            throw ServiceError("Talkback strip is controlled by Booth Brain", code: .lockedTalkback)
        case .deny(let why):
            log.warn("solo refused reason=\(why) address=\(address)")
            throw ServiceError("That solo switch is not writable (\(why))")
        }
    }

    // MARK: Names

    /// Queries every input (1-32) and DCA (1-8) name, 8 at a time with a 40 ms gap, and applies the answers.
    public func refreshNames() async throws -> Int {
        guard client.isOnline else {
            log.info("names refresh refused reason=offline")
            throw ServiceError("Couldn't read names from the console (offline)")
        }
        let addrs = (1...32).map { String(format: "/ch/%02d/config/name", $0) } + (1...8).map { "/dca/\($0)/config/name" }
        var answered = 0
        var from = 0
        while from < addrs.count {
            let batch = Array(addrs[from..<min(from + 8, addrs.count)])
            let replies = await withTaskGroup(of: (String, OSCArgument?).self) { group -> [(String, OSCArgument?)] in
                for a in batch { group.addTask { [client] in (a, await client.query(a, timeoutMs: 400)) } }
                var out: [(String, OSCArgument?)] = []
                for await r in group { out.append(r) }
                return out
            }
            for (a, v) in replies {
                guard let v, v.stringValue != nil else { log.debug("name read missing address=\(a)"); continue }
                answered += 1
                q.async { [self] in apply(OSCMessage(a, [v])) }
            }
            from += batch.count
            if from < addrs.count { await Self.pause(ms: 40, what: "names refresh") }
        }
        log.info("names refresh read=\(answered) of=\(addrs.count)")
        guard answered > 0 else { throw ServiceError("Couldn't read names from the console") }
        return answered
    }

    /// Writes one input channel name, then reads it back (two tries). A different answer is readback_mismatch.
    public func rename(channel: Int, name: String) async throws {
        guard (1...32).contains(channel) else { throw ServiceError("No channel \(channel) on this console") }
        if policy.isTalkback(.ch, channel) { throw lockedError(Key(kind: .ch, index: channel)) }
        if gate.isStripOpenCached == true {
            log.info("rename refused reason=talkback_open channel=\(channel)")
            throw ServiceError("Talkback is open. Rename after it closes", code: .talkbackActive)
        }
        let addr = String(format: "/ch/%02d/config/name", channel)
        switch policy.checkName(addr, value: name) {
        case .allow: break
        case .talkback: throw lockedError(Key(kind: .ch, index: channel))
        case .deny(let why):
            log.warn("rename refused reason=\(why) channel=\(channel)")
            throw ServiceError("Name not accepted (\(why))")
        }
        guard client.isOnline else { throw ServiceError("Console offline") }
        client.set(addr, .string(name))
        var seen: String?
        for attempt in 1...2 {
            if let v = await client.query(addr, timeoutMs: 400), let got = v.stringValue {
                seen = got
                q.async { [self] in apply(OSCMessage(addr, [v])) }
                if got.trimmingCharacters(in: .whitespaces) == name.trimmingCharacters(in: .whitespaces) { return }
            }
            if attempt == 1 { log.debug("rename read-back mismatch channel=\(channel); asking again") }
        }
        guard let seen else {
            log.warn("rename not confirmed channel=\(channel) reason=no_reply")
            throw ServiceError("Couldn't read the name back from the console")
        }
        log.warn("rename read-back differs channel=\(channel) length=\(seen.count)")
        throw ServiceError("Console shows \"\(seen)\"", code: .readbackMismatch)
    }

    /// Pacing gap. Only cancellation ends it early, which is logged.
    private static func pause(ms: UInt64, what: String) async {
        do { try await Task.sleep(nanoseconds: ms * 1_000_000) } catch {
            Log("X32Mixer").debug("\(what) gap cut short error=\(errorCode(error))")
        }
    }

    // MARK: Live strips

    public func setLiveStrips(_ ids: [String]?) throws {
        let list = Self.normalizeLiveStrips(ids, talkback: talkback)
        q.async { [self] in
            liveStrips = list
            lastPublished = nil
            schedulePublish()
        }
    }

    /// "ch/05" -> "ch/5"; drops malformed, duplicate and talkback ids; at most StripRef.maxCount. Empty -> nil.
    private static func normalizeLiveStrips(_ ids: [String]?, talkback: Key?) -> [String]? {
        guard let ids else { return nil }
        var seen = Set<String>()
        var out: [String] = []
        for raw in ids {
            guard let r = StripRef(raw) else {
                Log("X32Mixer").debug("live strip dropped reason=malformed length=\(raw.count)")
                continue
            }
            if let t = talkback, t.kind == r.stripKind, t.index == r.index {
                Log("X32Mixer").debug("live strip dropped reason=talkback id=\(r.id)")
                continue
            }
            if seen.insert(r.id).inserted { out.append(r.id) }
            if out.count >= StripRef.maxCount { break }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Focus

    /// The strips a client shows. Unknown or malformed ids are dropped (logged). Empty clears the client's focus.
    public func setFocus(clientId: String, strips ids: [String]) {
        var keys: [Key] = []
        for raw in ids.prefix(64) {
            guard let k = Self.parseKey(raw) else {
                log.debug("focus id dropped reason=malformed length=\(raw.count)")
                continue
            }
            if !keys.contains(k) { keys.append(k) }
        }
        q.async { [self] in
            if keys.isEmpty { focus[clientId] = nil } else { focus[clientId] = (keys, MonotonicClock.nowMs()) }
            // New strips on screen: read them now (one paced batch), not at the next cycle.
            if !keys.isEmpty, client.isOnline, started { pollFocus(limit: Self.focusBatch, onlyKeys: keys) }
            // Processing of focused inputs not read yet (strip EQ previews), paced; /xremote echoes keep it fresh.
            let unread = keys.filter { X32Processing.supports($0.kind) && processing[$0]?.bands == nil }
            if !unread.isEmpty, client.isOnline, started {
                readPaced(unread.flatMap(Self.processingAddresses), from: 0, generation: syncGeneration)
            }
        }
    }

    public func clientGone(_ clientId: String) {
        q.async { [self] in focus[clientId] = nil; inspected[clientId] = nil }
    }

    // MARK: Processing (trim, low cut, EQ)

    public func inspect(clientId: String, strip: String?) {
        let k = strip.flatMap(Self.parseKey).flatMap { X32Processing.supports($0.kind) ? $0 : nil }
        q.async { [self] in
            inspected[clientId] = k
            if let k, client.isOnline, started { pollProcessing(keys: [k], limit: 32) }
        }
    }

    private static func processingAddresses(_ k: Key) -> [String] {
        var out: [String] = []
        for c in ProcessingControl.allCases {
            for b in (c.isBand ? X32Processing.bandRange.map { Optional($0) } : [nil]) {
                if let a = X32WritePolicy.processingAddress(k.kind, k.index, c, band: b) { out.append(a) }
            }
        }
        return out
    }

    /// Queries the processing of `keys` (or every inspected strip, round robin), at most `limit` addresses (q).
    /// Skipped while the talkback strip is open, like the focus cycle.
    private func pollProcessing(keys only: [Key]? = nil, limit: Int) {
        guard client.isOnline, gate.isStripOpenCached != true else { return }
        let ks = only ?? Array(Set(inspected.values)).sorted { ($0.kind.rawValue, $0.index) < ($1.kind.rawValue, $1.index) }
        let addrs = ks.flatMap(Self.processingAddresses)
        guard !addrs.isEmpty else { return }
        let n = min(limit, addrs.count)
        if only != nil { for a in addrs.prefix(n) { client.sendQuery(a) }; return }
        for i in 0..<n { client.sendQuery(addrs[(inspectCursor + i) % addrs.count]) }
        inspectCursor = (inspectCursor + n) % max(1, addrs.count)
    }

    /// At most syncBatch queries per syncBatchGapMs (q). Stops on a resync or while the talkback strip is open.
    private func readPaced(_ addrs: [String], from: Int, generation: Int) {
        guard started, generation == syncGeneration, client.isOnline, gate.isStripOpenCached != true else { return }
        let end = min(from + Self.syncBatch, addrs.count)
        for a in addrs[from..<end] { client.sendQuery(a) }
        guard end < addrs.count else { return }
        q.asyncAfter(deadline: .now() + .milliseconds(Self.syncBatchGapMs)) { [weak self] in
            self?.readPaced(addrs, from: end, generation: generation)
        }
    }

    /// Engineering value -> console argument, or nil when out of law.
    private static func processingArg(_ c: ProcessingControl, _ v: Double) -> OSCArgument? {
        guard v.isFinite else { return nil }
        switch c {
        case .hpfOn, .eqOn: return .int(v >= 0.5 ? 1 : 0)
        case .eqType:
            guard let t = EQBandType(rawValue: Int(v.rounded())) else { return nil }
            return .int(Int32(t.rawValue))
        default:
            guard let law = X32Processing.law(c) else { return nil }
            return .float(Float(law.normalized(v)))
        }
    }

    public func setProcessing(_ c: MixerSetProcessing) async throws {
        let k = Key(kind: c.kind, index: c.index)
        if policy.isTalkback(c.kind, c.index) { throw lockedError(k) }
        guard let addr = X32WritePolicy.processingAddress(c.kind, c.index, c.control, band: c.band) else {
            log.info("processing refused reason=no_control kind=\(c.kind.rawValue) index=\(c.index) control=\(c.control.rawValue)")
            throw ServiceError("No \(c.control.rawValue) on \(Self.defaultName(k))")
        }
        guard let arg = Self.processingArg(c.control, c.value) else { throw ServiceError("Bad \(c.control.rawValue) value") }
        switch policy.checkProcessing(addr) {
        case .allow: break
        case .talkback: throw lockedError(k)
        case .deny(let why):
            log.warn("processing refused reason=\(why) address=\(addr)")
            throw ServiceError("That console control is not writable (\(why))")
        }
        guard client.isOnline else { throw ServiceError("Console offline") }
        if c.touch == true {
            q.sync {
                var t = procTouches[addr] ?? Touch()
                t.pending = arg.doubleValue
                procTouches[addr] = t
                if !t.scheduled { flushProcessingTouch(addr, isInt: c.control.isSwitch || c.control == .eqType) }
            }
            return
        }
        q.sync {
            var t = procTouches[addr] ?? Touch()
            t.generation += 1; t.pending = nil; t.scheduled = false; t.lastSendMono = MonotonicClock.nowMs()
            procTouches[addr] = t
        }
        client.set(addr, arg)
        let want = arg.doubleValue ?? 0
        let tol = X32Processing.law(c.control)?.tolerance ?? 0.01
        guard let v = await readBack(addr, { abs($0 - want) <= max(tol, 0.01) }) else {
            log.warn("processing not confirmed address=\(addr)")
            throw ServiceError("Console did not confirm the \(c.control.rawValue) change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    private func flushProcessingTouch(_ addr: String, isInt: Bool) {
        guard var t = procTouches[addr], let v = t.pending else { return }
        let now = MonotonicClock.nowMs()
        let wait = Self.touchGapMs - (now - t.lastSendMono)
        if wait > 0 {
            t.scheduled = true
            procTouches[addr] = t
            let gen = t.generation
            q.asyncAfter(deadline: .now() + .milliseconds(Int(wait))) { [weak self] in
                guard let self, var t = self.procTouches[addr], t.generation == gen else { return }
                t.scheduled = false
                self.procTouches[addr] = t
                self.flushProcessingTouch(addr, isInt: isInt)
            }
            return
        }
        t.pending = nil
        t.lastSendMono = now
        procTouches[addr] = t
        guard policy.checkProcessing(addr) == .allow else { return }
        let arg: OSCArgument = isInt ? .int(Int32(v.rounded())) : .float(Float(v))
        client.set(addr, arg)
        applyProcessing(addr, arg)
    }

    /// A processing reply or echo (q). Returns false when the address is not a processing control.
    @discardableResult
    private func applyProcessing(_ addr: String, _ arg: OSCArgument) -> Bool {
        guard let (k, c, band) = procFields[addr], let d = arg.doubleValue else { return false }
        var p = processing[k] ?? MixerProcessing(kind: k.kind, index: k.index)
        switch c {
        case .trim: p.trim = X32Processing.trim.value(d)
        case .hpfOn: p.hpfOn = d >= 0.5
        case .hpfFreq: p.hpfFreq = X32Processing.hpf.value(d)
        case .eqOn: p.eqOn = d >= 0.5
        case .eqType, .eqFreq, .eqGain, .eqQ:
            guard let b = band else { return true }
            var bands = p.bands ?? EQBand.defaults
            var e = bands[b - 1]
            switch c {
            case .eqType: e.type = EQBandType(rawValue: Int(d.rounded())) ?? e.type
            case .eqFreq: e.freq = X32Processing.eqFreq.value(d)
            case .eqGain: e.gain = X32Processing.eqGain.value(d)
            default: e.q = X32Processing.eqQ.value(d)
            }
            bands[b - 1] = e
            p.bands = bands
        }
        processing[k] = p
        schedulePublish()
        return true
    }

    /// "ch/9", "auxin/01", "bus/12", "dca/3", "mutegroup/1", "main/1" -> Key, or nil.
    private static func parseKey(_ raw: String) -> Key? {
        let parts = raw.lowercased().split(separator: "/").map(String.init)
        guard parts.count == 2, let kind = StripKind(rawValue: parts[0]), let n = Int(parts[1]),
              X32WritePolicy.ranges[kind]?.contains(n) == true else { return nil }
        return Key(kind: kind, index: n)
    }

    /// On / fader read addresses for the focused strips, Live strips and every mute group (q). The talkback strip's
    /// mix/on is never included: the gate reads it itself.
    private func focusAddresses(onlyKeys: [Key]? = nil) -> [String] {
        let now = MonotonicClock.nowMs()
        focus = focus.filter { now - $0.value.atMono < Self.focusTTLMs }
        var ks: [Key] = []
        if let onlyKeys { ks = onlyKeys } else {
            for (_, f) in focus.sorted(by: { $0.key < $1.key }) { ks += f.keys }
            ks += (liveStrips ?? []).compactMap(Self.parseKey)
            ks += (1...6).map { Key(kind: .mutegroup, index: $0) }
        }
        var seen = Set<String>()
        var out: [String] = []
        for k in ks {
            let a = Self.readAddresses(k)
            var list: [String] = []
            if !policy.isTalkback(k.kind, k.index) { list.append(a.on) }
            if let f = a.fader { list.append(f) }
            for x in list where seen.insert(x).inserted { out.append(x) }
        }
        return out
    }

    /// Re-reads up to `limit` focus addresses, round robin. Skipped while the talkback strip is open (q).
    private func pollFocus(limit: Int, onlyKeys: [Key]? = nil) {
        guard client.isOnline else { return }
        if gate.isStripOpenCached == true {
            log.debug("focus poll skipped reason=talkback_open")
            return
        }
        let addrs = focusAddresses(onlyKeys: onlyKeys)
        guard !addrs.isEmpty else { return }
        let n = min(limit, addrs.count)
        if onlyKeys != nil {
            for a in addrs.prefix(n) { client.sendQuery(a) }
            return
        }
        for i in 0..<n { client.sendQuery(addrs[(focusCursor + i) % addrs.count]) }
        focusCursor = (focusCursor + n) % max(1, addrs.count)
    }

    /// Ids exactly as the service keeps them (for persistence).
    public static func liveStripsForConfig(_ ids: [String]?, talkback: (StripKind, Int)?) -> [String]? {
        normalizeLiveStrips(ids, talkback: talkback.map { Key(kind: $0.0, index: $0.1) })
    }

    // MARK: Writes

    private func checkLegacy(_ channel: Int) throws {
        if let s = stripChannel, channel == s { throw lockedError(Key(kind: .ch, index: channel)) }
        guard order.contains(channel) else { throw ServiceError("Unknown channel \(channel)") }
    }

    private func lockedError(_ k: Key) -> ServiceError {
        log.warn("write refused reason=talkback kind=\(k.kind.rawValue) index=\(k.index)")
        return ServiceError("Talkback strip is controlled by Booth Brain", code: .lockedTalkback)
    }

    /// The only place this service sends a strip-surface set. Solo and name writes use their own typed checks above.
    private func send(_ address: String, _ arg: OSCArgument) throws {
        try checkWritable(address)
        client.set(address, arg)
    }

    private func checkWritable(_ address: String) throws {
        switch policy.check(address) {
        case .allow:
            return
        case .talkback:
            log.warn("write refused reason=talkback address=\(address)")
            throw ServiceError("Talkback strip is controlled by Booth Brain", code: .lockedTalkback)
        case .deny(let why):
            log.warn("write refused reason=\(why) address=\(address)")
            throw ServiceError("That console control is not writable (\(why))")
        }
    }

    private func address(_ k: Key, _ leaf: X32WritePolicy.Leaf) throws -> String {
        guard let a = X32WritePolicy.address(k.kind, k.index, leaf) else { throw ServiceError("No such control") }
        return a
    }

    private func writeMute(_ k: Key, _ muted: Bool) async throws {
        let addr = try address(k, .on)
        let want = k.kind == .mutegroup ? (muted ? 1 : 0) : (muted ? 0 : 1)
        try send(addr, .int(Int32(want)))
        guard let v = await readBack(addr, { Int($0.rounded()) == want }) else {
            log.warn("mute not confirmed kind=\(k.kind.rawValue) index=\(k.index)")
            throw ServiceError("Console did not confirm the mute change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    /// Release / legacy fader write: cancels any pending touch value, sends the final value, reads it back.
    private func writeFader(_ k: Key, _ value: Double) async throws {
        guard value.isFinite else { throw ServiceError("Bad fader value") }
        let addr = try address(k, .fader)
        let target = min(1, max(0, value))
        q.sync {
            var t = touches[k] ?? Touch()
            t.generation += 1; t.pending = nil; t.scheduled = false; t.lastSendMono = MonotonicClock.nowMs()
            touches[k] = t
        }
        try send(addr, .float(Float(target)))
        guard let v = await readBack(addr, { abs($0 - target) < 0.02 }) else {
            log.warn("fader not confirmed kind=\(k.kind.rawValue) index=\(k.index)")
            throw ServiceError("Console did not confirm the fader change")
        }
        q.async { [self] in apply(OSCMessage(addr, [v])) }
    }

    /// Two tries: a reply to an earlier sync query can arrive first and carry the value from before the write.
    private func readBack(_ addr: String, _ ok: (Double) -> Bool) async -> OSCArgument? {
        for attempt in 1...2 {
            if let v = await client.query(addr), let d = v.doubleValue, ok(d) { return v }
            if attempt == 1 { log.debug("read-back mismatch address=\(addr); asking again") }
        }
        return nil
    }

    /// Fader drag: at most one send per strip every 50 ms, latest value wins, no read-back.
    private func touch(_ k: Key, _ value: Double) throws {
        guard value.isFinite else { throw ServiceError("Bad fader value") }
        let addr = try address(k, .fader)
        try checkWritable(addr)
        let target = min(1, max(0, value))
        q.sync {
            var t = touches[k] ?? Touch()
            t.pending = target
            touches[k] = t
            if !t.scheduled { flushTouch(k, addr) }
        }
    }

    private func flushTouch(_ k: Key, _ addr: String) {
        guard var t = touches[k], let v = t.pending else { return }
        let now = MonotonicClock.nowMs()
        let wait = Self.touchGapMs - (now - t.lastSendMono)
        if wait > 0 {
            t.scheduled = true
            touches[k] = t
            let gen = t.generation
            q.asyncAfter(deadline: .now() + .milliseconds(Int(wait))) { [weak self] in
                guard let self, var t = self.touches[k], t.generation == gen else { return }
                t.scheduled = false
                self.touches[k] = t
                self.flushTouch(k, addr)
            }
            return
        }
        t.pending = nil
        t.lastSendMono = now
        touches[k] = t
        do {
            try send(addr, .float(Float(v)))
        } catch {
            log.warn("touch send refused kind=\(k.kind.rawValue) index=\(k.index) code=\(errorCode(error))")
            return
        }
        var s = strips[k] ?? Strip()
        s.fader = v
        strips[k] = s
        schedulePublish()
    }

    // MARK: Link, health, sync (q)

    private func publishLink(online: Bool) {
        let status: LinkStatus
        if online { status = simulated ? LinkStatus(id: .mixer, status: .sim, detail: "X32 simulator")
                                       : LinkStatus(id: .mixer, status: .connected, detail: host) }
        else { status = LinkStatus(id: .mixer, status: .offline, detail: simulated ? "X32 simulator not responding" : "No response from \(host)") }
        hub?.publish(link: status)
    }

    private func onlineChanged(_ online: Bool) {
        guard started else { return }
        publishLink(online: online)
        if online { onlineSinceMono = MonotonicClock.nowMs(); beginSync() }
        updateHealth()
    }

    /// Online but silent meters usually means the console already serves four /xremote clients.
    private func updateHealth() {
        let now = MonotonicClock.nowMs()
        let health: DeviceHealth
        let detail: String
        if !client.isOnline {
            health = .offline
            detail = simulated ? "X32 simulator not responding" : "No response from \(host)"
        } else if now - max(onlineSinceMono, lastMeterMono) > Self.meterSilenceMs {
            health = .degraded
            detail = "Console answers but sends no meters or updates. It may already have 4 remote clients "
                + "(X32 /xremote limit): close another mixing app and it recovers by itself."
        } else {
            health = .ok
            detail = simulated ? "X32 simulator" : host
        }
        if let l = lastHealth, l.0 == health, l.1 == detail { return }
        if lastHealth?.0 != health { log.info("mixer health \(health.rawValue)") }
        lastHealth = (health, detail)
        if health == .ok { lastOkMs = nowMs() }
        hub?.publish(device: DeviceStatus(id: "mixer", mode: simulated ? .sim : .live, state: health,
                                          endpoint: "\(host):\(port)", detail: detail, lastOkMs: lastOkMs))
    }

    private func beginSync() {
        synced.removeAll()
        syncGeneration += 1
        syncRound(generation: syncGeneration, attempt: 0)
    }

    private func syncRound(generation: Int, attempt: Int) {
        guard started, generation == syncGeneration else { return }
        // Focused strips (what phones show), Live strips and mute groups first.
        let first = focusAddresses()
        let firstSet = Set(first)
        var missing = first.filter { !synced.contains($0) }
            + syncAddresses.filter { !synced.contains($0) && !firstSet.contains($0) }
        if !groupChecked { missing += groupAddresses.filter { groupValues[$0] == nil } }
        if missing.isEmpty { return }
        if attempt >= 6 { log.warn("sync incomplete missing=\(missing.count)"); return }
        sendBatch(missing, from: 0, generation: generation, attempt: attempt)
    }

    /// At most `syncBatch` queries per `syncBatchGapMs`, never one burst.
    private func sendBatch(_ addrs: [String], from: Int, generation: Int, attempt: Int) {
        guard started, generation == syncGeneration else { return }
        let end = min(from + Self.syncBatch, addrs.count)
        for a in addrs[from..<end] { client.sendQuery(a) }
        if end < addrs.count {
            q.asyncAfter(deadline: .now() + .milliseconds(Self.syncBatchGapMs)) { [weak self] in
                self?.sendBatch(addrs, from: end, generation: generation, attempt: attempt)
            }
        } else {
            q.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
                self?.syncRound(generation: generation, attempt: attempt + 1)
            }
        }
    }

    /// Boot check: the talkback strip in a DCA or mute group can be moved by that group. Warn once per start.
    /// UNVERIFIED on a console: grp/dca and grp/mute read as int bitmasks, bit 0 = group 1.
    private func checkGroups() {
        guard !groupChecked, let tb = talkback, groupAddresses.count == 2,
              let dcaMask = groupValues[groupAddresses[0]], let muteMask = groupValues[groupAddresses[1]] else { return }
        groupChecked = true
        let dcas = (0..<8).filter { dcaMask & (1 << $0) != 0 }.map { "DCA \($0 + 1)" }
        let mutes = (0..<6).filter { muteMask & (1 << $0) != 0 }.map { "mute group \($0 + 1)" }
        let groups = dcas + mutes
        let strip = "\(tb.kind.rawValue)/\(tb.index)"
        guard !groups.isEmpty else { log.info("talkback strip group check ok strip=\(strip)"); return }
        log.warn("talkback strip in groups strip=\(strip) dcaMask=\(dcaMask) muteMask=\(muteMask)")
        hub?.alert(.warn, "Talkback strip \(Self.defaultName(tb)) is assigned to \(groups.joined(separator: ", ")). "
            + "That group can change it from the console. Remove the assignment on the console.")
    }

    // MARK: Incoming (q)

    private func apply(_ msg: OSCMessage) {
        switch msg.address {
        case "/meters/1":
            // Inputs 1-32, then aux in 1-8. UNVERIFIED on a console: aux in at values 33-40 of /meters/1.
            if case .blob(let d)? = msg.arguments.first, let m = Self.parseBlob(d, max: 40) {
                latestMeters = m
                lastMeterMono = MonotonicClock.nowMs()
            }
            return
        case "/meters/2":
            if case .blob(let d)? = msg.arguments.first, let m = Self.parseBlob(d, max: 64) {
                latestLevels = m
                lastLevelsMono = MonotonicClock.nowMs()
            }
            return
        default:
            break
        }
        guard let arg = msg.arguments.first else { return }
        if applyProcessing(msg.address, arg) { return }
        if msg.address.hasPrefix("/-stat/solosw/") {
            guard let n = Int(msg.address.dropFirst("/-stat/solosw/".count)), X32Solo.range.contains(n),
                  let d = arg.doubleValue else {
                log.debug("solo reply ignored reason=malformed address=\(msg.address)")
                return
            }
            if d >= 0.5 { solos.insert(n) } else { solos.remove(n) }
            soloKnown = true
            synced.insert(msg.address)
            schedulePublish()
            return
        }
        if groupAddresses.contains(msg.address) {
            guard let d = arg.doubleValue else { return }
            groupValues[msg.address] = Int(d)
            checkGroups()
            return
        }
        guard let (k, field) = fields[msg.address] else { return }
        var s = strips[k] ?? Strip()
        switch field {
        case .name:
            guard let n = arg.stringValue else { return }
            s.name = n
        case .on:
            guard let d = arg.doubleValue else { return }
            s.on = d >= 0.5
        case .groupOn:
            guard let d = arg.doubleValue else { return }
            s.on = d < 0.5
        case .fader:
            guard let d = arg.doubleValue else { return }
            s.fader = min(1, max(0, d))
        }
        strips[k] = s
        synced.insert(msg.address)
        schedulePublish()
    }

    private func schedulePublish() {
        guard !publishPending else { return }
        publishPending = true
        q.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
            guard let self else { return }
            self.publishPending = false
            let dcas = (1...8).map { n -> MixerDCA in
                let k = Key(kind: .dca, index: n)
                let s = self.strips[k] ?? Strip()
                let name = (s.name?.isEmpty == false) ? s.name! : Self.defaultName(k)
                return MixerDCA(id: n, name: name, muted: !(s.on ?? false), fader: s.fader ?? 0)
            }
            let state = MixerState(channels: self.order.map { ch in
                let s = self.strips[Key(kind: .ch, index: ch)] ?? Strip()
                let name = (s.name?.isEmpty == false) ? s.name! : String(format: "Ch %02d", ch)
                return MixerChannel(id: ch, name: name, role: s.role, muted: !(s.on ?? false), fader: s.fader ?? 0)
            }, dcas: dcas, liveStrips: self.liveStrips, solos: self.soloKnown ? self.solos.sorted() : nil)
            if state != self.lastPublished {
                self.lastPublished = state
                self.hub?.publish(mixer: state)
            }
            let list = self.keys.map { k -> MixerStrip in
                let s = self.strips[k] ?? Strip()
                let name = (s.name?.isEmpty == false) ? s.name! : Self.defaultName(k)
                let locked = self.policy.isTalkback(k.kind, k.index) || (k.kind == .main && !self.policy.allowMain)
                return MixerStrip(kind: k.kind, index: k.index, name: name, muted: !(s.on ?? false), fader: s.fader ?? 0,
                                  locked: locked ? true : nil)
            }
            if list != self.lastStrips {
                self.lastStrips = list
                self.hub?.publish(strips: list)
            }
            let proc = self.processing.values.sorted { ($0.kind.rawValue, $0.index) < ($1.kind.rawValue, $1.index) }
            if proc != self.lastProcessing {
                self.lastProcessing = proc
                self.hub?.publish(processing: proc)
            }
        }
    }

    private func tick() {
        let now = MonotonicClock.nowMs()
        let online = client.isOnline
        let metersFresh = latestMeters != nil && now - lastMeterMono < 1000
        let levelsFresh = latestLevels != nil && now - lastLevelsMono < 1000
        if online, metersFresh, let m = latestMeters {
            hub?.publish(meters: order.map { $0 - 1 < m.count ? m[$0 - 1] : 0 })
        }
        if online, metersFresh || levelsFresh {
            let (bus, main) = levelsFresh ? Self.splitLevels(latestLevels ?? []) : ([], [])
            let m = metersFresh ? latestMeters ?? [] : []
            let aux: [Double]? = m.count >= 40 ? Array(m[32..<40]) : nil
            hub?.publish(levels: MixerLevels(ch: Array(m.prefix(32)), bus: bus, main: main, aux: aux))
        }
        tickCount += 1
        if online, started, tickCount % Self.focusCycleTicks == 0 { pollFocus(limit: Self.focusBatch) }
        // Inspected channel: one strip's ~20 controls re-read every second, so console-side changes show up.
        if online, started, tickCount % 10 == 5 { pollProcessing(limit: 24) }
        updateHealth()
    }

    // MARK: Meter blobs

    /// Meter blob (length prefix already stripped by OSCMessage.decode): int32 LE count, float32 LE values.
    /// Returns at most `max` values normalised with clamp((20*log10(v)+60)/60, 0, 1). Short blobs decode what is there.
    static func parseBlob(_ blob: Data, max limit: Int) -> [Double]? {
        let b = [UInt8](blob)
        guard b.count >= 4 else { return nil }
        func u32(_ i: Int) -> UInt32 {
            UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        }
        let count = min(Int(u32(0)), (b.count - 4) / 4, limit)
        guard count > 0 else { return nil }
        return (0..<count).map { i in
            let v = Double(Float(bitPattern: u32(4 + i * 4)))
            guard v.isFinite, v > 0 else { return 0 }
            return min(1, max(0, (20 * log10(v) + 60) / 60))
        }
    }

    /// /meters/2 layout. UNVERIFIED on a console: bus 1-16, matrix 1-6, main L, main R, mono, then gain reduction.
    /// Decoded by count: anything the blob does not carry stays empty.
    static func splitLevels(_ v: [Double]) -> (bus: [Double], main: [Double]) {
        let bus = Array(v.prefix(16))
        let main = v.count >= 24 ? Array(v[22..<24]) : []
        return (bus, main)
    }

    // MARK: Debug routes (sim mode only; registered by BrainRuntime)

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        server.route("POST", "/debug/mixer/resync") { [weak self] _ in
            guard let self else { return .notFound }
            self.q.async { if self.client.isOnline { self.beginSync() } }
            return DebugRoutes.jsonObject(["ok": true])
        }
    }
}
