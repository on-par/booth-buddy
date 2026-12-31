// Tiny HTTP/1.1 server (route table, one request per connection) and a raw HTTP client
// that handles Content-Length and chunked responses. Stable since protocol v1.
import Foundation
import Network
import BoothSupport

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var contentType: String
    public var body: Data
    /// Extra response headers.
    public var headers: [String: String]
    public init(status: Int = 200, contentType: String = "application/json", body: Data = Data(), headers: [String: String] = [:]) {
        self.status = status; self.contentType = contentType; self.body = body; self.headers = headers
    }
    public static func json(_ data: Data, status: Int = 200) -> HTTPResponse { HTTPResponse(status: status, body: data) }
    public static func text(_ s: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(s.utf8))
    }
    public static let notFound = HTTPResponse.text("not found", status: 404)
}

public final class MiniHTTPServer: @unchecked Sendable {
    public typealias Handler = (HTTPRequest) async -> HTTPResponse
    public let port: UInt16
    private let loopbackOnly: Bool
    private let queue = DispatchQueue(label: "booth.minihttp")
    private var listener: NWListener?
    private var routes: [String: Handler] = [:]
    private let log = Log("MiniHTTP")

    /// `loopbackOnly` = acceptLocalOnly: bind to 127.0.0.1.
    public init(port: UInt16, loopbackOnly: Bool) {
        self.port = port; self.loopbackOnly = loopbackOnly
    }

    /// Route key is "METHOD /path" (no query), e.g. "GET /health". Register before start().
    public func route(_ method: String, _ path: String, _ handler: @escaping Handler) {
        routes["\(method.uppercased()) \(path)"] = handler
    }

    public func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if loopbackOnly, let p = NWEndpoint.Port(rawValue: port) {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: p)
        }
        // requiredLocalEndpoint already carries the port; passing `on:` as well fails with EINVAL.
        let l = loopbackOnly ? try NWListener(using: params) : try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self] st in
            if case .failed(let e) = st { self?.log.warn("http listener failed port=\(self?.port ?? 0) error=\(errorCode(e))") }
        }
        listener = l
        l.start(queue: queue)
    }

    public func stop() { listener?.cancel(); listener = nil }

    /// Cancels the listener and waits until it is torn down so the port can be re-bound.
    public func stopAndWait() async {
        guard let l = listener else { return }
        listener = nil
        await awaitCancelled(l, queue: queue, log: log, what: "http port=\(port)")
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = MiniHTTPServer.parse(buf) {
                self.dispatch(req, on: c)
            } else if err != nil || done {
                if let err { self.log.debug("http read error=\(errorCode(err))") }
                c.cancel()
            } else if buf.count > 1_048_576 {
                self.log.warn("http request too large bytes=\(buf.count)")
                c.cancel()
            } else {
                self.read(c, buffer: buf)
            }
        }
    }

    private func dispatch(_ req: HTTPRequest, on c: NWConnection) {
        let handler = routes["\(req.method) \(req.path)"]
        Task {
            let resp = await handler?(req) ?? .notFound
            var head = "HTTP/1.1 \(resp.status) \(MiniHTTPServer.reason(resp.status))\r\n"
            for (name, value) in resp.headers.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
            head += "Content-Type: \(resp.contentType)\r\nContent-Length: \(resp.body.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8); out.append(resp.body)
            c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    static func parse(_ buf: Data) -> HTTPRequest? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headText = String(decoding: buf[..<sep.lowerBound], as: UTF8.self)
        var lines = headText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        // A negative length would trap when the body is sliced.
        let len = max(0, Int(headers["content-length"] ?? "0") ?? 0)
        let bodyStart = sep.upperBound
        guard buf.count - bodyStart >= len else { return nil }
        let body = buf[bodyStart..<(bodyStart + len)]
        let target = String(first[1])
        let comps = URLComponents(string: "http://x" + target)
        var query: [String: String] = [:]
        for q in comps?.queryItems ?? [] { query[q.name] = q.value ?? "" }
        return HTTPRequest(method: String(first[0]).uppercased(), path: comps?.path ?? target, query: query,
                           headers: headers, body: Data(body))
    }

    static func reason(_ s: Int) -> String {
        switch s { case 200: return "OK"; case 202: return "Accepted"; case 204: return "No Content"; case 400: return "Bad Request"
        case 401: return "Unauthorized"; case 403: return "Forbidden"; case 404: return "Not Found"
        case 405: return "Method Not Allowed"; case 409: return "Conflict"; case 413: return "Content Too Large"
        case 415: return "Unsupported Media Type"; default: return "Status" }
    }
}

