// The read-only MCP server: access rules, then every tool against the simulators.
import Foundation
import BoothProtocol
import BoothSupport

extension Smoke {
    static let mcpCases: [Case] = [("mcp", mcp)]

    private struct MCPClient {
        let port: Int
        let token: String

        func post(_ body: [String: Any], method: String = "POST", headers: [String: String] = [:]) async throws -> (Int, [String: Any]) {
            let url = try unwrap(URL(string: "http://127.0.0.1:\(port)/mcp"), "bad mcp url")
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = method
            if method == "POST" { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = data.isEmpty ? [:] : (try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
        }

        func result(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
            let (status, obj) = try await post(["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
            try require(status == 200, "\(method) returned \(status)")
            return try unwrap(obj["result"] as? [String: Any], "\(method): \(obj["error"] ?? "no result")")
        }

        func tool(_ name: String, _ args: [String: Any] = [:]) async throws -> (failed: Bool, text: String, json: [String: Any]) {
            let r = try await result("tools/call", ["name": name, "arguments": args])
            let text = try unwrap((r["content"] as? [[String: Any]])?.first?["text"] as? String, "\(name): no text")
            let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
            return (r["isError"] as? Bool == true, text, json)
        }
    }

    // MARK: mcp

    static func mcp(_ ctx: Ctx) async throws -> String {
        let token = try unwrap(ctx.mcpToken, "no --mcp-token: turn MCP on in the Brain's config and pass its token")
        let c = MCPClient(port: ctx.mcpPort, token: token)
        let ping: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "ping"]

        let wrong = try await c.post(ping, headers: ["Authorization": "Bearer wrong"]).0
        try require(wrong == 401, "a wrong token got \(wrong)")
        let page = try await c.post(ping, headers: ["Origin": "https://example.com"]).0
        try require(page == 403, "a web page origin got \(page)")
        let get = try await c.post(ping, method: "GET").0
        try require(get == 405, "GET got \(get)")
        let ok = try await c.post(ping).0
        try require(ok == 200, "ping got \(ok)")

        let info = try await c.result("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "smoke", "version": "1"]])
        try require(info["protocolVersion"] as? String == "2025-11-25", "initialize: \(info)")
        let tools = try unwrap(try await c.result("tools/list")["tools"] as? [[String: Any]], "no tools")
        try require(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true }, "a tool is not marked read-only")

        let status = try await c.tool("get_booth_status")
        try require(status.json["simulated"] as? Bool == true && (status.json["devices"] as? [Any])?.count == deviceIds.count, "status: \(status.text)")
        let list = try await c.tool("list_channels")
        try require((list.json["channels"] as? [Any])?.count == 32, "list_channels: \(list.text.prefix(200))")
        // The simulator seeds ch 3 with +1 dB trim and the low cut on at 100 Hz (as in the processing case).
        let ch = try await c.tool("get_channel", ["number": 3])
        try require(abs((ch.json["trimDb"] as? Double ?? 99) - 1) < 0.3 && ch.json["lowCutOn"] as? Bool == true, "get_channel: \(ch.text)")
        try require((ch.json["eqBands"] as? [Any])?.count == 4, "get_channel bands: \(ch.text)")
        let beyond = try await c.tool("get_channel", ["number": 33])
        try require(beyond.failed, "channel 33 accepted")
        let plan = try await c.tool("get_service_plan")
        try require((plan.json["items"] as? [Any])?.isEmpty == false, "plan: \(plan.text.prefix(200))")
        let slide = try await c.tool("get_current_slide")
        try require(slide.json["presentation"] is String, "slide: \(slide.text.prefix(200))")
        return "token, origin and method checked; \(tools.count) read-only tools answered; ch 3 read from the console"
    }
}
