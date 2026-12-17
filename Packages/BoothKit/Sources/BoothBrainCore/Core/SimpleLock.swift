// Shared tiny lock helper.
import Foundation

/// NSLock wrapper without the async-context availability annotation (critical sections never suspend).
public final class SimpleLock: @unchecked Sendable {
    private let l = NSLock()
    public init() {}
    public func lock() { l.lock() }
    public func unlock() { l.unlock() }
}