public enum MiniHTTPClientError: Error { case badResponse, timeout, connection(String) }

/// Raw HTTP/1.1 request over NWConnection (plain http; no ATS involvement). Returns (status, body).
public func httpRequest(host: String, port: UInt16, method: String, path: String, body: Data? = nil,
                        contentType: String = "application/json", timeout: TimeInterval = 3) async throws -> (Int, Data) {
    guard let p = NWEndpoint.Port(rawValue: port) else { throw MiniHTTPClientError.connection("bad_port") }
    let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
    let q = DispatchQueue(label: "booth.httpclient")
    final class Box: @unchecked Sendable { var done = false; var buf = Data() }
    let box = Box()
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int, Data), Error>) in
        func finish(_ r: Result<(Int, Data), Error>) {
            guard !box.done else { return }
            box.done = true
            conn.cancel()
            cont.resume(with: r)
        }
        q.asyncAfter(deadline: .now() + timeout) { finish(.failure(MiniHTTPClientError.timeout)) }
        conn.stateUpdateHandler = { st in
            switch st {
            case .ready:
                var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\nAccept: */*\r\n"
                if let body { head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n" }
                head += "\r\n"
                var out = Data(head.utf8); if let body { out.append(body) }
                conn.send(content: out, completion: .contentProcessed { e in
                    if let e { finish(.failure(MiniHTTPClientError.connection(errorCode(e)))) }
                })
                func rd() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, isDone, e in
                        if let d { box.buf.append(d) }
                        if let parsed = parseHTTPResponse(box.buf, complete: isDone || e != nil) { finish(.success(parsed)); return }
                        if isDone || e != nil { finish(.failure(MiniHTTPClientError.badResponse)); return }
                        rd()
                    }
                }
                rd()
            case .failed(let e), .waiting(let e):
                finish(.failure(MiniHTTPClientError.connection(errorCode(e))))
            default: break
            }
        }
        conn.start(queue: q)
    }
}

/// Parses a full HTTP response. Returns nil until complete (Content-Length, chunked, or connection close).
func parseHTTPResponse(_ buf: Data, complete: Bool) -> (Int, Data)? {
    guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    let head = String(decoding: buf[..<sep.lowerBound], as: UTF8.self)
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines.first?.split(separator: " ") ?? []
    guard parts.count >= 2, let status = Int(parts[1]) else { return nil }
    var headers: [String: String] = [:]
    for l in lines.dropFirst() {
        if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
    }
    let body = Data(buf[sep.upperBound...])
    if let len = headers["content-length"].flatMap(Int.init) {
        return body.count >= len ? (status, body.prefix(len)) : nil
    }
    if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
        var out = Data(); var i = body.startIndex
        while true {
            guard let crlf = body[i...].range(of: Data("\r\n".utf8)) else { return nil }
            let sizeLine = String(decoding: body[i..<crlf.lowerBound], as: UTF8.self).split(separator: ";").first ?? ""
            guard let size = Int(sizeLine.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
            let start = crlf.upperBound
            if size == 0 { return (status, out) }
            guard body.distance(from: start, to: body.endIndex) >= size + 2 else { return nil }
            let end = body.index(start, offsetBy: size)
            out.append(body[start..<end])
            i = body.index(end, offsetBy: 2)
        }
    }
    if status == 204 || status == 304 { return (status, Data()) }
    return complete ? (status, body) : nil
}
