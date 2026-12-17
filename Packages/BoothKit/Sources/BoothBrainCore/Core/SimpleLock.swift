// Shared tiny lock helper.
import Foundation

/// NSLock wrapper without the async-context availability annotation (critical sections never suspend).
public final class SimpleLock: @unchecked Sendable {
    private let l = NSLock()
    public init() {}
    public func lock() { l.lock() }
    public func unlock() { l.unlock() }
}

/// A value read from any thread and written under `lock`. Reads and writes are each atomic; it does not
/// make read-modify-write sequences atomic (callers serialize those themselves).
@propertyWrapper
public struct Guarded<Value>: @unchecked Sendable {
    private final class Box: @unchecked Sendable {
        let lock = SimpleLock()
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private let box: Box
    public init(wrappedValue: Value) { box = Box(wrappedValue) }
    public var wrappedValue: Value {
        get { box.lock.lock(); defer { box.lock.unlock() }; return box.value }
        nonmutating set { box.lock.lock(); box.value = newValue; box.lock.unlock() }
    }
}
