// Shared WebSocket client over Network.framework (used by the phone and boothsmoke). Stable since protocol v1.
// No URLSession: NWConnection only, so plain ws:// on the LAN needs no ATS exception on iOS.
import Foundation
import Network
import BoothProtocol
import BoothSupport

public enum WSParameters {
    /// TCP (noDelay) + WebSocket parameters shared by the client and the Brain listener.
    public static func make(autoReplyPing: Bool = true) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = autoReplyPing
        ws.maximumMessageSize = 4 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.includePeerToPeer = false
        return params
    }

    public static let bonjourType = "_boothbuddy._tcp"
    public static let defaultPort: UInt16 = 7777
}

public final class WSClient: @unchecked Sendable {
    public enum Event: Sendable {
        case connected
        case text(Data)
        case binary(Data)
        case disconnected(reason: String)
    }

    public let queue: DispatchQueue
    private let endpoint: NWEndpoint
    private var connection: NWConnection?
    private var closed = false
    private let log = Log("WSClient")

    /// Called on `queue`.
    public var onEvent: ((Event) -> Void)?

    public private(set) var isConnected = false

    public init(endpoint: NWEndpoint, queue: DispatchQueue = DispatchQueue(label: "booth.wsclient")) {
        self.endpoint = endpoint
        self.queue = queue
    }

    public convenience init(host: String, port: UInt16, queue: DispatchQueue = DispatchQueue(label: "booth.wsclient")) {
        let p = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: WSParameters.defaultPort)
        self.init(endpoint: .hostPort(host: NWEndpoint.Host(host), port: p), queue: queue)
    }

    private var resolver: NWConnection?

    public func connect() {
        queue.async { [self] in
            guard connection == nil, resolver == nil, !closed else { return }
            switch endpoint {
            case .url:
                open(endpoint)
            case .hostPort(let host, let port):
                open(WSClient.urlEndpoint(host: host, port: port))
            default:
                resolveThenOpen(endpoint)
            }
        }
    }

    /// NWProtocolWebSocket only completes the client upgrade for `.url` endpoints, so every endpoint is
    /// normalised to ws://host:port/.
    static func urlEndpoint(host: NWEndpoint.Host, port: NWEndpoint.Port) -> NWEndpoint {
        let h: String
        switch host {
        case .ipv4(let a): h = "\(a)".components(separatedBy: "%").first ?? "\(a)"
        case .ipv6(let a): h = "[" + "\(a)".replacingOccurrences(of: "%", with: "%25") + "]"
        case .name(let n, _): h = n
        @unknown default: h = "\(host)"
        }
        if let url = URL(string: "ws://\(h):\(port.rawValue)/") { return .url(url) }
        return .hostPort(host: host, port: port)
    }

    /// Resolves a Bonjour service endpoint to an IPv4 host:port with a plain TCP probe, then opens the socket.
    private func resolveThenOpen(_ ep: NWEndpoint) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let r = NWConnection(to: ep, using: params)
        resolver = r
        r.stateUpdateHandler = { [weak self] st in
            guard let self, r === self.resolver else { return }
            switch st {
            case .ready:
                let remote = r.currentPath?.remoteEndpoint
                self.resolver = nil
                r.stateUpdateHandler = nil
                r.cancel()
                if case .hostPort(let host, let port)? = remote, !self.closed {
                    self.open(WSClient.urlEndpoint(host: host, port: port))
                } else {
                    self.log.warn("ws resolve gave no host:port endpoint=\(ep)")
                    self.onEvent?(.disconnected(reason: "resolve_failed"))
                }
            case .failed(let e), .waiting(let e):
                self.log.debug("ws resolve failed endpoint=\(ep) error=\(errorCode(e))")
                self.resolver = nil
                r.stateUpdateHandler = nil
                r.cancel()
                self.onEvent?(.disconnected(reason: "unreachable"))
            default: break
            }
        }
        r.start(queue: queue)
    }

    private func open(_ ep: NWEndpoint) {
        let conn = NWConnection(to: ep, using: WSParameters.make())
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in self?.handle(state: state, conn: conn) }
        conn.start(queue: queue)
    }

    private func handle(state: NWConnection.State, conn: NWConnection) {
        guard conn === connection else { return }
        switch state {
        case .ready:
            isConnected = true
            onEvent?(.connected)
            receive(on: conn)
        case .failed(let err):
            log.warn("ws failed endpoint=\(endpoint) error=\(errorCode(err))")
            finish(reason: "failed")
        case .waiting(let err):
            log.debug("ws waiting endpoint=\(endpoint) error=\(errorCode(err))")
            finish(reason: "unreachable")
        case .cancelled:
            finish(reason: "cancelled")
        default:
            break
        }
    }

    private func finish(reason: String) {
        guard let conn = connection else { return }
        connection = nil
        conn.stateUpdateHandler = nil
        conn.cancel()
        let was = isConnected
        isConnected = false
        if was || reason != "cancelled" { onEvent?(.disconnected(reason: reason)) }
    }

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] content, context, _, error in
            guard let self, conn === self.connection else { return }
            if let error {
                self.log.debug("ws receive error=\(errorCode(error))")
                self.finish(reason: "receive_error")
                return
            }
            if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch meta.opcode {
                case .text: if let content { self.onEvent?(.text(content)) }
                case .binary: if let content { self.onEvent?(.binary(content)) }
                case .close:
                    self.finish(reason: "closed_by_peer")
                    return
                default: break
                }
            }
            self.receive(on: conn)
        }
    }

    public func send(_ message: ClientMessage, id: String? = nil) {
        sendText(MessageCodec.encode(message, id: id))
    }

    public func sendText(_ data: Data) { send(data, opcode: .text) }
    public func sendBinary(_ data: Data) { send(data, opcode: .binary) }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        queue.async { [self] in
            guard let conn = connection, isConnected else { return }
            let meta = NWProtocolWebSocket.Metadata(opcode: opcode)
            let ctx = NWConnection.ContentContext(identifier: "ws", metadata: [meta])
            conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] err in
                if let err { self?.log.debug("ws send error=\(errorCode(err))") }
            })
        }
    }

    /// Closes the socket. A closed client cannot reconnect; create a new one.
    public func close() {
        queue.async { [self] in
            closed = true
            resolver?.cancel(); resolver = nil
            finish(reason: "cancelled")
        }
    }

    /// Hard-cancels the socket immediately without a close handshake (used by smoke tests to simulate loss).
    public func cancelAbruptly() {
        queue.async { [self] in
            closed = true
            connection?.forceCancel()
            finish(reason: "cancelled")
        }
    }
}
