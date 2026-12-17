// HostGuard: one Host per booth (I6). Called by BrainRuntime before any device is touched.
// A non-sim Host browses _boothbuddy._tcp for 1.5 s and refuses to start when another service advertises
// TXT role=host, sim=0 with a different id. Sim Hosts never block and are never blocked.
import Foundation
import Network
import BoothTransport

public enum HostGuard {
    public struct Context: Sendable {
        public var hostId: String
        public var brainName: String
        public var simMode: Bool
        /// CLI --allow-second-host / explicit operator override.
        public var override: Bool
        public init(hostId: String, brainName: String, simMode: Bool, override: Bool) {
            self.hostId = hostId; self.brainName = brainName; self.simMode = simMode; self.override = override
        }
    }

    static let browseWindowMs = 1500

    /// Returns a refusal reason when another non-sim Host is already serving this booth, else nil. Returns within ~2 s.
    public static func check(_ ctx: Context) async -> String? {
        guard !ctx.simMode else { return nil }
        let log = Log("HostGuard")
        guard let other = await findOtherLiveHost(excluding: ctx.hostId) else {
            log.debug("no other non-sim host seen window_ms=\(browseWindowMs)")
            return nil
        }
        let prefix = String(other.prefix(8))
        if ctx.override {
            log.warn("another non-sim host is advertising id=\(prefix); starting anyway (override)")
            return nil
        }
        log.warn("refusing to start: another non-sim host is advertising id=\(prefix)")
        return "Another Booth Brain Host (\(prefix)) is already running on this network. Only one Host may control "
            + "the booth. Quit that Host, or open this Mac as a Remote Console."
    }

    /// The TXT id of another live (non-sim) Host, or nil.
    static func otherLiveHostId(_ txt: [String: String], ownId: String) -> String? {
        guard txt["role"] == "host", txt["sim"] == "0", let id = txt["id"], !id.isEmpty, id != ownId else { return nil }
        return id
    }

    private static func findOtherLiveHost(excluding ownId: String) async -> String? {
        let log = Log("HostGuard")
        let q = DispatchQueue(label: "booth.hostguard")
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: WSParameters.bonjourType, domain: nil), using: params)
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            /// Resumes the continuation once. Only touched on `q`.
            final class Once: @unchecked Sendable {
                var done = false
                let fire: (String?) -> Void
                init(_ fire: @escaping (String?) -> Void) { self.fire = fire }
                func callAsFunction(_ id: String?) {
                    guard !done else { return }
                    done = true
                    fire(id)
                }
            }
            let finish = Once { id in
                browser.cancel()
                cont.resume(returning: id)
            }
            browser.browseResultsChangedHandler = { results, _ in
                for r in results {
                    if case .bonjour(let txt) = r.metadata, let id = otherLiveHostId(txt.dictionary, ownId: ownId) {
                        return finish(id)
                    }
                }
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed(let e):
                    log.warn("browse failed error=\(errorCode(e)); not blocking start")
                    finish(nil)
                case .waiting(let e):
                    log.debug("browse waiting error=\(errorCode(e))")
                default: break
                }
            }
            browser.start(queue: q)
            q.asyncAfter(deadline: .now() + .milliseconds(browseWindowMs)) { finish(nil) }
        }
    }
}
