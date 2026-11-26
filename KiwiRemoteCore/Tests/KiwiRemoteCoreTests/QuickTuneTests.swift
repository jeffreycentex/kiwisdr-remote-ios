import XCTest
@testable import KiwiRemoteCore

final class QuickTuneTests: XCTestCase {

    private func pairs(_ presets: [QuickTunePreset]) -> [String] {
        presets.map { "\($0.name)|\($0.frequencyKHz)" }
    }

    // MARK: Defaults

    func testDefaultsFitLimits() {
        let defaults = QuickTuneFile.defaults
        XCTAssertFalse(defaults.isEmpty)
        XCTAssertLessThanOrEqual(defaults.count, QuickTuneFile.maxPresets)
        for preset in defaults {
            XCTAssertFalse(preset.name.isEmpty)
            XCTAssertLessThanOrEqual(preset.name.count, QuickTuneFile.maxLabelLength, preset.name)
            XCTAssertGreaterThan(preset.frequencyKHz, 0)
            XCTAssertLessThanOrEqual(preset.frequencyKHz, FrequencyMath.maximumKHz)
        }
        XCTAssertEqual(Set(defaults.map(\.id)).count, defaults.count, "ids are unique")
    }

    func testDefaultsContainDesktopFrequencies() {
        let frequencies = Set(QuickTuneFile.defaults.map(\.frequencyKHz))
        for kHz in [2500.0, 5000, 10000, 15000, 20000, 7850, 3573, 7074, 10136, 14074, 18100, 21074] {
            XCTAssertTrue(frequencies.contains(kHz), "missing \(kHz)")
        }
    }

    func testDefaultsAreStable() {
        XCTAssertEqual(QuickTuneFile.defaults, QuickTuneFile.defaults)
    }

    // MARK: Format

    func testFormat() {
        let text = QuickTuneFile.format([
            QuickTunePreset(name: "WWV 10", frequencyKHz: 10000),
            QuickTunePreset(name: "FT8", frequencyKHz: 7074.5),
            QuickTunePreset(name: "Quarter", frequencyKHz: 7074.25),
        ])
        XCTAssertEqual(
            text,
            "# Name, frequency in kHz\nWWV 10, 10000\nFT8, 7074.5\nQuarter, 7074.25\n"
        )
    }

    func testFormatEmpty() {
        XCTAssertEqual(QuickTuneFile.format([]), "# Name, frequency in kHz\n")
    }

    func testRoundTripDefaults() {
        let result = QuickTuneFile.parse(QuickTuneFile.format(QuickTuneFile.defaults))
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), pairs(QuickTuneFile.defaults))
    }

    func testRoundTripCommaInNameAndFraction() {
        let presets = [
            QuickTunePreset(name: "A, B", frequencyKHz: 7074.5),
            QuickTunePreset(name: "x", frequencyKHz: 1.001),
        ]
        let result = QuickTuneFile.parse(QuickTuneFile.format(presets))
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), pairs(presets))
    }

    // MARK: Parse

    func testParseSkipsCommentsAndBlankLines() {
        let text = """
        # header
          # indented comment

        WWV 10, 10000
           \t
        FT8 , 7074.5
        """
        let result = QuickTuneFile.parse(text)
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), ["WWV 10|10000.0", "FT8|7074.5"])
    }

    func testParseCRLFAndBOM() {
        let text = "\u{FEFF}# Name, frequency in kHz\r\nWWV 5, 5000\r\n\r\nCHU, 7850\r\n"
        let result = QuickTuneFile.parse(text)
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), ["WWV 5|5000.0", "CHU|7850.0"])
    }

    func testParseBOMBeforeFirstPreset() {
        let result = QuickTuneFile.parse("\u{FEFF}WWV 5, 5000")
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), ["WWV 5|5000.0"])
    }

    func testParseBareCarriageReturns() {
        let result = QuickTuneFile.parse("A, 1000\rB, 2000\r")
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), ["A|1000.0", "B|2000.0"])
    }

    func testParseNameWithCommasUsesLastComma() {
        let result = QuickTuneFile.parse("Net, Sun, 7200\n")
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(pairs(result.presets), ["Net, Sun|7200.0"])
    }

    func testParseTruncatesNames() {
        let result = QuickTuneFile.parse("ABCDEFGHIJKLMN, 7074\nÑandú🎉🎉🎉🎉🎉🎉🎉🎉, 1000\n")
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(result.presets.map(\.name), ["ABCDEFGHIJ", "Ñandú🎉🎉🎉🎉🎉"])
        XCTAssertEqual(result.presets[1].name.count, 10)
    }

    func testParseTrimsNameAfterTruncation() {
        // The 10th character is a space.
        let result = QuickTuneFile.parse("Very long name, 7074")
        XCTAssertEqual(result.presets.map(\.name), ["Very long"])
    }

    func testParseInvalidLinesWarnWithLineNumbers() {
        let text = """
        # comment
        Good, 7074
        NoComma 7074
        , 7074
        Bad, abc
        Zero, 0
        Neg, -5
        Inf, inf
        NaN, nan
        Empty,
        Also good, 14074.5
        """
        let result = QuickTuneFile.parse(text)
        XCTAssertEqual(pairs(result.presets), ["Good|7074.0", "Also good|14074.5"])
        XCTAssertEqual(result.warnings.count, 8)
        let expectedPrefixes = (3...10).map { "Line \($0):" }
        for (warning, prefix) in zip(result.warnings, expectedPrefixes) {
            XCTAssertTrue(warning.hasPrefix(prefix), "\(warning) should start with \(prefix)")
        }
    }

    func testParseKeepsAtMostFifteenWithOneWarning() {
        let lines = (1...20).map { "P\($0), \(1000 + $0)" }
        let result = QuickTuneFile.parse(lines.joined(separator: "\n"))
        XCTAssertEqual(result.presets.count, QuickTuneFile.maxPresets)
        XCTAssertEqual(result.presets.first?.name, "P1")
        XCTAssertEqual(result.presets.last?.name, "P15")
        XCTAssertEqual(result.warnings.count, 1)
    }

    func testParseExactlyFifteenHasNoWarning() {
        let lines = (1...15).map { "P\($0), \(1000 + $0)" }
        let result = QuickTuneFile.parse(lines.joined(separator: "\n"))
        XCTAssertEqual(result.presets.count, 15)
        XCTAssertEqual(result.warnings, [])
    }

    func testParseEmpty() {
        let result = QuickTuneFile.parse("")
        XCTAssertEqual(result.presets, [])
        XCTAssertEqual(result.warnings, [])
    }
}
