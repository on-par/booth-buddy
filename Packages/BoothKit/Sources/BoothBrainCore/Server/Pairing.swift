// LANE A owns the body. Frozen surface: init(code:), verify(_:). STUB.
import Foundation

public final class Pairing: @unchecked Sendable {
    public let code: String
    public init(code: String) { self.code = code }
    public func verify(_ candidate: String) -> Bool { candidate == code }
}
