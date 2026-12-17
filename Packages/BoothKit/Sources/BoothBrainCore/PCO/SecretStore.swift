// LANE D owns the body. Frozen surface: init(), appId, secret, save(appId:secret:). STUB.
import Foundation

public final class SecretStore: @unchecked Sendable {
    public init() {}
    public var appId: String? { nil }
    public var secret: String? { nil }
    @discardableResult public func save(appId: String, secret: String) -> Bool { false }
}
