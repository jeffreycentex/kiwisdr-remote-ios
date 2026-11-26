/// Kiwi-side noise blanker settings (spec §4.6).
public struct NoiseBlankerSettings: Sendable, Equatable, Hashable, Codable {

    /// Allowed gate time, microseconds. (The desktop UI steps by 100; only
    /// the range is enforced here.)
    public static let gateRangeMicroseconds: ClosedRange<Int> = 100...5000
    /// Allowed threshold, percent.
    public static let thresholdRangePercent: ClosedRange<Int> = 0...100

    /// Blanker on or off. Default off.
    public var isEnabled: Bool
    /// Gate time `G` in microseconds. Default 100.
    public var gateMicroseconds: Int
    /// Threshold `T` in percent. Default 50.
    public var thresholdPercent: Int

    public init(isEnabled: Bool = false, gateMicroseconds: Int = 100, thresholdPercent: Int = 50) {
        self.isEnabled = isEnabled
        self.gateMicroseconds = gateMicroseconds
        self.thresholdPercent = thresholdPercent
    }

    /// The defaults: disabled, 100 µs, 50 %. Also the "nothing applied" state
    /// at the start of every connection.
    public static let off = NoiseBlankerSettings()

    /// True when gate and threshold are inside their ranges.
    public var isValid: Bool {
        Self.gateRangeMicroseconds.contains(gateMicroseconds)
            && Self.thresholdRangePercent.contains(thresholdPercent)
    }
}

/// Kiwi-side WDSP filters (spec §4.7): Noise Reduction (`type=0`) and
/// Auto Notch (`type=1`).
public struct NoiseFilterSettings: Sendable, Equatable, Hashable, Codable {
    /// Noise Reduction on. Default off.
    public var noiseReduction: Bool
    /// Auto Notch on. Default off.
    public var autoNotch: Bool

    public init(noiseReduction: Bool = false, autoNotch: Bool = false) {
        self.noiseReduction = noiseReduction
        self.autoNotch = autoNotch
    }

    /// Both off.
    public static let off = NoiseFilterSettings()
}

/// The receiver's tuning range (spec §4.4, "Frequency limits").
public struct FrequencyLimits: Sendable, Equatable, Hashable {

    /// The server's `freq_offset`, kHz. Default 0.
    public var offsetKHz: Double
    /// The server's `bandwidth` divided by 1000, kHz. Default 30000.
    public var bandwidthKHz: Double

    public init(offsetKHz: Double = 0, bandwidthKHz: Double = 30_000) {
        self.offsetKHz = offsetKHz
        self.bandwidthKHz = bandwidthKHz
    }

    /// The offset in whole Hz.
    public var offsetHz: Int {
        Self.roundedInt(offsetKHz * 1000)
    }

    /// `max(1000 Hz, offset)`.
    public var lowestHz: Int {
        max(1000, offsetHz)
    }

    /// `(offset + bandwidth) × 1000` Hz, never below `lowestHz`.
    public var highestHz: Int {
        max(lowestHz, Self.roundedInt((offsetKHz + bandwidthKHz) * 1000))
    }

    /// True when `hz` is inside `lowestHz...highestHz`.
    public func contains(_ hz: Int) -> Bool {
        hz >= lowestHz && hz <= highestHz
    }

    /// Clamps `hz` to `lowestHz...highestHz`.
    public func clamp(_ hz: Int) -> Int {
        min(max(hz, lowestHz), highestHz)
    }

    /// Rounds to Int without trapping on non-finite or huge values.
    static func roundedInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let limited = min(max(value, -1e15), 1e15)
        return Int(limited.rounded())
    }
}
