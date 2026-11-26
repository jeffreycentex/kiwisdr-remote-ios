import Foundation

/// S-meter presentation (spec §6.4).
public enum SMeter {
    public static let minimumDBm: Double = -127
    public static let maximumDBm: Double = -13

    /// dBm level of S9.
    private static let s9DBm: Double = -73
    /// dB per S unit below S9.
    private static let dBPerSUnit: Double = 6

    /// 0...1 position on a bar spanning −127…−13 dBm (clamped). NaN maps to 0.
    public static func fraction(dBm: Double) -> Double {
        if dBm.isNaN {
            return 0
        }
        let position = (dBm - minimumDBm) / (maximumDBm - minimumDBm)
        return min(max(position, 0), 1)
    }

    /// "S0"…"S9", or "S9+N" (N = round(dBm + 73)) at or above −73 dBm; plain
    /// "S9" when N rounds to 0. Below S9: S = max(0, 9 + round((dBm + 73) / 6)).
    public static func label(dBm: Double) -> String {
        // Keep the value finite and small so the Int conversions cannot trap.
        let level = dBm.isNaN ? minimumDBm : min(max(dBm, -1000), 1000)
        if level >= s9DBm {
            let over = Int((level - s9DBm).rounded())
            return over == 0 ? "S9" : "S9+\(over)"
        }
        let units = 9 + Int(((level - s9DBm) / dBPerSUnit).rounded())
        return "S\(max(0, units))"
    }
}

/// Publishes at most one value per interval (default 100 ms).
public struct MeterThrottle: Sendable {
    private let interval: Duration
    private var lastPublished: ContinuousClock.Instant?

    public init(interval: Duration = .milliseconds(100)) {
        self.interval = interval
        self.lastPublished = nil
    }

    /// True if a value seen at `now` should be published (and records it).
    /// The first call always publishes; later calls publish only when at
    /// least `interval` has passed since the last published value.
    public mutating func shouldPublish(at now: ContinuousClock.Instant) -> Bool {
        if let last = lastPublished, last.duration(to: now) < interval {
            return false
        }
        lastPublished = now
        return true
    }
}
