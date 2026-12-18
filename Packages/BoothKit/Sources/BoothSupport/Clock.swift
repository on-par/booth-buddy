// Monotonic clock for safety timers (never wall clock).
import Foundation

public enum MonotonicClock {
    /// Milliseconds since an arbitrary fixed point; unaffected by wall-clock changes.
    public static func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}
