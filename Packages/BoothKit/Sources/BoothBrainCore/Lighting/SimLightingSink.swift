// Loopback UDP sink that records every OSC packet it receives (lighting simulator).
// Debug routes: GET /debug/lighting/sent, POST /debug/lighting/reset.
import Foundation
import BoothProtocol
import BoothSupport

public final class SimLightingSink: DebugRouteProvider, @unchecked Sendable {
    public struct Packet: Codable, Equatable, Sendable {
        public var address: String
        public var args: Int
        public var atMs: Int64
    }

    private let server: UDPServer
    private let log = Log("SimLighting")
    private let lock = SimpleLock()
    private var packets: [Packet] = []

    public init(port: UInt16) {
        server = UDPServer(port: port, loopbackOnly: true, queue: DispatchQueue(label: "booth.simlighting"))
    }

    public func start() throws {
        server.onReceive = { [weak self, log] data, _ in
            guard let m = OSCMessage.decode(data) else {
                log.debug("received malformed datagram bytes=\(data.count)")
                return
            }
            log.info("received osc address=\(m.address) args=\(m.arguments.count)")
            self?.append(Packet(address: m.address, args: m.arguments.count, atMs: nowMs()))
        }
        try server.start()
    }

    public func stop() { server.stop() }

    public func sent() -> [Packet] { lock.lock(); defer { lock.unlock() }; return packets }

    private func append(_ p: Packet) {
        lock.lock(); defer { lock.unlock() }
        if packets.count >= 500 { packets.removeFirst(packets.count - 499) }
        packets.append(p)
    }

    public func registerDebugRoutes(_ server: MiniHTTPServer) {
        server.route("GET", "/debug/lighting/sent") { [weak self] _ in
            .json(MessageCodec.json(["packets": self?.sent() ?? []]))
        }
        server.route("POST", "/debug/lighting/reset") { [weak self] _ in
            self?.lock.lock(); self?.packets.removeAll(); self?.lock.unlock()
            return .json(Data(#"{"ok":true}"#.utf8))
        }
    }
}
