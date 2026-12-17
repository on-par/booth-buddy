// Loopback UDP sink that logs every OSC address it receives (lighting simulator).
import Foundation

public final class SimLightingSink: @unchecked Sendable {
    private let server: UDPServer
    private let log = Log("SimLighting")

    public init(port: UInt16) {
        server = UDPServer(port: port, loopbackOnly: true, queue: DispatchQueue(label: "booth.simlighting"))
    }

    public func start() throws {
        server.onReceive = { [log] data, _ in
            if let m = OSCMessage.decode(data) {
                log.info("received osc address=\(m.address) args=\(m.arguments.count)")
            } else {
                log.debug("received malformed datagram bytes=\(data.count)")
            }
        }
        try server.start()
    }

    public func stop() { server.stop() }
}
