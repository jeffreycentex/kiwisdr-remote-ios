import Foundation

// MARK: DSP settings

public struct DSPSettings: Sendable, Equatable, Codable {
    // Kiwi-side (sent to the receiver through KiwiSession)
    public var noiseBlanker: Bool
    public var noiseBlankerGateMicroseconds: Int
    public var noiseBlankerThreshold: Int
    public var noiseReduction: Bool
    public var autoNotch: Bool
    // Local (applied in the app's audio chain)
    public var bandpassEnabled: Bool
    public var bandpassLowHz: Double
    public var bandpassHighHz: Double
    public var notchEnabled: Bool
    public var notchHz: Double
    public var notchWidthHz: Double

    public init() {
        self.noiseBlanker = false
        self.noiseBlankerGateMicroseconds = 100
        self.noiseBlankerThreshold = 50
        self.noiseReduction = false
        self.autoNotch = false
        self.bandpassEnabled = false
        self.bandpassLowHz = 300
        self.bandpassHighHz = 2700
        self.notchEnabled = false
        self.notchHz = 1000
        self.notchWidthHz = 100
    }

    private enum CodingKeys: String, CodingKey {
        case noiseBlanker
        case noiseBlankerGateMicroseconds
        case noiseBlankerThreshold
        case noiseReduction
        case autoNotch
        case bandpassEnabled
        case bandpassLowHz
        case bandpassHighHz
        case notchEnabled
        case notchHz
        case notchWidthHz
    }

    /// Tolerant decoding: any missing/invalid field takes its default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = DSPSettings()

        func bool(_ key: CodingKeys, _ value: Bool) -> Bool {
            (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? value
        }
        func int(_ key: CodingKeys, _ value: Int) -> Int {
            (try? container.decodeIfPresent(Int.self, forKey: key)) ?? value
        }
        func double(_ key: CodingKeys, _ value: Double) -> Double {
            guard let decoded = (try? container.decodeIfPresent(Double.self, forKey: key)) ?? nil,
                  decoded.isFinite else {
                return value
            }
            return decoded
        }

        self.noiseBlanker = bool(.noiseBlanker, fallback.noiseBlanker)
        self.noiseBlankerGateMicroseconds = int(.noiseBlankerGateMicroseconds, fallback.noiseBlankerGateMicroseconds)
        self.noiseBlankerThreshold = int(.noiseBlankerThreshold, fallback.noiseBlankerThreshold)
        self.noiseReduction = bool(.noiseReduction, fallback.noiseReduction)
        self.autoNotch = bool(.autoNotch, fallback.autoNotch)
        self.bandpassEnabled = bool(.bandpassEnabled, fallback.bandpassEnabled)
        self.bandpassLowHz = double(.bandpassLowHz, fallback.bandpassLowHz)
        self.bandpassHighHz = double(.bandpassHighHz, fallback.bandpassHighHz)
        self.notchEnabled = bool(.notchEnabled, fallback.notchEnabled)
        self.notchHz = double(.notchHz, fallback.notchHz)
        self.notchWidthHz = double(.notchWidthHz, fallback.notchWidthHz)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(noiseBlanker, forKey: .noiseBlanker)
        try container.encode(noiseBlankerGateMicroseconds, forKey: .noiseBlankerGateMicroseconds)
        try container.encode(noiseBlankerThreshold, forKey: .noiseBlankerThreshold)
        try container.encode(noiseReduction, forKey: .noiseReduction)
        try container.encode(autoNotch, forKey: .autoNotch)
        try container.encode(bandpassEnabled, forKey: .bandpassEnabled)
        try container.encode(bandpassLowHz, forKey: .bandpassLowHz)
        try container.encode(bandpassHighHz, forKey: .bandpassHighHz)
        try container.encode(notchEnabled, forKey: .notchEnabled)
        try container.encode(notchHz, forKey: .notchHz)
        try container.encode(notchWidthHz, forKey: .notchWidthHz)
    }
}

// MARK: EQ math

public enum EQMath {
    /// AVAudioUnitEQ's bandwidth limits, in octaves.
    static let minimumOctaves = 0.05
    static let maximumOctaves = 5.0

    /// Bandwidth in octaves for a band of `widthHz` centred on `centerHz`:
    /// log2((c + w/2) / (c − w/2)), with w clamped so c − w/2 ≥ 1 Hz;
    /// result clamped to 0.05 ... 5.0 (AVAudioUnitEQ's limits).
    /// Non-finite input or a centre at or below 1 Hz gives the minimum.
    public static func octaves(centerHz: Double, widthHz: Double) -> Double {
        guard centerHz.isFinite, widthHz.isFinite, centerHz > 1 else {
            return minimumOctaves
        }
        let width = min(max(widthHz, 0), 2 * (centerHz - 1))
        let value = log2((centerHz + width / 2) / (centerHz - width / 2))
        guard value.isFinite else {
            return minimumOctaves
        }
        return min(max(value, minimumOctaves), maximumOctaves)
    }

    /// Clamps the local bandpass to 50 ... (sampleRate / 2 − 50) Hz with
    /// low < high − 100; returns (low, high). The edges end up at least
    /// 100 Hz apart: `low` is kept where possible and `high` moves up; at the
    /// top edge `low` moves down. A sample rate too low for that range (or
    /// non-finite) gives (50, 150).
    public static func clampedBandpass(lowHz: Double, highHz: Double, sampleRate: Double) -> (low: Double, high: Double) {
        let minimumEdge = 50.0
        let minimumGap = 100.0
        guard sampleRate.isFinite else {
            return (minimumEdge, minimumEdge + minimumGap)
        }
        let maximumEdge = sampleRate / 2 - 50
        guard maximumEdge - minimumEdge >= minimumGap else {
            return (minimumEdge, minimumEdge + minimumGap)
        }

        var low = lowHz.isFinite ? lowHz : minimumEdge
        var high = highHz.isFinite ? highHz : maximumEdge
        low = min(max(low, minimumEdge), maximumEdge - minimumGap)
        high = min(max(high, minimumEdge + minimumGap), maximumEdge)
        if high - low < minimumGap {
            high = low + minimumGap
            if high > maximumEdge {
                high = maximumEdge
                low = high - minimumGap
            }
        }
        return (low, high)
    }
}
