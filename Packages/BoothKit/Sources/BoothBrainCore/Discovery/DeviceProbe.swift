// Devices tab "Test" probes. Each is read-only, has a short timeout, and logs one line on failure with the device
// id and a status or error code. Never logs bodies or credentials.
import Foundation
import Network

public struct ProbeResult: Equatable, Sendable {
    public var ok: Bool
    public var text: String
    public init(ok: Bool, text: String) { self.ok = ok; self.text = text }
}

public struct ServiceTypeInfo: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
}

public enum DeviceProbe {
    private static let log = Log("DeviceProbe")

    private static func failed(_ device: String, _ code: String, _ text: String) -> ProbeResult {
        log.warn("test failed device=\(device) status=\(code)")
        return ProbeResult(ok: false, text: text)
    }

    // MARK: X32 / M32

    /// Sends OSC `/xinfo` and waits for the reply `/xinfo ,ssss ip name model firmware`.
    public static func x32Info(host: String, port: Int, timeoutMs: Int = 1500) async -> ProbeResult {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            return failed("mixer", "bad_endpoint", "Enter a host and port.")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        let q = DispatchQueue(label: "booth.probe.x32")
        return await withCheckedContinuation { (cont: CheckedContinuation<ProbeResult, Never>) in
            let once = OneShot(cont) { conn.cancel() }
            @Sendable func finish(_ r: @autoclosure () -> ProbeResult) { if !once.isDone { once.finish(r()) } }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    conn.send(content: OSCMessage("/xinfo").encoded(), completion: .contentProcessed { e in
                        if let e { finish(failed("mixer", errorCode(e), "Send failed.")) }
                    })
                    conn.receiveMessage { data, _, _, e in
                        if let e { finish(failed("mixer", errorCode(e), "No reply (\(errorCode(e)))")); return }
                        guard let data, let m = OSCMessage.decode(data), m.address == "/xinfo" else {
                            finish(failed("mixer", "bad_reply", "Unexpected reply.")); return
                        }
                        let s = m.arguments.compactMap(\.stringValue)
                        guard s.count >= 4 else { finish(failed("mixer", "short_reply", "Unexpected reply.")); return }
                        finish(ProbeResult(ok: true, text: "\(s[2]) \"\(s[1])\" firmware \(s[3])"))
                    }
                case .failed(let e): finish(failed("mixer", errorCode(e), "Could not reach \(host)."))
                default: break
                }
            }
            conn.start(queue: q)
            q.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                finish(failed("mixer", "timeout", "No reply from \(host):\(port) within \(timeoutMs) ms."))
            }
        }
    }

    // MARK: ProPresenter

    /// GET /version on the ProPresenter network API. UNVERIFIED reply keys: name, host_description.
    public static func proPresenterVersion(host: String, port: Int, timeoutMs: Int = 2000) async -> ProbeResult {
        var c = URLComponents()
        c.scheme = "http"; c.host = host.trimmingCharacters(in: .whitespaces); c.port = port; c.path = "/version"
        guard c.host?.isEmpty == false, (1...65535).contains(port), let url = c.url else {
            return failed("propresenter", "bad_endpoint", "Enter a host and port.")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = Double(timeoutMs) / 1000
        cfg.timeoutIntervalForResource = Double(timeoutMs) / 1000
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(from: url)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { return failed("propresenter", "http_\(status)", "HTTP \(status)") }
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let name = obj["name"] as? String
            let version = obj["host_description"] as? String ?? obj["api_version"] as? String
            if name == nil && version == nil { return failed("propresenter", "bad_reply", "HTTP \(status), unexpected reply.") }
            return ProbeResult(ok: true, text: [name, version].compactMap { $0 }.joined(separator: " · "))
        } catch {
            return failed("propresenter", errorCode(error), "Could not reach \(c.host ?? ""):\(port).")
        }
    }

    // MARK: Planning Center (never called with fake credentials; endpoints UNVERIFIED)

    private static func pcoClient(_ secrets: SecretStore) -> PCOClient? {
        guard let id = secrets.appId, let secret = secrets.secret else { return nil }
        return PCOClient(appId: id, secret: secret)
    }

    private static func pcoFailure(_ error: Error) -> ProbeResult {
        if let h = error as? PCOHTTPError {
            return failed("pco", "http_\(h.status)", h.status == 401 ? "Credentials rejected (HTTP 401)." : "HTTP \(h.status)")
        }
        return failed("pco", errorCode(error), "Could not reach Planning Center.")
    }

    /// UNVERIFIED: GET /services/v2/me returns the signed-in person with attribute first_name.
    public static func pcoMe(secrets: SecretStore) async -> ProbeResult {
        guard let client = pcoClient(secrets) else { return failed("pco", "no_credentials", "No credentials stored.") }
        do {
            let me = try await client.get("/me").first
            guard let first = me?.string("first_name") else { return failed("pco", "bad_reply", "Signed in, but no name returned.") }
            return ProbeResult(ok: true, text: "Signed in as \(first)")
        } catch {
            return pcoFailure(error)
        }
    }

    /// UNVERIFIED: GET /services/v2/service_types lists the account's service types (attribute name).
    public static func pcoServiceTypes(secrets: SecretStore) async -> Result<[ServiceTypeInfo], ProbeFailure> {
        guard let client = pcoClient(secrets) else {
            return .failure(ProbeFailure(failed("pco", "no_credentials", "No credentials stored.")))
        }
        do {
            let doc = try await client.get("/service_types", query: [.init(name: "per_page", value: "100")])
            return .success(doc.data.map { ServiceTypeInfo(id: $0.id, name: $0.string("name") ?? "Service type \($0.id)") })
        } catch {
            return .failure(ProbeFailure(pcoFailure(error)))
        }
    }
}

public struct ProbeFailure: Error, Sendable {
    public let result: ProbeResult
    init(_ r: ProbeResult) { result = r }
}
