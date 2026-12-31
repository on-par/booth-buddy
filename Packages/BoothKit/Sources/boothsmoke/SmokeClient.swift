// Smoke-test helpers: a WebSocket client that records everything it receives, and loopback HTTP to the debug routes.
import Foundation
import Network
import BoothProtocol
import BoothSupport
import BoothTransport

struct SmokeFailure: Error { let reason: String; init(_ r: String) { reason = r } }

func fail(_ reason: String) -> SmokeFailure { SmokeFailure(reason) }

func require(_ cond: @autoclosure () -> Bool, _ reason: @autoclosure () -> String) throws {
    if !cond() { throw SmokeFailure(reason()) }
}

func sleepMs(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

struct Ctx {
    var host: String
    var port: UInt16
    var httpPort: UInt16
    var code: String
    var mcpPort = 7414
    /// nil = the Brain under test has MCP off; the mcp case fails and says so.
    var mcpToken: String?
}

final class SmokeClient: @unchecked Sendable {
    struct Entry { let atMs: Int64; let raw: Data; let message: ServerMessage }

    let name: String
    let clientId: String
    let role: String
    let ws: WSClient
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var binary: [(atMs: Int64, data: Data)] = []
    private var closed = false
    private var hbTask: Task<Void, Never>?
    private var hbSeq = 0
    private(set) var welcome: Welcome?
    private(set) var welcomeRaw: Data?

    init(name: String, ctx: Ctx, role: String = "producer") {
        self.name = name
        self.role = role
        self.clientId = "smoke-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))-\(UUID().uuidString.prefix(8))"
        // A .url endpoint is required: with a bare host/port endpoint Network.framework never sends the WebSocket upgrade.
        let url = URL(string: "ws://\(ctx.host):\(ctx.port)/") ?? URL(fileURLWithPath: "/")
        self.ws = WSClient(endpoint: .url(url), queue: DispatchQueue(label: "smoke.ws.\(name)"))
        ws.onEvent = { [weak self] ev in self?.handle(ev) }
    }

    private func handle(_ ev: WSClient.Event) {
        let now = MonotonicClock.nowMs()
        switch ev {
        case .text(let d):
            guard let m = try? MessageCodec.decodeServer(d) else { return }
            lock.lock(); entries.append(Entry(atMs: now, raw: d, message: m)); lock.unlock()
        case .binary(let d):
            lock.lock(); binary.append((now, d)); lock.unlock()
        case .disconnected:
            lock.lock(); closed = true; lock.unlock()
        case .connected: break
        }
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    // MARK: Connect

    enum HelloResult { case welcome(Welcome), rejected(HelloRejectReason) }

    /// Connects, sends hello, and waits for welcome or hello.rejected.
    func connect(code: String, protocolVersion: Int = 1, timeoutMs: Int = 3000) async throws -> HelloResult {
        ws.connect()
        let deadline = MonotonicClock.nowMs() + Int64(timeoutMs)
        while !ws.isConnected {
            if MonotonicClock.nowMs() > deadline { throw fail("\(name): could not connect within \(timeoutMs) ms") }
            await sleepMs(10)
        }
        ws.send(.hello(Hello(clientId: clientId, name: name, role: role, code: code, protocolVersion: protocolVersion)))
        let m = mark()
        let hit = await wait(since: m, timeoutMs: timeoutMs) { msg in
            switch msg { case .welcome, .helloRejected: return true; default: return false }
        }
        switch hit?.message {
        case .welcome(let w)?:
            welcome = w; welcomeRaw = hit?.raw
            return .welcome(w)
        case .helloRejected(let r)?: return .rejected(r.reason)
        default: throw fail("\(name): no welcome or hello.rejected within \(timeoutMs) ms")
        }
    }

    func connectPaired(_ ctx: Ctx) async throws -> Welcome {
        switch try await connect(code: ctx.code) {
        case .welcome(let w): return w
        case .rejected(let r): throw fail("\(name): hello rejected (\(r.rawValue))")
        }
    }

    // MARK: Observing

    func mark() -> Int { lock.lock(); defer { lock.unlock() }; return entries.count }
    func binaryMark() -> Int { lock.lock(); defer { lock.unlock() }; return binary.count }

    func messages(since: Int = 0) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return since < entries.count ? Array(entries[since...]) : []
    }

    func binaryFrames(since: Int = 0) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        return since < binary.count ? binary[since...].map(\.data) : []
    }

    /// Polls recorded messages from `since` for the first one matching `pred`.
    func wait(since: Int, timeoutMs: Int, _ pred: (ServerMessage) -> Bool) async -> Entry? {
        let deadline = MonotonicClock.nowMs() + Int64(timeoutMs)
        while true {
            if let e = messages(since: since).first(where: { pred($0.message) }) { return e }
            if MonotonicClock.nowMs() >= deadline { return nil }
            await sleepMs(5)
        }
    }

    func waitPTT(since: Int, timeoutMs: Int, _ pred: @escaping (PTTState) -> Bool) async -> (state: PTTState, atMs: Int64)? {
        let e = await wait(since: since, timeoutMs: timeoutMs) { if case .pttState(let s) = $0 { return pred(s) }; return false }
        if case .pttState(let s)? = e?.message { return (s, e!.atMs) }
        return nil
    }

    func waitDenied(since: Int, pressId: String, timeoutMs: Int) async -> PTTDenied? {
        let e = await wait(since: since, timeoutMs: timeoutMs) { if case .pttDenied(let d) = $0 { return d.pressId == pressId }; return false }
        if case .pttDenied(let d)? = e?.message { return d }
        return nil
    }

    // MARK: Sending

    func send(_ m: ClientMessage, id: String? = nil) { ws.send(m, id: id) }

    /// Sends `m` with a fresh id and waits for its ack. nil = no ack within the timeout.
    func command(_ m: ClientMessage, timeoutMs: Int = 3000) async -> Ack? {
        let id = "cmd-" + UUID().uuidString.prefix(8)
        let mk = mark()
        send(m, id: id)
        let hit = await wait(since: mk, timeoutMs: timeoutMs) { if case .ack(let a) = $0 { return a.id == id }; return false }
        if case .ack(let a)? = hit?.message { return a }
        return nil
    }

    /// Brain-clock now for atMs (the smoke client runs on the Brain's machine).
    func brainNowMs() -> Int64 { nowMs() }

    /// Starts ptt.hb every 250 ms for `pressId` until stopHeartbeats().
    func startHeartbeats(pressId: String) {
        stopHeartbeats()
        hbSeq = 0
        hbTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.hbSeq += 1
                self.ws.send(.pttHeartbeat(PTTHeartbeat(pressId: pressId, seq: self.hbSeq)))
                await sleepMs(250)
            }
        }
    }

    func stopHeartbeats() { hbTask?.cancel(); hbTask = nil }

    func close() { stopHeartbeats(); ws.close() }
    func dropAbruptly() { stopHeartbeats(); ws.cancelAbruptly() }

    deinit { hbTask?.cancel() }
}

