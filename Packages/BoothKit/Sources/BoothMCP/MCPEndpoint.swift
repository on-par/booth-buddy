// The MCP server's request handling: stateless Streamable HTTP, one JSON-RPC message in, one reply out. No sockets here;
// BoothBrainCore serves it on 127.0.0.1. Same rules as the MCP servers in Screen Buddy and Sound Buddy: bearer token,
// exact Host, no foreign Origin (so a web page in the user's browser cannot reach it).
import Foundation

public struct MCPRequest: Sendable {
    public var method: String
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data
    public init(method: String, headers: [String: String], body: Data) {
        self.method = method; self.headers = headers; self.body = body
    }
}

public struct MCPReply: Sendable {
    public var status: Int
    public var headers: [String: String] = [:]
    public var body = Data()
}

public struct MCPEndpoint: Sendable {
    public static let path = "/mcp"
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// Below this the token could be guessed; the Brain generates 64 hex characters.
    public static let minTokenLength = 16
    static let maxBodyBytes = 128 * 1024

    private let port: Int
    private let token: String
    private let version: String
    private let tools: BoothTools

    /// nil when `token` is too short to protect anything.
    public init?(port: Int, token: String, version: String, tools: BoothTools) {
        guard token.count >= Self.minTokenLength else { return nil }
        self.port = port; self.token = token; self.version = version; self.tools = tools
    }

    public static func newToken() -> String {
        // SystemRandomNumberGenerator is cryptographically secure on Apple platforms.
        (0..<4).map { _ in
            let hex = String(UInt64.random(in: .min ... .max), radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
    }

    public static func url(port: Int) -> String { "http://127.0.0.1:\(port)\(path)" }

    /// The Claude Code command that connects to this server.
    public static func setupCommand(port: Int, token: String) -> String {
        "claude mcp add --transport http --scope user booth-buddy \(url(port: port)) --header \"Authorization: Bearer \(token)\""
    }

    /// The mcpServers block other AI apps read.
    public static func setupJSON(port: Int, token: String) -> String {
        let server: JSONValue = .object(["type": .string("http"), "url": .string(url(port: port)),
                                         "headers": .object(["Authorization": .string("Bearer \(token)")])])
        return String(decoding: JSONValue.object(["mcpServers": .object(["booth-buddy": server])]).data, as: UTF8.self)
    }

    public func handle(_ req: MCPRequest) async -> MCPReply {
        if let refused = refusal(req) { return refused }
        if let v = req.headers["mcp-protocol-version"], !Self.protocolVersions.contains(v) {
            // UnsupportedProtocolVersionError (MCP 2026-07-28): newer clients fall back to a version listed here.
            return Self.error(400, id: .null, -32022, "Unsupported protocol version",
                              data: .object(["supported": .array(Self.protocolVersions.map { .string($0) }), "requested": .string(v)]))
        }
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: req.body) else {
            return Self.error(400, id: .null, -32700, "Parse error: send one JSON-RPC message as JSON.")
        }
        return await answer(message)
    }

    private func refusal(_ req: MCPRequest) -> MCPReply? {
        let host = "127.0.0.1:\(port)"
        if req.headers["host"] != host { return MCPReply(status: 403) }
        if let origin = req.headers["origin"], origin != "http://\(host)" { return MCPReply(status: 403) }
        guard Self.sameSecret(req.headers["authorization"] ?? "", "Bearer \(token)") else {
            return MCPReply(status: 401, headers: ["WWW-Authenticate": "Bearer realm=\"Booth Buddy\""])
        }
        guard req.method == "POST" else { return MCPReply(status: 405, headers: ["Allow": "POST"]) }
        let type = (req.headers["content-type"] ?? "").split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == "application/json" else { return MCPReply(status: 415) }
        guard req.body.count <= Self.maxBodyBytes else { return MCPReply(status: 413) }
        return nil
    }

    /// Compares every byte, so timing does not show how much of a guess was right.
    static func sameSecret(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func answer(_ message: JSONValue) async -> MCPReply {
        let id = message["id"]
        var validId = true
        switch id {
        case nil, .some(.string), .some(.int): break
        default: validId = false
        }
        guard message["jsonrpc"]?.string == "2.0", let method = message["method"]?.string, validId else {
            return Self.error(400, id: .null, -32600, "Invalid request")
        }
        // A notification never runs a tool.
        guard let id else { return MCPReply(status: 202) }
        let params = message["params"] ?? .object([:])
        guard case .object = params else { return Self.error(200, id: id, -32602, "Invalid parameters") }

        switch method {
        case "initialize":
            guard let asked = params["protocolVersion"]?.string else { return Self.error(200, id: id, -32602, "Missing protocol version") }
            return Self.result(id, .object([
                "protocolVersion": .string(Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("booth-buddy"), "title": .string("Booth Buddy"), "version": .string(version)]),
            ]))
        case "ping": return Self.result(id, .object([:]))
        case "tools/list": return Self.result(id, .object(["tools": .array(BoothTools.list)]))
        case "tools/call":
            let args = params["arguments"] ?? .object([:])
            guard case .object(let values) = args, let name = params["name"]?.string, let tool = BoothTools.Name(rawValue: name) else {
                return Self.error(200, id: id, -32602, "Unknown tool or invalid arguments. Call tools/list for the tools and their inputs.")
            }
            let (text, failed) = await tools.call(tool, values)
            var out: [String: JSONValue] = ["content": .array([.object(["type": .string("text"), "text": .string(text)])])]
            if failed { out["isError"] = .bool(true) }
            return Self.result(id, .object(out))
        default: return Self.error(200, id: id, -32601, "Method not found")
        }
    }

    private static func result(_ id: JSONValue, _ value: JSONValue) -> MCPReply {
        json(200, .object(["jsonrpc": .string("2.0"), "id": id, "result": value]))
    }
    private static func error(_ status: Int, id: JSONValue, _ code: Int, _ message: String, data: JSONValue? = nil) -> MCPReply {
        var e: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        e["data"] = data
        return json(status, .object(["jsonrpc": .string("2.0"), "id": id, "error": .object(e)]))
    }
    private static func json(_ status: Int, _ value: JSONValue) -> MCPReply {
        MCPReply(status: status, headers: ["Content-Type": "application/json", "Cache-Control": "no-store"], body: value.data)
    }
}
