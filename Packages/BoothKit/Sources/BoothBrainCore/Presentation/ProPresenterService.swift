// ProPresenter REST client (plain http via raw httpRequest). Polls every 500 ms, publishes PPState on change.
import Foundation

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
    private var lastLoggedKey: String?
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
            let uuidChanged = uuid != presentationUUID
            lock.unlock()
            if uuidChanged {
                var count: Int?
                if let uuid, !uuid.isEmpty {
                    if let d = try? await get("/v1/presentation/active"), let o = Self.obj(d),
                       let p = o["presentation"] as? [String: Any] {
                        let groups = p["groups"] as? [[String: Any]] ?? []
                        count = groups.reduce(0) { $0 + (($1["slides"] as? [Any])?.count ?? 0) }
                        if name == nil, let id = p["id"] as? [String: Any] { name = id["name"] as? String }
                    } else {
                        log.debug("presentation fetch failed uuid=\(uuid)")
                    }
                }
                lock.lock(); presentationUUID = uuid; slideCount = count; lock.unlock()
            }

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
                            stageMessage: stage, stageMessageFrom: stage.isEmpty ? nil : ownMessage?.from)
            if uuid == nil { s.presentationName = name }
            state = s
            failures = 0
            lock.unlock()
            publish(s)
            setLink(online: true, detail: nil)
            logSlide(s, uuid: uuid)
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
