// Planning Center Services polling service. Live every 3 s, roster/plan every 60 s. Unverified against the live API:
// every step is defensive and fails soft to a link status. Never logs credentials or response bodies.
import Foundation

public final class PCOPlanService: PlanService, @unchecked Sendable {
    private let config: BrainConfig.PCO
    private let secrets: SecretStore
    private let log = Log("PCO")
    private let lock = NSLock()
    private var hub: BrainHub?
    private var task: Task<Void, Never>?
    private var client: PCOClient?

    // Mutable poll state (guarded by lock).
    private var planRes: PCOResource?
    private var itemRes: [PCOResource] = []
    private var liveURL: String?
    private var liveSelf: String?
    private var state = PCOState()
    private var controllerName: String?
    private var controllerId: String?
    /// The Brain account's own Services person id (from /me), nil until resolved.
    private var meId: String?
    private var controlDenied = false
    private var lastLink: LinkStatus?

    public init(config: BrainConfig.PCO, secrets: SecretStore) {
        self.config = config
        self.secrets = secrets
    }

    public func start(hub: BrainHub) {
        lock.lock(); defer { lock.unlock() }
        self.hub = hub
        guard let stId = config.serviceTypeId, !stId.isEmpty,
              let appId = secrets.appId, let secret = secrets.secret else {
            log.info("PCO not configured (credentials or serviceTypeId missing)")
            publishLink(.init(id: .pco, status: .disabled, detail: "PCO not configured"))
            return
        }
        client = PCOClient(appId: appId, secret: secret)
        publishLink(.init(id: .pco, status: .connecting, detail: nil))
        task?.cancel()
        task = Task { [weak self] in await self?.pollLoop(serviceTypeId: stId) }
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        task?.cancel(); task = nil
        client = nil; hub = nil
    }

    // MARK: Control

    /// Re-reads Live first, then refuses with stale_state unless `expectItemId` is still the current item.
    public func advance(_ direction: Direction, expectItemId: String?) async throws {
        if let expectItemId {
            try await freshLive()
            let current = locked { state.currentItemId }
            guard current == expectItemId else {
                log.debug("advance refused stale expect=\(expectItemId) current=\(current ?? "none")")
                throw ServiceError("Plan changed; try again", code: .staleState)
            }
        }
        try await advance(direction)
    }

    public func advance(_ direction: Direction) async throws {
        let (client, selfLink) = try controlTarget()
        let action = direction == .next ? "go_to_next_item" : "go_to_previous_item"
        do {
            try await client.liveAction(selfLink: selfLink, action: action)
        } catch let e as PCOHTTPError {
            log.warn("advance failed status=\(e.status)")
            if e.status == 401 || e.status == 403 {
                await refreshAfterDenied()
                throw ServiceError("Not the PCO Live controller", code: .notController)
            }
            throw ServiceError("PCO advance failed (HTTP \(e.status))")
        } catch {
            log.warn("advance failed error=\(errorCode(error))")
            throw ServiceError("PCO advance failed")
        }
        locked { controlDenied = false }
        await pollLive()
        let (title, h): (String?, BrainHub?) = locked {
            (state.currentIndex.flatMap { $0 < state.items.count ? state.items[$0].title : nil }, hub)
        }
        if let title { h?.record(FlightDraft(kind: .auto, source: .pco, text: "PCO: \(title)")) }
    }

    /// Legacy pco.takeControl: the take path only, never a blind toggle.
    public func takeControl() async throws { try await control(.take, confirmed: false) }

