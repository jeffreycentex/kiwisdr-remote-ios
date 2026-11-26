import Foundation

/// Time source for `KiwiSession`: wall-clock time and sleeping. Inject a
/// manual implementation in tests so nothing waits in real time.
public protocol KiwiClock: Sendable {
    /// The current wall-clock time. Used for the URL timestamp, the
    /// once-per-second keepalive rule and the receive timeout.
    func now() -> Date
    /// Suspends for `duration`. Must throw `CancellationError` when the
    /// calling task is cancelled.
    func sleep(for duration: Duration) async throws
}

/// The real clock.
public struct SystemKiwiClock: KiwiClock {
    public init() {}

    public func now() -> Date {
        Date()
    }

    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

extension Duration {
    /// The duration in seconds, as a `TimeInterval`.
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) * 1e-18
    }
}
