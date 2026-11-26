import Foundation

/// One Quick Tune button: a short label and a frequency.
public struct QuickTunePreset: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    /// 1...10 characters after trimming.
    public var name: String
    /// Frequency in kHz, > 0.
    public var frequencyKHz: Double

    public init(id: UUID = UUID(), name: String, frequencyKHz: Double) {
        self.id = id
        self.name = name
        self.frequencyKHz = frequencyKHz
    }
}

/// Reads and writes the desktop client's `quicktune.txt` format.
public enum QuickTuneFile {
    public static let maxPresets = 15
    public static let maxLabelLength = 10

    /// Desktop-compatible defaults: time stations and common FT8 / SSB
    /// frequencies. Content is fixed; the ids are generated once per launch.
    public static let defaults: [QuickTunePreset] = [
        QuickTunePreset(name: "WWV 2.5", frequencyKHz: 2500),
        QuickTunePreset(name: "WWV 5", frequencyKHz: 5000),
        QuickTunePreset(name: "WWV 10", frequencyKHz: 10000),
        QuickTunePreset(name: "WWV 15", frequencyKHz: 15000),
        QuickTunePreset(name: "WWV 20", frequencyKHz: 20000),
        QuickTunePreset(name: "CHU 3.33", frequencyKHz: 3330),
        QuickTunePreset(name: "CHU 7.85", frequencyKHz: 7850),
        QuickTunePreset(name: "80m FT8", frequencyKHz: 3573),
        QuickTunePreset(name: "40m FT8", frequencyKHz: 7074),
        QuickTunePreset(name: "30m FT8", frequencyKHz: 10136),
        QuickTunePreset(name: "20m FT8", frequencyKHz: 14074),
        QuickTunePreset(name: "17m FT8", frequencyKHz: 18100),
        QuickTunePreset(name: "15m FT8", frequencyKHz: 21074),
        QuickTunePreset(name: "40m SSB", frequencyKHz: 7200),
        QuickTunePreset(name: "20m SSB", frequencyKHz: 14250),
    ]

    /// Header line written by `format`.
    static let header = "# Name, frequency in kHz"

    /// Desktop `quicktune.txt` format: one `name, frequency in kHz` per line;
    /// lines starting with `#` (after leading whitespace) and blank lines are
    /// ignored; the name is trimmed and truncated to 10 characters; the
    /// frequency is the text after the LAST comma, trimmed, must be a positive
    /// number; at most 15 presets are kept (extra lines produce one warning).
    /// Invalid lines are skipped with a warning naming the line number.
    /// Accepts LF, CRLF and CR line endings and a leading UTF-8 BOM.
    public static func parse(_ text: String) -> (presets: [QuickTunePreset], warnings: [String]) {
        var body = text
        if body.unicodeScalars.first == "\u{FEFF}" {
            var scalars = body.unicodeScalars
            scalars.removeFirst()
            body = String(scalars)
        }

        // "\r\n" is a single Character in Swift; isNewline covers it, "\n" and "\r".
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })

        var presets: [QuickTunePreset] = []
        var warnings: [String] = []
        var droppedCount = 0

        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }

            guard let commaIndex = line.lastIndex(of: ",") else {
                warnings.append("Line \(lineNumber): expected \"name, frequency in kHz\".")
                continue
            }

            let rawName = line[line.startIndex..<commaIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = String(rawName.prefix(maxLabelLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                warnings.append("Line \(lineNumber): the name is empty.")
                continue
            }

            let frequencyText = line[line.index(after: commaIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let frequency = Double(frequencyText), frequency.isFinite, frequency > 0 else {
                warnings.append(
                    "Line \(lineNumber): \"\(frequencyText)\" is not a positive frequency in kHz."
                )
                continue
            }

            if presets.count >= maxPresets {
                droppedCount += 1
                continue
            }
            presets.append(QuickTunePreset(name: name, frequencyKHz: frequency))
        }

        if droppedCount > 0 {
            let noun = droppedCount == 1 ? "line was" : "lines were"
            warnings.append(
                "Only the first \(maxPresets) presets are kept; \(droppedCount) more \(noun) ignored."
            )
        }
        return (presets, warnings)
    }

    /// Inverse of `parse`: a `# Name, frequency in kHz` header line, then one
    /// `name, kHz` line each, kHz printed without trailing zeros (7074, 7074.5).
    /// Line breaks inside a name are replaced by spaces.
    public static func format(_ presets: [QuickTunePreset]) -> String {
        var text = header + "\n"
        for preset in presets {
            let name = preset.name
                .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            text += "\(name), \(FrequencyMath.plainKHzText(preset.frequencyKHz))\n"
        }
        return text
    }
}