    /// PCO only offers toggle_control (UNVERIFIED), so the controller is re-read first and the toggle is sent only when it
    /// moves control the way `action` asks. Unknown own identity = refuse (a toggle could otherwise release).
    public func control(_ action: PCOControlAction, confirmed: Bool) async throws {
        let (client, selfLink) = try controlTarget()
        let me = try await resolveMe(client)
        try await freshLive()
        let (current, name) = locked { (controllerId, controllerName) }
        switch action {
        case .take:
            if current == me { return }
            if current != nil && !confirmed {
                throw ServiceError("\(name ?? "Someone else") controls PCO Live", code: .confirmRequired)
            }
        case .release:
            guard current == me else { throw ServiceError("Not the PCO Live controller", code: .notController) }
        }
        do {
            try await client.liveAction(selfLink: selfLink, action: "toggle_control")
        } catch let e as PCOHTTPError {
            log.warn("toggle_control failed action=\(action.rawValue) status=\(e.status)")
            throw ServiceError(e.status == 401 || e.status == 403 ? "Not allowed to control PCO Live" : "PCO control failed (HTTP \(e.status))")
        } catch {
            log.warn("toggle_control failed action=\(action.rawValue) error=\(errorCode(error))")
            throw ServiceError("PCO control failed")
        }
        locked { controlDenied = false }
        try await freshLive()
        let after = locked { controllerId }
        guard action == .take ? after == me : after != me else {
            log.warn("toggle_control not confirmed action=\(action.rawValue)")
            throw ServiceError("PCO Live control did not change")
        }
    }

    /// The Brain account's own Services person id (cached).
    private func resolveMe(_ client: PCOClient) async throws -> String {
        if let id = locked({ meId }) { return id }
        do {
            guard let id = try await client.me()?.id, !id.isEmpty else {
                log.warn("me lookup returned no person")
                throw ServiceError("PCO account identity unknown")
            }
            locked { meId = id }
            return id
        } catch let e as PCOHTTPError {
            log.warn("me lookup failed status=\(e.status)")
            throw ServiceError("PCO account identity unknown (HTTP \(e.status))")
        } catch let e as ServiceError {
            throw e
        } catch {
            log.warn("me lookup failed error=\(errorCode(error))")
            throw ServiceError("PCO account identity unknown")
        }
    }

    /// Live re-read that throws instead of failing soft.
    private func freshLive() async throws {
        let (c, url) = locked { (client, liveURL) }
        guard let c, let url else { throw ServiceError("PCO Live is not available yet") }
        do {
            let doc = try await c.live(url: url)
            mapAndPublish(live: doc)
            setLink(.init(id: .pco, status: .connected, detail: nil))
        } catch {
            reportFailure(error, what: "live")
            throw ServiceError("PCO Live unreachable" + ((error as? PCOHTTPError).map { " (HTTP \($0.status))" } ?? ""))
        }
    }

    private func controlTarget() throws -> (PCOClient, String) {
        lock.lock(); defer { lock.unlock() }
        guard let client else { throw ServiceError("PCO not configured") }
        guard let link = liveSelf ?? liveURL else { throw ServiceError("PCO Live is not available yet") }
        return (client, link)
    }

    private func refreshAfterDenied() async {
        locked { controlDenied = true }
        await pollLive()
    }

    // MARK: Polling

    private func pollLoop(serviceTypeId: String) async {
        var tick = 0
        while !Task.isCancelled {
            if tick % 20 == 0 { await refreshPlan(serviceTypeId: serviceTypeId) }
            await pollLive()
            tick += 1
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        }
    }

