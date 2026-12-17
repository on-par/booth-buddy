// Remote Console link: a WebSocket client of a Host (BoothTransport.BrainConnection), role "console".
// S0 minimal implementation; the REMOTE lane owns this file.
import Foundation
import Network
import BoothTransport

public final class RemoteLink: ConsoleLink {
    public var onEvent: ((ConsoleLinkEvent) -> Void)?
    public let isLocalHost = false
    public var clockOffsetMs: Int64 { connection.clockOffsetMs }

    private let connection: BrainConnection
    private let endpoint: NWEndpoint

    /// `endpoint` is a ws:// URL endpoint or a Bonjour service endpoint.
    public init(endpoint: NWEndpoint, hello: Hello) {
        self.endpoint = endpoint
        self.connection = BrainConnection(hello: hello)
    }

    public convenience init(host: String, port: UInt16, hello: Hello) {
        let url = URL(string: "ws://\(host):\(port)/") ?? URL(fileURLWithPath: "/")
        self.init(endpoint: .url(url), hello: hello)
    }

    public func start() {
        connection.onEvent = { [weak self] e in
            guard let self else { return }
            switch e {
            case .connecting: self.onEvent?(.connecting)
            case .welcome(let w): self.onEvent?(.welcome(w))
            case .message(let m): self.onEvent?(.message(m))
            case .binary: break
            case .rejected(let r): self.onEvent?(.rejected(r))
            case .disconnected(let reason): self.onEvent?(.disconnected(reason: reason))
            }
        }
        connection.connect(endpoint: endpoint)
    }

    public func stop() { connection.disconnect() }

    public func send(_ message: ClientMessage, id: String?) { connection.send(message, id: id) }
}
