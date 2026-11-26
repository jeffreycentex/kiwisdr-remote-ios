import Foundation

/// Tuning step sizes offered by the frequency controls.
public enum TuningStep: Int, CaseIterable, Sendable, Identifiable, Codable {
    case hz10 = 10
    case hz100 = 100
    case khz1 = 1000
    case khz5 = 5000
    case khz10 = 10000

    public var id: Int { rawValue }

    /// Step size in Hz.
    public var hz: Int { rawValue }

    /// Short label: "10 Hz", "100 Hz", "1 kHz", "5 kHz", "10 kHz".
    public var label: String {
        switch self {
        case .hz10: return "10 Hz"
        case .hz100: return "100 Hz"
        case .khz1: return "1 kHz"
        case .khz5: return "5 kHz"
        case .khz10: return "10 kHz"
        }
    }
}

/// Frequency stepping, parsing and display. All work is done in whole Hz
/// (integers) so floating-point noise never moves a value off the grid.
public enum FrequencyMath {
    public static let minimumKHz: Double = 1
    public static let maximumKHz: Double = 32_000

    /// Moves to the next grid point of `step` in `direction` (+1 / −1):
    /// 7074.03 kHz up by 100 Hz → 7074.1; down → 7074.0. A value already on
    /// the grid moves one full step. Result clamped to
    /// minimumKHz...maximumKHz and rounded to whole Hz. A `direction` of 0
    /// returns the clamped, rounded input.
    public static func step(_ kHz: Double, by step: TuningStep, direction: Int) -> Double {
        self.step(kHz, by: step, direction: direction, range: .standard)
    }

    /// Parses user input: "7074", "7074.5", "7,074.5" (thousands commas),
    /// "7.074 MHz", "7.074mhz", "7074 kHz", "7074000 Hz". Unit suffixes are
    /// case-insensitive, with or without a space. Returns kHz rounded to
    /// whole Hz, or nil if not a positive finite number or outside
    /// minimumKHz...maximumKHz.
    public static func parse(_ text: String) -> Double? {
        parse(text, range: .standard)
    }

    /// Display text in kHz with 3 decimals and thousands grouping, fixed
    /// (not locale-dependent): 10000 → "10,000.000"; 7074.5 → "7,074.500".
    /// Never shows "-0.000".
    public static func display(kHz: Double) -> String {
        guard kHz.isFinite else {
            return "—"
        }
        // 1e12 kHz is far beyond any receiver; the bound keeps Int conversion safe.
        let bounded = min(max(kHz, -1e12), 1e12)
        let hz = Int((bounded * 1000).rounded())
        if hz == 0 {
            return "0.000"
        }
        let negative = hz < 0
        let magnitude = negative ? -hz : hz
        let whole = magnitude / 1000
        let fraction = magnitude % 1000

        var text = negative ? "-" : ""
        text += groupThousands(whole)
        text += "."
        text += zeroPadded(fraction, width: 3)
        return text
    }

    // MARK: Internal helpers

    /// kHz as plain text without grouping or trailing zeros, rounded to whole
    /// Hz: 7074 → "7074", 7074.5 → "7074.5", 7074.25 → "7074.25".
    static func plainKHzText(_ kHz: Double) -> String {
        guard kHz.isFinite else {
            return "0"
        }
        let bounded = min(max(kHz, -1e12), 1e12)
        let hz = Int((bounded * 1000).rounded())
        if hz == 0 {
            return "0"
        }
        let negative = hz < 0
        let magnitude = negative ? -hz : hz
        let whole = magnitude / 1000
        let fraction = magnitude % 1000

        var text = negative ? "-" : ""
        text += String(whole)
        if fraction != 0 {
            var digits = zeroPadded(fraction, width: 3)
            while digits.hasSuffix("0") {
                digits.removeLast()
            }
            text += "." + digits
        }
        return text
    }

    /// Accepts digits with at most one ".", and optional thousands commas in
    /// the integer part ("7,074.5"). No signs, exponents, or other characters.
    private static func parsePlainDecimal(_ text: String) -> Double? {
        guard !text.isEmpty else {
            return nil
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else {
            return nil
        }
        let integerPart = String(parts[0])
        let fractionPart = parts.count == 2 ? String(parts[1]) : ""

        guard fractionPart.allSatisfy(isASCIIDigit) else {
            return nil
        }

        var integerDigits = integerPart
        if integerPart.contains(",") {
            let groups = integerPart.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, (1...3).contains(first.count) else {
                return nil
            }
            for group in groups.dropFirst() where group.count != 3 {
                return nil
            }
            integerDigits = groups.joined()
        }
        guard integerDigits.allSatisfy(isASCIIDigit) else {
            return nil
        }
        guard !integerDigits.isEmpty || !fractionPart.isEmpty else {
            return nil
        }

        let normalized = (integerDigits.isEmpty ? "0" : integerDigits)
            + (fractionPart.isEmpty ? "" : "." + fractionPart)
        return Double(normalized)
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        "0123456789".contains(character)
    }

    private static func groupThousands(_ value: Int) -> String {
        let digits = Array(String(value))
        var result = ""
        for (index, digit) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 {
                result.append(",")
            }
            result.append(digit)
        }
        return result
    }

