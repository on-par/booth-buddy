// ProPresenter REST client (plain http via raw httpRequest). Polls every 500 ms, publishes PPState on change.
// ProPresenter 7 Network API paths used here:
//   GET    /v1/status/slide, /v1/presentation/slide_index, /v1/presentation/active
//   GET    /v1/trigger/next, /v1/trigger/previous
//   GET/PUT/DELETE /v1/stage/message
//   GET    /v1/presentation/active/{index}/trigger   UNVERIFIED against a live ProPresenter
//   GET    /v1/timers, /v1/timers/current             UNVERIFIED against a live ProPresenter
//   GET    /v1/timer/{id}/{start|stop|reset}          UNVERIFIED against a live ProPresenter
//   GET    /v1/presentation/{uuid}/thumbnail/{index}  UNVERIFIED against a live ProPresenter (live slide image)
import Foundation
import BoothProtocol

public final class ProPresenterService: PresentationService, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let simulated: Bool
    private let log = Log("ProPresenter")
    private let lock = SimpleLock()

    private weak var hub: BrainHub?
    private var task: Task<Void, Never>?
    private var state = PPState()
    private var published: PPState?
    private var failures = 0
    private var linkOnline: Bool?
    private var lastLinkDetail: String?
    private var presentationUUID: String?
    private var slideCount: Int?
    private var slides: [PPSlide]?
    private var timers: [PPTimerState]?
    /// Timer uuid -> true when it counts down (only countdown timers get remainingSec).
    private var timerCountdown: [String: Bool] = [:]
    private var timersFailing = false
    private var lastLoggedKey: String?
    /// Live slide image: the uuid#index it shows, and when a failed fetch may be retried.
    private var thumbKey: String?
    private var thumbRetryMono: Int64 = 0
    private var thumbFetching = false
    static let thumbMaxBytes = 600_000
    /// Stage message sent through Booth Buddy, with its sender.
    private var ownMessage: (text: String, from: String)?

    public init(host: String, port: Int, simulated: Bool) {
        self.host = host; self.port = port; self.simulated = simulated
    }

    public func start(hub: BrainHub) {
        lock.lock()
        self.hub = hub
        task?.cancel()
        lock.unlock()
        let t = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        lock.lock(); task = t; lock.unlock()
    }

    public func stop() {
        lock.lock(); task?.cancel(); task = nil; lock.unlock()
    }

    public func trigger(_ action: SlideAction) async throws {
        let path = action == .next ? "/v1/trigger/next" : "/v1/trigger/previous"
        _ = try await send("GET", path, nil)
        await poll()
    }

    public func setStageMessage(_ text: String, from: String?) async throws {
        let body = try JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed])
        _ = try await send("PUT", "/v1/stage/message", body)
        lock.lock()
        if let from, !from.isEmpty { ownMessage = (text, from) } else { ownMessage = nil }
        lock.unlock()
        await poll()
    }

    public func clearStageMessage() async throws {
        _ = try await send("DELETE", "/v1/stage/message", nil)
        lock.lock(); ownMessage = nil; lock.unlock()
        await poll()
    }

    public func trigger(index: Int, presentationUUID: String?) async throws {
        // Re-read the active presentation so the expect check runs against what ProPresenter shows now.
        let data: Data
        do { data = try await get("/v1/presentation/active") } catch {
            log.warn("jump refused index=\(index) reason=active-fetch-failed")
            throw ServiceError("ProPresenter unreachable")
        }
        guard let active = Self.activePresentation(data), !active.uuid.isEmpty else {
            throw ServiceError("No active presentation")
        }
        if let expect = presentationUUID, expect != active.uuid {
            log.info("jump refused index=\(index) reason=stale_state")
            throw ServiceError("Presentation changed", code: .staleState)
        }
        guard index >= 0 && index < active.slides.count else {
            throw ServiceError("Slide \(index + 1) is out of range (\(active.slides.count) slides)")
        }
        _ = try await send("GET", "/v1/presentation/active/\(index)/trigger", nil)
        for _ in 0..<6 {
            await poll()
            lock.lock(); let s = state; lock.unlock()
            if s.slideIndex == index && s.presentationUUID == active.uuid { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        log.warn("jump read-back mismatch index=\(index)")
        throw ServiceError("ProPresenter did not move to slide \(index + 1)")
    }

    public func timer(id: String, op: TimerOp) async throws {
        lock.lock(); var known = timers?.first { $0.id == id }; lock.unlock()
        if known == nil {
            await poll()
            lock.lock(); known = timers?.first { $0.id == id }; lock.unlock()
        }
        guard let t = known, let safe = t.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) else {
            throw ServiceError("Unknown timer")
        }
        _ = try await send("GET", "/v1/timer/\(safe)/\(op.rawValue)", nil)
        for _ in 0..<6 {
            await poll()
            lock.lock(); let now = timers?.first { $0.id == id }; lock.unlock()
            switch op {
            case .start: if let now, Self.isRunning(now.state) { return }
            case .stop: if let now, !Self.isRunning(now.state) { return }
            case .reset: return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        log.warn("timer read-back mismatch id=\(t.id) op=\(op.rawValue)")
        throw ServiceError("Timer \(t.name) did not \(op.rawValue)")
    }

    static func isRunning(_ state: String) -> Bool { state == "running" || state == "overrunning" }

    // MARK: Requests

    private func send(_ method: String, _ path: String, _ body: Data?) async throws -> Data {
        do {
            let (status, data) = try await httpRequest(host: host, port: UInt16(clamping: port), method: method,
                                                       path: path, body: body, timeout: 3)
            guard (200..<300).contains(status) else {
                log.warn("command failed method=\(method) path=\(path) status=\(status)")
                throw ServiceError("ProPresenter error (HTTP \(status))")
            }
            return data
        } catch let e as ServiceError {
            throw e
        } catch {
            log.warn("command failed method=\(method) path=\(path) error=\(errorCode(error))")
            throw ServiceError("ProPresenter unreachable")
        }
    }

    private enum PollFailure: Error { case http(Int), other(String) }

    private func get(_ path: String) async throws -> Data {
        do {
            let (status, data) = try await httpRequest(host: host, port: UInt16(clamping: port), method: "GET",
                                                       path: path, timeout: 2)
            guard (200..<300).contains(status) else { throw PollFailure.http(status) }
            return data
        } catch let e as PollFailure {
            throw e
        } catch {
            throw PollFailure.other(errorCode(error))
        }
    }

    private static func obj(_ d: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private static func slide(_ any: Any?) -> Slide? {
        guard let o = any as? [String: Any] else { return nil }
        let text = o["text"] as? String ?? ""
        let uuid = o["uuid"] as? String ?? ""
        if text.isEmpty && uuid.isEmpty { return nil }
        return Slide(text: text, notes: o["notes"] as? String ?? "", uuid: uuid)
    }

    /// /v1/presentation/active -> uuid, name, flattened slides (index runs across groups).
    private static func activePresentation(_ d: Data) -> (uuid: String, name: String?, slides: [PPSlide])? {
        guard let o = obj(d), let p = o["presentation"] as? [String: Any] else { return nil }
        let id = p["id"] as? [String: Any]
        var out: [PPSlide] = []
        for g in p["groups"] as? [[String: Any]] ?? [] {
            let group = (g["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            for sl in g["slides"] as? [[String: Any]] ?? [] {
                let label = (sl["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                out.append(PPSlide(index: out.count, label: label, text: sl["text"] as? String ?? "", group: group))
            }
        }
        return (id?["uuid"] as? String ?? "", id?["name"] as? String, out)
    }

    /// "[-]HH:MM:SS" (or "MM:SS") -> seconds.
    static func seconds(_ display: String) -> Int? {
        let neg = display.hasPrefix("-")
        let parts = display.drop { $0 == "-" }.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(where: { $0 == nil }) else { return nil }
        let v = parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
        return neg ? -v : v
    }

    /// Timers are optional: a failure leaves the slide poll healthy and publishes timers = nil.
    private func pollTimers() async -> [PPTimerState]? {
        do {
            let d = try await get("/v1/timers/current")
            guard let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else {
                throw PollFailure.other("bad-json")
            }
            let rows: [(id: String, name: String, time: String, state: String)] = arr.compactMap { t in
                let id = t["id"] as? [String: Any]
                guard let uuid = id?["uuid"] as? String, !uuid.isEmpty else { return nil }
                return (uuid, id?["name"] as? String ?? "Timer", t["time"] as? String ?? "", t["state"] as? String ?? "stopped")
            }
            lock.lock(); let needConfig = rows.contains { timerCountdown[$0.id] == nil }; lock.unlock()
            if needConfig {
                var kinds: [String: Bool] = [:]
                if let cd = try? await get("/v1/timers"),
                   let cfg = (try? JSONSerialization.jsonObject(with: cd)) as? [[String: Any]] {
                    for c in cfg {
                        guard let uuid = (c["id"] as? [String: Any])?["uuid"] as? String else { continue }
                        kinds[uuid] = c["countdown"] != nil || c["count_down_to_time"] != nil
                    }
                } else {
                    log.debug("timer config fetch failed")
                }
                for r in rows where kinds[r.id] == nil { kinds[r.id] = false }
                lock.lock(); timerCountdown = kinds; lock.unlock()
            }
            lock.lock()
            let kinds = timerCountdown
            if timersFailing { log.info("timers readable again") }
            timersFailing = false
            lock.unlock()
            return rows.map { r in
                PPTimerState(id: r.id, name: r.name, state: r.state, display: r.time,
                             remainingSec: kinds[r.id] == true ? Self.seconds(r.time) : nil)
            }
        } catch {
            let detail: String
            if case PollFailure.http(let c) = error { detail = "HTTP \(c)" }
            else if case PollFailure.other(let c) = error { detail = c }
            else { detail = errorCode(error) }
            lock.lock(); let first = !timersFailing; timersFailing = true; lock.unlock()
            if first { log.debug("timers poll failed detail=\(detail)") }
            return nil
        }
    }

    // MARK: Poll

    private func poll() async {
        do {
            let statusData = try await get("/v1/status/slide")
            let status = Self.obj(statusData)
            let idxObj = Self.obj((try? await get("/v1/presentation/slide_index")) ?? Data())
            let stageData = try? await get("/v1/stage/message")

            let pi = idxObj?["presentation_index"] as? [String: Any]
            let index = pi?["index"] as? Int
            let pid = pi?["presentation_id"] as? [String: Any]
            let uuid = pid?["uuid"] as? String
            var name = pid?["name"] as? String

            lock.lock()
            let needSlides = uuid != presentationUUID || (slides == nil && uuid?.isEmpty == false)
            lock.unlock()
            if needSlides {
                if let uuid, !uuid.isEmpty {
                    if let d = try? await get("/v1/presentation/active"), let active = Self.activePresentation(d) {
                        if name == nil { name = active.name }
                        lock.lock(); presentationUUID = uuid; slides = active.slides; slideCount = active.slides.count; lock.unlock()
                    } else {
                        // Keep the uuid unset so the next poll retries the fetch.
                        log.debug("presentation fetch failed uuid=\(uuid)")
                        lock.lock(); presentationUUID = nil; slides = nil; slideCount = nil; lock.unlock()
                    }
                } else {
                    lock.lock(); presentationUUID = uuid; slides = nil; slideCount = nil; lock.unlock()
                }
            }
            let timerList = await pollTimers()

            var stage = ""
            if let stageData {
                if let s = try? JSONSerialization.jsonObject(with: stageData, options: [.fragmentsAllowed]) as? String {
                    stage = s
                } else {
                    stage = String(decoding: stageData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            lock.lock()
            if let own = ownMessage, own.text != stage { ownMessage = nil }
            var s = PPState(presentationName: name ?? state.presentationName,
                            slideIndex: index, slideCount: slideCount,
                            current: Self.slide(status?["current"]), next: Self.slide(status?["next"]),
                            stageMessage: stage, stageMessageFrom: stage.isEmpty ? nil : ownMessage?.from,
                            presentationUUID: presentationUUID, slides: slides, timers: timerList)
            if uuid == nil { s.presentationName = name }
            timers = timerList
            state = s
            failures = 0
            lock.unlock()
            publish(s)
            setLink(online: true, detail: nil)
            logSlide(s, uuid: uuid)
            refreshThumbnail(uuid: uuid, index: index)
        } catch {
            let detail: String
            if case PollFailure.http(let c) = error { detail = "HTTP \(c)" }
            else if case PollFailure.other(let c) = error { detail = c }
            else { detail = errorCode(error) }
            lock.lock(); failures += 1; let f = failures; lock.unlock()
            log.debug("poll failed count=\(f) detail=\(detail)")
            if f >= 3 { setLink(online: false, detail: detail) }
        }
    }

    /// Fetches the live slide image once per slide change (off the poll loop). A failure publishes no image and is
    /// retried after 5 s; ProPresenter versions without the endpoint just keep the text view on clients.
    private func refreshThumbnail(uuid: String?, index: Int?) {
        let key = uuid.flatMap { u in index.map { "\(u)#\($0)" } }
        let now = MonotonicClock.nowMs()
        lock.lock()
        let changed = key != thumbKey
        let retry = !changed && key != nil && thumbRetryMono != 0 && now >= thumbRetryMono
        guard (changed || retry), !thumbFetching else { lock.unlock(); return }
        thumbKey = key
        thumbFetching = key != nil
        let h = hub
        lock.unlock()
        guard let uuid, let index, let safe = uuid.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) else {
            h?.publish(ppThumbnail: nil)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            var image: Data?
            if let d = try? await self.get("/v1/presentation/\(safe)/thumbnail/\(index)?quality=480&thumbnail_type=jpeg"),
               d.count > 4, d.count <= Self.thumbMaxBytes, Self.isImage(d) {
                image = d
            }
            self.lock.lock()
            self.thumbFetching = false
            let stillCurrent = self.thumbKey == key
            self.thumbRetryMono = image == nil ? MonotonicClock.nowMs() + 5000 : 0
            self.lock.unlock()
            guard stillCurrent else { return }
            if image == nil { self.log.debug("thumbnail unavailable index=\(index)") }
            h?.publish(ppThumbnail: PPThumbnail(presentationUUID: uuid, slideIndex: index, jpeg: image?.base64EncodedString()))
        }
    }

    /// JPEG (FF D8) or PNG (89 50 4E 47).
    static func isImage(_ d: Data) -> Bool {
        let b = [UInt8](d.prefix(4))
        return (b.count >= 2 && b[0] == 0xFF && b[1] == 0xD8) || b == [0x89, 0x50, 0x4E, 0x47]
    }

    private func publish(_ s: PPState) {
        lock.lock()
        let changed = published != s
        if changed { published = s }
        let h = hub
        lock.unlock()
        if changed { h?.publish(pp: s) }
    }

    private func setLink(online: Bool, detail: String?) {
        lock.lock()
        let changed = linkOnline != online || (!online && lastLinkDetail != detail)
        linkOnline = online; lastLinkDetail = detail
        let h = hub
        lock.unlock()
        guard changed else { return }
        if online {
            h?.publish(link: LinkStatus(id: .propresenter, status: simulated ? .sim : .connected,
                                        detail: simulated ? "ProPresenter simulator" : nil))
        } else {
            h?.publish(link: LinkStatus(id: .propresenter, status: .offline, detail: detail))
        }
    }

    private func logSlide(_ s: PPState, uuid: String?) {
        guard let idx = s.slideIndex else { return }
        let key = "\(uuid ?? "")#\(idx)"
        lock.lock()
        let isNew = lastLoggedKey != key
        lastLoggedKey = key
        let h = hub
        lock.unlock()
        guard isNew else { return }
        let first = s.current?.text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let total = s.slideCount.map(String.init) ?? "?"
        h?.record(FlightDraft(kind: .auto, source: .propresenter, text: "Slide \(idx + 1)/\(total): \(first)"))
    }
}
