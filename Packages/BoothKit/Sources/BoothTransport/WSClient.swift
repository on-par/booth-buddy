// Shared WebSocket client over Network.framework (used by the phone and boothsmoke). FROZEN at contracts-v1.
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

    public func connect() {
        queue.async { [self] in
            guard connection == nil, !closed else { return }
            let conn = NWConnection(to: endpoint, using: WSParameters.make())
            connection = conn
            conn.stateUpdateHandler = { [weak self] state in self?.handle(state: state, conn: conn) }
            conn.start(queue: queue)
        }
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
