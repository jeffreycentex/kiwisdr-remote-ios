import Foundation
import KiwiKit

// MARK: Recording (Phase 3)

public enum RecordingFormat: String, Sendable, Codable, CaseIterable, Identifiable {
    case wav, m4a

    public var id: String { rawValue }

    /// "wav" / "m4a".
    public var fileExtension: String {
        switch self {
        case .wav: return "wav"
        case .m4a: return "m4a"
        }
    }

    /// "WAV (lossless)" / "M4A (AAC)".
    public var label: String {
        switch self {
        case .wav: return "WAV (lossless)"
        case .m4a: return "M4A (AAC)"
        }
    }
}

public enum RecordingName {
    /// Longest receiver-name part, in characters.
    static let maxReceiverLength = 32

    /// "2026-11-26_143012Z_10000.000kHz_AM_<receiver>.wav": UTC timestamp,
    /// frequency with 3 decimals (no grouping), mode label uppercased
    /// (KiwiMode case name, FMN not nnfm), receiver name sanitized to
    /// [A-Za-z0-9-] with runs of other characters collapsed to "-", trimmed
    /// of "-", at most 32 characters, omitted (with its "_") when empty.
    public static func make(date: Date, frequencyKHz: Double, mode: KiwiMode,
                            receiverName: String?, format: RecordingFormat) -> String {
        var name = timestamp(date) + "_" + frequencyText(frequencyKHz) + "kHz_" + mode.rawValue.uppercased()
        let receiver = sanitize(receiverName ?? "")
        if !receiver.isEmpty {
            name += "_" + receiver
        }
        return name + "." + format.fileExtension
    }

    /// "2026-11-26_143012Z" in UTC (Gregorian calendar).
    static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = pad(parts.year ?? 0, 4)
        let month = pad(parts.month ?? 0, 2)
        let day = pad(parts.day ?? 0, 2)
        let hour = pad(parts.hour ?? 0, 2)
        let minute = pad(parts.minute ?? 0, 2)
        let second = pad(parts.second ?? 0, 2)
        return "\(year)-\(month)-\(day)_\(hour)\(minute)\(second)Z"
    }

    /// kHz with exactly 3 decimals and no grouping: 10000 → "10000.000".
    static func frequencyText(_ kHz: Double) -> String {
        guard kHz.isFinite else {
            return "0.000"
        }
        let bounded = min(max(kHz, -1e12), 1e12)
        let hz = Int((bounded * 1000).rounded())
        let negative = hz < 0
        let magnitude = negative ? -hz : hz
        return (negative ? "-" : "") + String(magnitude / 1000) + "." + pad(magnitude % 1000, 3)
    }

    /// Letters and digits (ASCII) kept; every run of anything else, "-"
    /// included, becomes one "-"; leading/trailing "-" trimmed; at most 32
    /// characters.
    static func sanitize(_ text: String) -> String {
        var result = ""
        var pendingSeparator = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isAllowed = (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
            if isAllowed {
                if pendingSeparator && !result.isEmpty {
                    result.append("-")
                }
                pendingSeparator = false
                result.unicodeScalars.append(scalar)
            } else {
                pendingSeparator = true
            }
        }
        // Only ASCII is left, so characters and scalars agree.
        if result.count > maxReceiverLength {
            result = String(result.prefix(maxReceiverLength))
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        var text = String(abs(value))
        while text.count < width {
            text = "0" + text
        }
        return value < 0 ? "-" + text : text
    }
}

// MARK: Session limit countdown

public enum Countdown {
    /// "M:SS" under an hour, "H:MM:SS" from one hour; negative → "0:00".
    /// Rounds remaining time UP to the next second (so 0.2 s shows "0:01").
    /// NaN shows "0:00"; huge values are capped.
    public static func text(remaining: TimeInterval) -> String {
        guard !remaining.isNaN, remaining > 0 else {
            return "0:00"
        }
        // About 31 years; keeps the Int conversion safe.
        let capped = min(remaining, 1e9)
        let total = Int(capped.rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return "\(hours):\(twoDigits(minutes)):\(twoDigits(seconds))"
        }
        return "\(minutes):\(twoDigits(seconds))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
