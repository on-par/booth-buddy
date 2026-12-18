// HTTP Basic JSON:API client for Planning Center Services v2. Lenient decoding; never logs bodies or credentials.
import Foundation

/// HTTP failure with status code only (no body).
struct PCOHTTPError: Error { let status: Int }

/// One JSON:API resource object, kept loosely typed so unexpected shapes do not break decoding.
struct PCOResource {
    var id: String
    var type: String
    var attributes: [String: Any]
    var relationships: [String: Any]
    var links: [String: Any]

    init(_ d: [String: Any]) {
        if let s = d["id"] as? String { id = s } else if let n = d["id"] as? NSNumber { id = n.stringValue } else { id = "" }
        type = d["type"] as? String ?? ""
        attributes = d["attributes"] as? [String: Any] ?? [:]
        relationships = d["relationships"] as? [String: Any] ?? [:]
        links = d["links"] as? [String: Any] ?? [:]
    }

    func string(_ key: String) -> String? {
        if let s = attributes[key] as? String, !s.isEmpty { return s }
        return nil
    }
    func int(_ key: String) -> Int? {
        if let n = attributes[key] as? NSNumber { return n.intValue }
        if let s = attributes[key] as? String { return Int(s) }
        return nil
    }
    func link(_ key: String) -> String? {
        if let s = links[key] as? String, !s.isEmpty { return s }
        return nil
    }
    /// Related resource id (and type) from relationships[name].data.
    func related(_ name: String) -> (type: String, id: String)? {
        guard let rel = relationships[name] as? [String: Any], let d = rel["data"] as? [String: Any] else { return nil }
        let id: String
        if let s = d["id"] as? String { id = s } else if let n = d["id"] as? NSNumber { id = n.stringValue } else { return nil }
        return (d["type"] as? String ?? "", id)
    }
}

struct PCODocument {
    var data: [PCOResource]
    var included: [PCOResource]
    var links: [String: Any]

    var first: PCOResource? { data.first }
    func included(_ ref: (type: String, id: String)?) -> PCOResource? {
        guard let ref else { return nil }
        return included.first { $0.id == ref.id && (ref.type.isEmpty || $0.type == ref.type) }
    }

    init(json: Any) {
        var out: [PCOResource] = []
        var links: [String: Any] = [:]
        var inc: [PCOResource] = []
        if let root = json as? [String: Any] {
            if let arr = root["data"] as? [[String: Any]] { out = arr.map(PCOResource.init) }
            else if let one = root["data"] as? [String: Any] { out = [PCOResource(one)] }
            if let i = root["included"] as? [[String: Any]] { inc = i.map(PCOResource.init) }
            links = root["links"] as? [String: Any] ?? [:]
        }
        data = out; included = inc; self.links = links
    }
}

final class PCOClient: @unchecked Sendable {
    static let base = "https://api.planningcenteronline.com/services/v2"
    private let session: URLSession
    private let authHeader: String
    private let log = Log("PCO")

    init(appId: String, secret: String) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 20
        session = URLSession(configuration: cfg)
        authHeader = "Basic " + Data("\(appId):\(secret)".utf8).base64EncodedString()
    }

    private func url(_ pathOrURL: String, _ query: [URLQueryItem]) throws -> URL {
        let full = pathOrURL.hasPrefix("http") ? pathOrURL : Self.base + pathOrURL
        guard var c = URLComponents(string: full), c.scheme == "https", c.host == "api.planningcenteronline.com" else {
            throw ServiceError("Invalid PCO URL")
        }
        if !query.isEmpty { c.queryItems = (c.queryItems ?? []) + query }
        guard let u = c.url else { throw ServiceError("Invalid PCO URL") }
        return u
    }

    private func send(_ method: String, _ pathOrURL: String, _ query: [URLQueryItem]) async throws -> Data {
        var req = URLRequest(url: try url(pathOrURL, query))
        req.httpMethod = method
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ServiceError("PCO: bad response") }
        guard (200..<300).contains(http.statusCode) else { throw PCOHTTPError(status: http.statusCode) }
        return data
    }

    func get(_ pathOrURL: String, query: [URLQueryItem] = []) async throws -> PCODocument {
        let data = try await send("GET", pathOrURL, query)
        do { return PCODocument(json: try JSONSerialization.jsonObject(with: data)) } catch {
            log.warn("GET decode failed error=\(errorCode(error))")
            throw ServiceError("PCO: unreadable response")
        }
    }

    func post(_ pathOrURL: String) async throws {
        _ = try await send("POST", pathOrURL, [])
    }

    // MARK: Resources

    /// Configured plan, else the next future plan.
    func plan(serviceTypeId: String, planId: String?) async throws -> PCOResource? {
        let st = "/service_types/\(serviceTypeId)/plans"
        if let planId, !planId.isEmpty { return try await get("\(st)/\(planId)").first }
        return try await get(st, query: [.init(name: "filter", value: "future"), .init(name: "order", value: "sort_date"),
                                         .init(name: "per_page", value: "1")]).first
    }

    func items(serviceTypeId: String, planId: String) async throws -> [PCOResource] {
        try await get("/service_types/\(serviceTypeId)/plans/\(planId)/items", query: [.init(name: "per_page", value: "100")]).data
    }

    func teamMembers(serviceTypeId: String, planId: String) async throws -> [PCOResource] {
        try await get("/service_types/\(serviceTypeId)/plans/\(planId)/team_members",
                      query: [.init(name: "per_page", value: "100")]).data
    }

    /// The Services person behind these credentials. UNVERIFIED: path /services/v2/me from the API docs, and that its id
    /// is the same id the Live `controller` relationship carries.
    func me() async throws -> PCOResource? {
        try await get("/me").first
    }

    /// Live document for the plan's own `live` link (path is never hardcoded).
    func live(url liveURL: String) async throws -> PCODocument {
        try await get(liveURL, query: [.init(name: "include", value: "current_item_time,next_item_time,controller")])
    }

    /// POST {live self link}/{action}. UNVERIFIED actions: go_to_next_item, go_to_previous_item, toggle_control.
    func liveAction(selfLink: String, action: String) async throws {
        var base = selfLink
        while base.hasSuffix("/") { base.removeLast() }
        try await post(base + "/" + action)
    }
}
