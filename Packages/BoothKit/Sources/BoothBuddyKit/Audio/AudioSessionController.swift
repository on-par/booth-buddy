// LANE K owns the body. .playAndRecord + [.allowBluetoothA2DP] only (no HFP, no defaultToSpeaker). STUB.
import Foundation

public final class AudioSessionController {
    public private(set) var outputRouteOK = true
    public private(set) var outputRouteName = "iPhone"
    public private(set) var isBluetoothRoute = false
    /// Called on the main queue after any route change.
    public var onRouteChange: (() -> Void)?
    /// Called on the main queue when an interruption begins.
    public var onInterruption: (() -> Void)?
    public init() {}
    public func activate() throws {}
    public func requestMicPermission(_ done: @escaping (Bool) -> Void) { done(false) }
    public var micPermissionGranted: Bool? { nil }
}
