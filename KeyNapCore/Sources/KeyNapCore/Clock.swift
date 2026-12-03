import Darwin

/// Monotonic time source. Unaffected by wall-clock changes.
public protocol MonotonicClock: Sendable {
    /// Nanoseconds from a monotonic source.
    func nowNanos() -> UInt64
}

/// Production clock backed by `CLOCK_UPTIME_RAW`.
public struct SystemMonotonicClock: MonotonicClock {
    public init() {}
    public func nowNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}