    private static func zeroPadded(_ value: Int, width: Int) -> String {
        var text = String(value)
        while text.count < width {
            text = "0" + text
        }
        return text
    }

    /// Floor division for a positive divisor.
    private static func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        return (value % divisor != 0 && value < 0) ? quotient - 1 : quotient
    }

    /// Ceiling division for a positive divisor.
    private static func ceilDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        return (value % divisor != 0 && value > 0) ? quotient + 1 : quotient
    }
}

// MARK: Frequency range (transverter support)

/// An inclusive tuning range in kHz.
public struct FrequencyRange: Sendable, Equatable, Codable {
    public var lowKHz: Double
    public var highKHz: Double

    public init(lowKHz: Double, highKHz: Double) {
        self.lowKHz = lowKHz
        self.highKHz = highKHz
    }

    /// 1 kHz ... 32 000 kHz (the previous fixed limits).
    public static let standard = FrequencyRange(lowKHz: FrequencyMath.minimumKHz, highKHz: FrequencyMath.maximumKHz)

    /// A receiver's range from its `freq_offset` (kHz) and `bandwidth`
    /// (Hz): offset + max(1 kHz, 0) ... offset + bandwidth / 1000.
    /// E.g. offset 0, bandwidth 30 000 000 → 1...30 000; offset 110 000,
    /// bandwidth 30 000 000 → 110 001...140 000. A non-finite offset counts
    /// as 0; the upper end is never below the lower end.
    public static func receiver(offsetKHz: Double, bandwidthHz: Double) -> FrequencyRange {
        let offset = offsetKHz.isFinite ? offsetKHz : 0
        let width = bandwidthHz.isFinite ? max(bandwidthHz, 0) : 0
        let low = offset + 1
        let high = max(low, offset + width / 1000)
        return FrequencyRange(lowKHz: low, highKHz: high)
    }

    public func contains(_ kHz: Double) -> Bool {
        kHz >= lowKHz && kHz <= highKHz
    }

    /// `kHz` limited to the range. NaN gives `lowKHz`.
    public func clamp(_ kHz: Double) -> Double {
        if kHz.isNaN {
            return lowKHz
        }
        return min(max(kHz, lowKHz), highKHz)
    }

    /// The range in whole Hz, inside the range (low rounded up, high
    /// rounded down). Non-finite or inverted ranges are repaired: non-finite
    /// gives the standard range, inverted ends are swapped.
    fileprivate var hzBounds: (low: Int, high: Int) {
        guard lowKHz.isFinite, highKHz.isFinite else {
            return FrequencyRange.standard.hzBounds
        }
        // 1e12 kHz is far beyond any receiver; the bound keeps Int conversion safe.
        let a = min(max(lowKHz, -1e12), 1e12)
        let b = min(max(highKHz, -1e12), 1e12)
        let low = min(a, b)
        let high = max(a, b)
        var lowHz = Int((low * 1000).rounded(.up))
        var highHz = Int((high * 1000).rounded(.down))
        if lowHz > highHz {
            // A range narrower than 1 Hz between two whole-Hz points.
            lowHz = Int((low * 1000).rounded())
            highHz = lowHz
        }
        return (lowHz, highHz)
    }
}

extension FrequencyMath {
    /// As `step(_:by:direction:)` but clamped to `range`.
    /// The existing three-argument function behaves as `range: .standard`.
    public static func step(_ kHz: Double, by step: TuningStep, direction: Int, range: FrequencyRange) -> Double {
        let bounds = range.hzBounds
        if kHz.isNaN {
            return Double(bounds.low) / 1000
        }
        // Bound the input before converting to Int so huge values cannot trap.
        let magnitude = max(abs(Double(bounds.low)), abs(Double(bounds.high)), 1) / 1000
        let bounded = min(max(kHz, -magnitude), magnitude * 2)
        let hz = Int((bounded * 1000).rounded())
        let size = step.hz

        let target: Int
        if direction > 0 {
            target = floorDiv(hz, size) * size + size
        } else if direction < 0 {
            target = ceilDiv(hz, size) * size - size
        } else {
            target = hz
        }
        let clamped = min(max(target, bounds.low), bounds.high)
        return Double(clamped) / 1000
    }

    /// As `parse(_:)` but range-checked against `range`.
    /// The existing one-argument function behaves as `range: .standard`.
    public static func parse(_ text: String, range: FrequencyRange) -> Double? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Multiplier that converts the number to Hz.
        var toHz: Double = 1000
        if body.hasSuffix("mhz") {
            toHz = 1_000_000
            body.removeLast(3)
        } else if body.hasSuffix("khz") {
            toHz = 1000
            body.removeLast(3)
        } else if body.hasSuffix("hz") {
            toHz = 1
            body.removeLast(2)
        }
        body = body.trimmingCharacters(in: .whitespaces)

        guard let number = parsePlainDecimal(body) else {
            return nil
        }
        let hzValue = number * toHz
        guard hzValue.isFinite, hzValue > 0 else {
            return nil
        }
        let roundedHz = hzValue.rounded()
        let bounds = range.hzBounds
        guard roundedHz >= Double(bounds.low), roundedHz <= Double(bounds.high) else {
            return nil
        }
        return roundedHz / 1000
    }
}
