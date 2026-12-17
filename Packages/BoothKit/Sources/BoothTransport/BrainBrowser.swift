// NWBrowser for _boothbuddy._tcp. Publishes the discovered Brains on the main queue.
import Foundation
import Network
import BoothSupport

public struct DiscoveredBrain: Equatable, Sendable, Identifiable, Hashable {
    public var id: String { name + "|" + (host ?? "") + ":\(port ?? 0)" }
    public var name: String
    /// Bonjour service name (when discovered) or nil for a manual host.
    public var serviceName: String?
    public var host: String?
    public var port: UInt16?
    public init(name: String, serviceName: String? = nil, host: String? = nil, port: UInt16? = nil) {
        self.name = name; self.serviceName = serviceName; self.host = host; self.port = port
    }
}

public final class BrainBrowser {
    /// Called on the main queue with the current list.
    public var onChange: (([DiscoveredBrain]) -> Void)?
    private var browser: NWBrowser?
    private var stopped = true
    private let log = Log("BrainBrowser")

    public init() {}

    public func start() {
        guard browser == nil else { return }
        stopped = false
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjour(type: WSParameters.bonjourType, domain: nil), using: params)
        b.stateUpdateHandler = { [weak self, weak b] state in
            guard let self else { return }
            switch state {
            case .failed(let err):
                self.log.warn("browser failed error=\(errorCode(err))")
                b?.cancel()
                if self.browser === b { self.browser = nil }
                if !self.stopped {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        guard let self, !self.stopped else { return }
                        self.start()
                    }
                }
            case .waiting(let err):
                self.log.debug("browser waiting error=\(errorCode(err))")
            default:
                break
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let brains: [DiscoveredBrain] = results.compactMap { result in
                if case .service(let name, _, _, _) = result.endpoint {
                    return DiscoveredBrain(name: name, serviceName: name)
                }
                return nil
            }.sorted { $0.name < $1.name }
            self?.onChange?(brains)
        }
        browser = b
        b.start(queue: .main)
    }

    public func stop() {
        stopped = true
        browser?.cancel()
        browser = nil
    }
}
