// LANE K owns the body. Input tap -> 16 kHz mono PCM16, 20 ms frames (640 bytes payload). STUB.
import Foundation

public final class TalkbackCapture {
    public init() {}
    /// onFrame receives PCM16 LE mono payload bytes for one 20 ms frame (no header).
    public func start(onFrame: @escaping (Data) -> Void) throws {}
    public func stop() {}
}
