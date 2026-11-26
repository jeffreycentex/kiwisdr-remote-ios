import Foundation
import KiwiRemoteCore

/// Nonisolated text helpers for frequencies (usable from models and views).
enum FrequencyText {
    /// "7074", "7074.5": kHz without trailing zeros or grouping.
    static func shortKHz(_ kHz: Double) -> String {
        var text = String(format: "%.3f", kHz)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// "1–32000 kHz", "110001–140000 kHz".
    static func range(_ range: FrequencyRange) -> String {
        "\(shortKHz(range.lowKHz))–\(shortKHz(range.highKHz)) kHz"
    }

    /// The decimal pad shows "," in comma-decimal locales. FrequencyMath.parse
    /// reads "," as a thousands separator, so treat a lone comma as the
    /// decimal point there ("7074,5" → "7074.5"). Text that already has a "."
    /// ("7,074.5") or more than one comma ("10,000,000 Hz") is left alone.
    static func normalizedDecimal(_ text: String) -> String {
        guard Locale.current.decimalSeparator == ",",
              !text.contains("."),
              text.filter({ $0 == "," }).count == 1 else { return text }
        return text.replacingOccurrences(of: ",", with: ".")
    }
}
