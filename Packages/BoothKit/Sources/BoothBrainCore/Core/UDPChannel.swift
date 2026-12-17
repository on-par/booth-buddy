// UDP helpers over Network.framework. Stable since protocol v1.
import Foundation
import Network
import BoothSupport

/// Connected UDP client: one socket to host:port, datagrams in and out.
public final class UDPClient: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private let log = Log("UDPClient")
    /// Called on the client's queue for every datagram received.
    public var onReceive: ((Data) -> Void)?
    /// Called on the client's queue when the socket becomes ready / fails.
    public var onState: ((Bool) -> Void)?

    public init(host: String, port: UInt16, queue: DispatchQueue) {
        self.host = host; self.port = port; self.queue = queue
    }

    public func start() {
        queue.async { [self] in
            guard connection == nil, let p = NWEndpoint.Port(rawValue: port) else { return }
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
            connection = conn
            conn.stateUpdateHandler = { [weak self] st in
                guard let self else { return }
                switch st {
                case .ready: self.onState?(true)
                case .failed(let e):
                    self.log.warn("udp failed host=\(self.host):\(self.port) error=\(errorCode(e))")
                    self.onState?(false)
                    self.restart()
                case .waiting(let e):
                    self.log.debug("udp waiting host=\(self.host):\(self.port) error=\(errorCode(e))")
                    self.onState?(false)
                default: break
                }
            }
            conn.start(queue: queue)
            receive(conn)
        }
    }

    private func restart() {
        connection?.cancel()
        connection = nil
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }

    private func receive(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self, conn === self.connection else { return }
            if let data, !data.isEmpty { self.onReceive?(data) }
            if let error {
                self.log.debug("udp receive error=\(errorCode(error))")
                return
            }
            self.receive(conn)
        }
    }

    public func send(_ data: Data) {
        queue.async { [self] in
            guard let conn = connection else {
                log.debug("udp send dropped host=\(host):\(port) reason=no_socket")
                return
            }
            conn.send(content: data, completion: .contentProcessed { [weak self] err in
                if let err { self?.log.debug("udp send error=\(errorCode(err))") }
            })
        }
    }

    public func stop() {
        queue.async { [self] in
            connection?.cancel()
            connection = nil
        }
    }
}

/// UDP listener bound to loopback (sims) or any interface. Replies go back on the per-peer connection.
public final class UDPServer: @unchecked Sendable {
    public final class Peer: @unchecked Sendable {
        public let connection: NWConnection
        public let id: String
        init(_ c: NWConnection) { connection = c; id = "\(c.endpoint)" }
        public func send(_ data: Data) {
            connection.send(content: data, completion: .contentProcessed { err in
                if let err { Log("UDPServer").debug("udp reply error=\(errorCode(err))") }
            })
        }
    }

    public let port: UInt16
    private let loopbackOnly: Bool
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var peers: [String: Peer] = [:]
    private let log = Log("UDPServer")
    /// Called on the server queue for each datagram.
    public var onReceive: ((Data, Peer) -> Void)?

    public init(port: UInt16, loopbackOnly: Bool = true, queue: DispatchQueue) {
        self.port = port; self.loopbackOnly = loopbackOnly; self.queue = queue
    }

    public func start() throws {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        if loopbackOnly, let p = NWEndpoint.Port(rawValue: port) {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: p)
        }
        // requiredLocalEndpoint already carries the port; passing `on:` as well fails with EINVAL.
        let l = loopbackOnly ? try NWListener(using: params)
                             : try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        l.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            let peer = Peer(conn)
            self.peers[peer.id] = peer
            conn.stateUpdateHandler = { [weak self] st in
                switch st {
                case .failed, .cancelled: self?.peers[peer.id] = nil
                default: break
                }
            }
            conn.start(queue: self.queue)
            self.receive(peer)
        }
        l.stateUpdateHandler = { [weak self] st in
            if case .failed(let e) = st { self?.log.warn("udp listener failed port=\(self?.port ?? 0) error=\(errorCode(e))") }
        }
        listener = l
        l.start(queue: queue)
    }

    private func receive(_ peer: Peer) {
        peer.connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.onReceive?(data, peer) }
            if let error {
                self.log.debug("udp server receive error=\(errorCode(error))")
                return
            }
            self.receive(peer)
        }
    }

    /// All peers that have sent at least one datagram and are still alive.
    public var allPeers: [Peer] { Array(peers.values) }

    public func stop() {
        queue.async { [self] in
            listener?.cancel(); listener = nil
            peers.values.forEach { $0.connection.cancel() }
            peers.removeAll()
        }
    }
}
