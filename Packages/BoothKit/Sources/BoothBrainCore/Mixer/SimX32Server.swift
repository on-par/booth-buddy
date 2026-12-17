// LANE B owns the body. Frozen surface: init(port:talkbackStrip:), start() throws, stop(), SimConsoleDebug. STUB.
import Foundation

public final class SimX32Server: SimConsoleDebug, @unchecked Sendable {
    public var debugOffline = false
    public var debugStuck = false
    public init(port: UInt16, talkbackStrip: String) {}
    public func start() throws {}
    public func stop() {}
    public func debugGet(_ address: String) -> Double? { nil }
    public func debugSet(_ address: String, value: Double) {}
}