    private func currentClient() -> PCOClient? { locked { client } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Plan, items and roster (every 60 s).
    private func refreshPlan(serviceTypeId: String) async {
        guard let client = currentClient() else { return }
        do {
            guard let plan = try await client.plan(serviceTypeId: serviceTypeId, planId: config.planId) else {
                locked { planRes = nil; itemRes = []; liveURL = nil; liveSelf = nil }
                setLink(.init(id: .pco, status: .offline, detail: "No upcoming plan"))
                return
            }
            let items = try await client.items(serviceTypeId: serviceTypeId, planId: plan.id)
            locked {
                planRes = plan; itemRes = items
                liveURL = plan.link("live")
                if liveSelf == nil { liveSelf = liveURL }
            }
            await publishRoster(client: client, serviceTypeId: serviceTypeId, planId: plan.id)
            if locked({ meId }) == nil {
                do { _ = try await resolveMe(client) } catch { log.debug("me not resolved error=\(errorCode(error))") }
            }
            mapAndPublish(live: nil)
            setLink(.init(id: .pco, status: .connected, detail: nil))
        } catch {
            reportFailure(error, what: "plan")
        }
    }

    private func publishRoster(client: PCOClient, serviceTypeId: String, planId: String) async {
        do {
            let res = try await client.teamMembers(serviceTypeId: serviceTypeId, planId: planId)
            let members = res.map { r in
                TeamMember(id: r.id, name: r.string("name") ?? "Unknown",
                           position: r.string("team_position_name") ?? "", status: r.string("status") ?? "U")
            }
            let h = locked { hub }
            h?.publish(team: TeamState(members: members))
        } catch {
            log.warn("roster failed error=\(errorCode(error))" + ((error as? PCOHTTPError).map { " status=\($0.status)" } ?? ""))
        }
    }

    private func pollLive() async {
        guard locked({ client != nil && liveURL != nil }) else { return }
        do { try await freshLive() } catch { log.debug("live poll failed error=\(errorCode(error))") }
    }

    private func reportFailure(_ error: Error, what: String) {
        if let e = error as? PCOHTTPError {
            log.warn("\(what) request failed status=\(e.status)")
            setLink(.init(id: .pco, status: .offline, detail: "HTTP \(e.status)"))
        } else {
            log.warn("\(what) request failed error=\(errorCode(error))")
            setLink(.init(id: .pco, status: .offline, detail: "Unreachable"))
        }
    }

    // MARK: Mapping

    private func mapAndPublish(live: PCODocument?) {
        lock.lock()
        var currentId: String?
        var liveStart: Int64?
        if let live, let liveRes = live.first {
            liveSelf = liveRes.link("self") ?? liveSelf
            if let ict = live.included(liveRes.related("current_item_time")) {
                currentId = ict.related("item")?.id ?? ict.string("item_id")
                liveStart = ict.string("live_start_at").flatMap(Self.parseDate)
            }
            controllerId = liveRes.related("controller")?.id
            controllerName = live.included(liveRes.related("controller")).flatMap {
                $0.string("name") ?? $0.string("full_name") ?? $0.string("first_name")
            }
        } else if let id = state.currentItemId {
            currentId = id; liveStart = state.liveStartMs
        }
        let items = Self.mapItems(itemRes, plan: planRes, currentId: currentId)
        let idx = items.firstIndex { $0.status == .current }
        let s = PCOState(serviceLabel: Self.label(planRes), items: items, currentItemId: idx.map { items[$0].id },
                         currentIndex: idx, liveStartMs: idx == nil ? nil : liveStart,
                         controllerName: controllerName, canControl: !controlDenied,
                         controllerIsMe: meId.map { $0 == controllerId }, controllerId: controllerId)
        let changed = s != state
        state = s
        let h = hub
        lock.unlock()
        if changed { h?.publish(pco: s) }
    }

    private static func mapItems(_ res: [PCOResource], plan: PCOResource?, currentId: String?) -> [PlanItem] {
        let sorted = res.sorted { ($0.int("sequence") ?? 0) < ($1.int("sequence") ?? 0) }
        let curIdx = currentId.flatMap { id in sorted.firstIndex { $0.id == id } }
        var t: Int64? = plan?.string("sort_date").flatMap(parseDate)
        var out: [PlanItem] = []
        for (i, r) in sorted.enumerated() {
            let kind: PlanItemKind
            switch r.string("item_type") {
            case "song": kind = .song
            case "header": kind = .header
            case "media": kind = .media
            default: kind = .item
            }
            let len = max(0, r.int("length") ?? 0)
            let status: PlanItemStatus
            if let curIdx { status = i < curIdx ? .done : (i == curIdx ? .current : .upcoming) } else { status = .upcoming }
            out.append(PlanItem(id: r.id, title: r.string("title") ?? "Untitled", kind: kind, lengthSec: len,
                                scheduledStartMs: t, detail: r.string("description"), status: status))
            if let cur = t { t = cur + Int64(len) * 1000 }
        }
        return out
    }

    private static func label(_ plan: PCOResource?) -> String {
        guard let plan else { return "" }
        let parts = [plan.string("dates"), plan.string("title") ?? plan.string("series_title")].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    private static func parseDate(_ s: String) -> Int64? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    // MARK: Link

    private func setLink(_ link: LinkStatus) {
        lock.lock(); defer { lock.unlock() }
        publishLink(link)
    }

    /// Caller holds the lock.
    private func publishLink(_ link: LinkStatus) {
        guard link != lastLink else { return }
        lastLink = link
        hub?.publish(link: link)
    }
}
