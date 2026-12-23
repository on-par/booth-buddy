// Read-only MCP server for an AI app on this Mac (off by default): BoothMCP's endpoint on a loopback MiniHTTPServer.
// It is a separate listener from DebugRoutes, which has no token. It reads the hub's snapshot and asks the mixer for
// processing reads; it has no CommandRouter, so it cannot change anything in the booth.
import Foundation
import BoothMCP

public final class MCPServer: @unchecked Sendable {
    private let server: MiniHTTPServer
    private let log = Log("MCPServer")

    /// nil when the configured port or token is unusable (logged).
    init?(config: BrainConfig.MCP, source: BoothSource, version: String) {
        guard let port = UInt16(exactly: config.port), port > 0,
              let endpoint = MCPEndpoint(port: config.port, token: config.token ?? "", version: version, tools: BoothTools(source: source)) else {
            Log("MCPServer").warn("mcp not started reason=bad_port_or_token port=\(config.port)")
            return nil
        }
        server = MiniHTTPServer(port: port, loopbackOnly: true)
        // Every method reaches the endpoint, so a request without the token always gets 401, never a hint about routes.
        for method in ["GET", "POST", "DELETE", "OPTIONS"] {
            server.route(method, MCPEndpoint.path) { req in
                let r = await endpoint.handle(MCPRequest(method: req.method, headers: req.headers, body: req.body))
                return HTTPResponse(status: r.status, contentType: r.headers["Content-Type"] ?? "text/plain; charset=utf-8",
                                    body: r.body, headers: r.headers.filter { $0.key != "Content-Type" })
            }
        }
    }

    func start() throws {
        try server.start()
        log.info("mcp on 127.0.0.1:\(server.port)")
    }

    func stop() async { await server.stopAndWait() }
}

/// The running Brain as the MCP tools see it.
struct BrainMCPSource: BoothSource, @unchecked Sendable {
    let brainName: String
    let simulated: Bool
    let hub: Hub
    let mixer: MixerService

    func snapshot() -> BoothSnapshot { hub.snapshot() }
    func startReading(strip: String, reader: String) { mixer.inspect(clientId: reader, strip: strip) }
    func stopReading(reader: String) { mixer.clientGone(reader) }
}
