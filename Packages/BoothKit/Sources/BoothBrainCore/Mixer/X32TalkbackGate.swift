// LANE B owns the body. Implements TalkbackConsoleGate for strip prefix S (e.g. "/ch/32"). STUB (always confirms).
import Foundation

public final class X32TalkbackGate: TalkbackConsoleGate, @unchecked Sendable {
    public let stripPrefix: String
    public var onUnsafeChange: (() -> Void)?
    public var isStripOpenCached: Bool? { false }
    public init(stripPrefix: String) { self.stripPrefix = stripPrefix }
    public func forceMute() async -> Bool { true }
    public func preflight(buses: [Int]) async throws {}
    public func open(buses: [Int]) async throws {}
    public func close() async -> Bool { true }
}
