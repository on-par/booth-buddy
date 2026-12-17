// Loopback-only HTTP: /health, /state, and (sim only) console debug hooks used by boothsmoke.
// Sim adapters add their own routes through DebugRouteProvider.
import Foundation

public final class DebugRoutes: @unchecked Sendable {
    private let server: MiniHTTPServer
    private let hub: Hub
    private let services: BrainServices
    private let simMode: Bool
    private weak var runtime: BrainRuntime?
    private let providers: [DebugRouteProvider]
    private let log = Log("DebugRoutes")

    public init(port: UInt16, hub: Hub, services: BrainServices, simMode: Bool, runtime: BrainRuntime? = nil,
                providers: [DebugRouteProvider] = []) {
        self.hub = hub; self.services = services; self.simMode = simMode; self.runtime = runtime; self.providers = providers
        self.server = MiniHTTPServer(port: port, loopbackOnly: true)
    }

    public func start() throws {
        let hub = self.hub, services = self.services, sim = self.simMode

        server.route("GET", "/health") { _ in
            let body = "{\"ok\":true,\"sim\":\(sim),\"clients\":\(hub.clientCount)}"
            return .json(Data(body.utf8))
        }
        server.route("GET", "/state") { _ in .json(MessageCodec.json(hub.snapshot())) }

        server.route("GET", "/debug/x32") { req in
            guard let console = services.simConsole else { return .notFound }
            guard let addr = req.query["get"], !addr.isEmpty else { return .text("missing get", status: 400) }
            var obj: [String: Any] = ["address": addr]
            obj["value"] = console.debugGet(addr).map { $0 as Any } ?? NSNull()
            return DebugRoutes.jsonObject(obj)
        }
        server.route("POST", "/debug/x32") { req in
            guard let console = services.simConsole else { return .notFound }
            guard let addr = req.query["set"], !addr.isEmpty, let v = req.query["value"].flatMap(Double.init) else {
                return .text("missing set/value", status: 400)
            }
            console.debugSet(addr, value: v)
            return DebugRoutes.jsonObject(["ok": true, "address": addr, "value": v])
        }
        server.route("POST", "/debug/x32/offline") { req in
            guard let console = services.simConsole else { return .notFound }
            let on = DebugRoutes.flag(req.query["on"])
            console.debugOffline = on
            return DebugRoutes.jsonObject(["ok": true, "offline": on])
        }
        server.route("POST", "/debug/x32/stuck") { req in
            guard let console = services.simConsole else { return .notFound }
            let on = DebugRoutes.flag(req.query["on"])
            console.debugStuck = on
            return DebugRoutes.jsonObject(["ok": true, "stuck": on])
        }
        server.route("GET", "/debug/talkback") { _ in
            guard services.simConsole != nil else { return .notFound }
            return .json(MessageCodec.json(services.talkback.debugStats()))
        }
        // Sim only: Apply (restart) as the Devices tab does it. 409 while talkback is open unless confirm=1.
        server.route("POST", "/debug/apply") { [weak runtime] req in
            guard sim, let runtime else { return .notFound }
            let confirm = DebugRoutes.flag(req.query["confirm"])
            if BrainRuntime.isTalking(services.talkback.currentState.state) && !confirm {
                return DebugRoutes.jsonObject(["ok": false, "reason": "talkback_open"], status: 409)
            }
            // Respond first: the restart stops this server.
            Task.detached {
                do {
                    let r = try await runtime.apply(confirmCloseTalkback: confirm, by: "debug")
                    if r != .applied { Log("DebugRoutes").warn("debug apply not applied result=\(r)") }
                } catch {
                    Log("DebugRoutes").warn("debug apply failed error=\(errorCode(error))")
                }
            }
            return DebugRoutes.jsonObject(["ok": true, "restarting": true], status: 202)
        }
        for p in providers { p.registerDebugRoutes(server) }
        try server.start()
        log.info("debug http on 127.0.0.1:\(server.port) sim=\(simMode)")
    }

    public func stop() async { await server.stopAndWait() }

    public static func flag(_ s: String?) -> Bool { s == "1" || s == "true" }

    public static func jsonObject(_ obj: [String: Any], status: Int = 200) -> HTTPResponse {
        do {
            return .json(try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]), status: status)
        } catch {
            Log("DebugRoutes").warn("json encode failed error=\(errorCode(error))")
            return .text("encode_failed", status: 500)
        }
    }
}
