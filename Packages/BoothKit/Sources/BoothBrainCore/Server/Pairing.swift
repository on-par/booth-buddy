// Pairing code check. The code is a shared secret; a connection that fails it `maxAttemptsPerConnection` times is closed.
import Foundation

public final class Pairing: @unchecked Sendable {
    public static let maxAttemptsPerConnection = 5
    public let code: String
    public init(code: String) { self.code = code }

    /// Constant-time comparison.
    public func verify(_ candidate: String) -> Bool {
        let a = Array(candidate.utf8), b = Array(code.utf8)
        var diff = a.count ^ b.count
        for i in 0..<max(a.count, b.count) {
            diff |= Int(i < a.count ? a[i] : 0) ^ Int(i < b.count ? b[i] : 0)
        }
        return diff == 0
    }
}