// MARK: HTTP to the loopback debug routes

struct Debug {
    let ctx: Ctx

    func request(_ method: String, _ path: String) async throws -> (Int, Data) {
        let url = URL(string: "http://127.0.0.1:\(ctx.httpPort)\(path)")!
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 3
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            FileHandle.standardError.write(Data("smoke: URLSession failed (\(errorCode(error))), using raw TCP\n".utf8))
            return try await rawRequest(method, path)
        }
    }

    private func rawRequest(_ method: String, _ path: String) async throws -> (Int, Data) {
        guard let port = NWEndpoint.Port(rawValue: ctx.httpPort) else { throw fail("bad http port") }
        let conn = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        final class Box: @unchecked Sendable { var buf = Data(); var done = false }
        let box = Box()
        let q = DispatchQueue(label: "smoke.rawhttp")
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int, Data), Error>) in
            func finish(_ r: Result<(Int, Data), Error>) {
                guard !box.done else { return }
                box.done = true; conn.cancel(); cont.resume(with: r)
            }
            q.asyncAfter(deadline: .now() + 3) { finish(.failure(fail("raw http timeout"))) }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    let head = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
                    conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                    func rd() {
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, isDone, e in
                            if let d { box.buf.append(d) }
                            if isDone || e != nil {
                                let text = box.buf
                                guard let sep = text.range(of: Data("\r\n\r\n".utf8)) else { finish(.failure(fail("raw http bad response"))); return }
                                let head = String(decoding: text[..<sep.lowerBound], as: UTF8.self)
                                let status = head.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
                                finish(.success((status, Data(text[sep.upperBound...]))))
                            } else { rd() }
                        }
                    }
                    rd()
                case .failed(let e), .waiting(let e): finish(.failure(fail("raw http \(errorCode(e))")))
                default: break
                }
            }
            conn.start(queue: q)
        }
    }

    /// Any loopback debug route returning a JSON object.
    func json(_ method: String, _ path: String) async throws -> (Int, [String: Any]) {
        let (status, data) = try await request(method, path)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (status, obj)
    }

    /// Polls /health until it answers 200 (after a restart). Returns ms taken.
    func waitHealthy(timeoutMs: Int) async throws -> Int {
        let t0 = MonotonicClock.nowMs()
        while Int(MonotonicClock.nowMs() - t0) < timeoutMs {
            if let (s, _) = try? await request("GET", "/health"), s == 200 { return Int(MonotonicClock.nowMs() - t0) }
            await sleepMs(200)
        }
        throw fail("/health not back within \(timeoutMs) ms")
    }

    func state() async throws -> BoothSnapshot {
        let (status, data) = try await request("GET", "/state")
        try require(status == 200, "GET /state status \(status)")
        do { return try JSONDecoder().decode(BoothSnapshot.self, from: data) } catch { throw fail("GET /state decode \(errorCode(error))") }
    }

    func x32Get(_ addr: String) async throws -> Double? {
        let enc = addr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? addr
        let (status, data) = try await request("GET", "/debug/x32?get=\(enc)")
        try require(status == 200, "GET /debug/x32 status \(status) (sim console required)")
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (obj?["value"] as? NSNumber)?.doubleValue
    }

    func x32Set(_ addr: String, _ value: Double) async throws {
        let enc = addr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? addr
        let (status, _) = try await request("POST", "/debug/x32?set=\(enc)&value=\(value)")
        try require(status == 200, "POST /debug/x32 status \(status)")
    }

    func offline(_ on: Bool) async throws {
        let (s, _) = try await request("POST", "/debug/x32/offline?on=\(on ? 1 : 0)")
        try require(s == 200, "offline status \(s)")
    }

    func stuck(_ on: Bool) async throws {
        let (s, _) = try await request("POST", "/debug/x32/stuck?on=\(on ? 1 : 0)")
        try require(s == 200, "stuck status \(s)")
    }

    func talkbackStats() async throws -> TalkbackStats {
        let (s, d) = try await request("GET", "/debug/talkback")
        try require(s == 200, "GET /debug/talkback status \(s)")
        do { return try JSONDecoder().decode(TalkbackStats.self, from: d) } catch { throw fail("talkback stats decode \(errorCode(error))") }
    }
}

struct TalkbackStats: Decodable { var state: String; var framesAccepted: Int; var framesDropped: Int }
