// HostGuard: one Host per booth (I6). Called by BrainRuntime before any device is touched.
// S0 stub: always allows. The REMOTE lane implements Bonjour browsing for other Hosts.
import Foundation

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

    /// Returns a refusal reason when another non-sim Host is already serving this booth, else nil.
    public static func check(_ ctx: Context) async -> String? { nil }
}
