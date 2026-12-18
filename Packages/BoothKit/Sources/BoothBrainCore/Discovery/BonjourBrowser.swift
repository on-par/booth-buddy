// One-shot Bonjour browse for booth devices (Devices tab "Discover"). Results resolve to an IPv4 host and port.
// Every service type browsed here must also be listed under NSBonjourServices in the Booth Brain Info.plist.
import Foundation
import Network

public struct DiscoveredService: Identifiable, Hashable, Sendable {
    public var id: String { "\(name)|\(host):\(port)" }
    public var name: String
    public var host: String
    public var port: Int
}

public enum BonjourBrowser {
    /// UNVERIFIED: Lightkey's OSC input is assumed to advertise as a generic OSC service. Confirm on site with
    /// `dns-sd -B _osc._udp`.
    public static let lightkeyType = "_osc._udp"
    /// UNVERIFIED: Blackmagic devices advertise `_blackmagic._tcp`; ATEM switchers are assumed to carry TXT
    /// `class=AtemSwitcher`. Confirm on site with `dns-sd -B _blackmagic._tcp` and `dns-sd -L <name> _blackmagic._tcp`.
    public static let atemType = "_blackmagic._tcp"

    private static let log = Log("Discovery")

    /// Browses `type` for `seconds`, then resolves each result. `txtFilter` drops results whose TXT record has
    /// the key but not the value (results without that key are kept).
    public static func browse(_ type: String, seconds: Double = 3,
                              txtFilter: (key: String, contains: String)? = nil) async -> [DiscoveredService] {
        let found = await collect(type, seconds: seconds)
        var out: [DiscoveredService] = []
        for r in found {
            if let f = txtFilter, case .bonjour(let txt) = r.metadata, let v = txt[f.key],
               !v.localizedCaseInsensitiveContains(f.contains) {
                log.debug("discover skip type=\(type) reason=txt_\(f.key)")
                continue
            }
            guard case .service(let name, _, _, _) = r.endpoint else { continue }
            if let (host, port) = await resolve(r.endpoint, type: type) {
                out.append(DiscoveredService(name: name, host: host, port: port))
            }
        }
        log.info("discover type=\(type) found=\(found.count) resolved=\(out.count)")
        return Array(Set(out)).sorted { $0.name < $1.name }
    }

    private static func collect(_ type: String, seconds: Double) async -> [NWBrowser.Result] {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: NWParameters())
        let q = DispatchQueue(label: "booth.discovery.browse")
        let latest = Latest()
        return await withCheckedContinuation { (cont: CheckedContinuation<[NWBrowser.Result], Never>) in
            let once = OneShot(cont) { browser.cancel() }
            browser.browseResultsChangedHandler = { results, _ in latest.results = results }
            browser.stateUpdateHandler = { st in
                switch st {
                case .failed(let e), .waiting(let e):
                    log.warn("discover browse failed type=\(type) error=\(errorCode(e))")
                    once.finish(Array(latest.results))
                default: break
                }
            }
            browser.start(queue: q)
            q.asyncAfter(deadline: .now() + seconds) { once.finish(Array(latest.results)) }
        }
    }

    /// Resolves a service endpoint by opening a UDP path to it (nothing is sent). IPv4 only.
    private static func resolve(_ endpoint: NWEndpoint, type: String) async -> (String, Int)? {
        let params = NWParameters.udp
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let conn = NWConnection(to: endpoint, using: params)
        let q = DispatchQueue(label: "booth.discovery.resolve")
        return await withCheckedContinuation { (cont: CheckedContinuation<(String, Int)?, Never>) in
            let once = OneShot(cont) { conn.cancel() }
            @Sendable func finish(_ r: (String, Int)?, _ reason: String? = nil) {
                if let reason, !once.isDone { log.debug("discover resolve failed type=\(type) reason=\(reason)") }
                once.finish(r)
            }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if case .hostPort(let host, let port)? = conn.currentPath?.remoteEndpoint {
                        finish((hostText(host), Int(port.rawValue)))
                    } else {
                        finish(nil, "no_address")
                    }
                case .failed(let e): finish(nil, errorCode(e))
                default: break
                }
            }
            conn.start(queue: q)
            q.asyncAfter(deadline: .now() + 2) { finish(nil, "timeout") }
        }
    }

    /// Browse results; touched only on the browse queue.
    private final class Latest: @unchecked Sendable { var results: Set<NWBrowser.Result> = [] }

    private static func hostText(_ host: NWEndpoint.Host) -> String {
        let s: String
        switch host {
        case .ipv4(let a): s = "\(a)"
        case .ipv6(let a): s = "\(a)"
        case .name(let n, _): s = n
        @unknown default: s = "\(host)"
        }
        return s.split(separator: "%").first.map(String.init) ?? s
    }
}

/// Resumes a continuation exactly once, then runs `cleanup`. Callers share one serial queue.
final class OneShot<T>: @unchecked Sendable {
    private var cont: CheckedContinuation<T, Never>?
    private let cleanup: () -> Void
    init(_ cont: CheckedContinuation<T, Never>, cleanup: @escaping () -> Void) { self.cont = cont; self.cleanup = cleanup }
    var isDone: Bool { cont == nil }
    func finish(_ value: T) {
        guard let c = cont else { return }
        cont = nil
        cleanup()
        c.resume(returning: value)
    }
}
