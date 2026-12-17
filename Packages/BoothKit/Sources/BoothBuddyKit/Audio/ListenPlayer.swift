// LANE K owns the body. STUB.
import Foundation
import BoothProtocol

public final class ListenPlayer {
    public init() {}
    public func start(format: ListenState) {}
    public func enqueue(_ frame: AudioFrame) {}
    public func stop() {}
    public var bufferedMs: Int { 0 }
}
