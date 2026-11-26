import XCTest
@testable import KiwiRemoteCore

final class FrequencyTests: XCTestCase {

    // MARK: TuningStep

    func testTuningStepLabelsAndValues() {
        XCTAssertEqual(TuningStep.allCases.map(\.label), ["10 Hz", "100 Hz", "1 kHz", "5 kHz", "10 kHz"])
        XCTAssertEqual(TuningStep.allCases.map(\.hz), [10, 100, 1000, 5000, 10000])
        XCTAssertEqual(TuningStep.khz5.id, 5000)
    }

    // MARK: step

    private func assertStep(
        _ kHz: Double, _ step: TuningStep, _ direction: Int, _ expected: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = FrequencyMath.step(kHz, by: step, direction: direction)
        XCTAssertEqual(result, expected, accuracy: 1e-9,
                       "step(\(kHz), \(step), \(direction))", file: file, line: line)
    }

    func testStepOffGrid() {
        assertStep(7074.03, .hz100, 1, 7074.1)
        assertStep(7074.03, .hz100, -1, 7074.0)
        assertStep(7074.5, .khz1, 1, 7075)
        assertStep(7074.5, .khz1, -1, 7074)
        assertStep(7074, .khz5, 1, 7075)
        assertStep(7074, .khz5, -1, 7070)
        assertStep(7074, .khz10, 1, 7080)
        assertStep(7074, .khz10, -1, 7070)
        assertStep(7074.003, .hz10, 1, 7074.01)
        assertStep(7074.003, .hz10, -1, 7074.0)
    }

    func testStepOnGridMovesFullStep() {
        assertStep(7074, .khz1, 1, 7075)
        assertStep(7074, .khz1, -1, 7073)
        assertStep(7074.1, .hz100, 1, 7074.2)
        assertStep(7074.1, .hz100, -1, 7074.0)
        assertStep(7075, .khz5, 1, 7080)
        assertStep(7075, .khz5, -1, 7070)
        assertStep(7074.01, .hz10, 1, 7074.02)
        assertStep(7074.01, .hz10, -1, 7074.0)
    }

    func testStepIgnoresFloatNoise() {
        assertStep(7074.000000001, .hz100, 1, 7074.1)
        assertStep(7074.000000001, .hz100, -1, 7073.9)
        assertStep(7073.999999999, .hz100, 1, 7074.1)
        assertStep(7073.999999999, .hz100, -1, 7073.9)
        // 0.1 + 0.2 style accumulation.
        assertStep(7074.1 + 0.2 - 0.3, .khz1, 1, 7075)
    }

    func testStepResultIsWholeHz() {
        let result = FrequencyMath.step(7074.0004, by: .hz10, direction: 1)
        XCTAssertEqual(result, 7074.01, accuracy: 1e-9)
        XCTAssertEqual((result * 1000).rounded(), result * 1000, accuracy: 1e-6)
    }

    func testStepClampsAtBounds() {
        assertStep(31_999, .khz5, 1, 32_000)
        assertStep(32_000, .khz10, 1, 32_000)
        assertStep(31_999.995, .hz10, 1, 32_000)
        assertStep(1, .khz1, -1, 1)
        assertStep(1.005, .hz10, -1, 1)
        assertStep(1.005, .khz10, -1, 1)
        assertStep(50_000, .khz1, -1, 32_000)
        assertStep(-5, .khz1, 1, 1)
    }

    func testStepDirectionZeroAndNaN() {
        assertStep(7074.0004, .khz1, 0, 7074)
        XCTAssertEqual(FrequencyMath.step(.nan, by: .khz1, direction: 1), FrequencyMath.minimumKHz)
    }

    // MARK: parse

    private func assertParse(
        _ text: String, _ expected: Double?,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = FrequencyMath.parse(text)
        if let expected {
            guard let result else {
                XCTFail("parse(\"\(text)\") returned nil, expected \(expected)", file: file, line: line)
                return
            }
            XCTAssertEqual(result, expected, accuracy: 1e-9, "parse(\"\(text)\")", file: file, line: line)
        } else {
            XCTAssertNil(result, "parse(\"\(text)\") should be nil", file: file, line: line)
        }
    }

    func testParseAcceptedForms() {
        assertParse("7074", 7074)
        assertParse("7074.5", 7074.5)
        assertParse("7,074.5", 7074.5)
        assertParse("10,000", 10_000)
        assertParse("7.074 MHz", 7074)
        assertParse("7.074mhz", 7074)
        assertParse("7.074MHZ", 7074)
        assertParse("7074 kHz", 7074)
        assertParse("7074khz", 7074)
        assertParse("7074 KHz", 7074)
        assertParse("7074000 Hz", 7074)
        assertParse("7074000hz", 7074)
        assertParse("7,074,000 Hz", 7074)
        assertParse("  14074  ", 14074)
        assertParse("32 MHz", 32_000)
        assertParse("1", 1)
        assertParse("1000 Hz", 1)
    }

    func testParseRoundsToWholeHz() {
        assertParse("7074.0004", 7074)
        assertParse("14.0745 MHz", 14_074.5)
    }

    func testParseRejectsGarbage() {
        for text in ["", "   ", "abc", "7074x", "x7074", "7074 kHzz", "7.0.74", "1,2345", "12,34",
                     ",123", "7074,", "7,074.5,0", "MHz", "1e3", "0x1A", "inf", "nan", "7 074",
                     "+7074", "7074 Mhz Hz"] {
            assertParse(text, nil)
        }
    }

    func testParseRejectsNonPositiveAndOutOfRange() {
        for text in ["-7074", "-7.074 MHz", "0", "0.0", "0.5", "999 Hz", "32001", "32.001 MHz",
                     "33 MHz", "100000000 Hz"] {
            assertParse(text, nil)
        }
    }

    // MARK: display

    func testDisplay() {
        XCTAssertEqual(FrequencyMath.display(kHz: 10_000), "10,000.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 7074.5), "7,074.500")
        XCTAssertEqual(FrequencyMath.display(kHz: 7074), "7,074.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 999), "999.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 1), "1.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 32_000), "32,000.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 1_234_567.891), "1,234,567.891")
        XCTAssertEqual(FrequencyMath.display(kHz: 14_074.01), "14,074.010")
    }

    func testDisplayRounding() {
        // Exactly representable halves round away from zero.
        XCTAssertEqual(FrequencyMath.display(kHz: 1.0625), "1.063")
        XCTAssertEqual(FrequencyMath.display(kHz: 10_000.0625), "10,000.063")
        XCTAssertEqual(FrequencyMath.display(kHz: 0.0625), "0.063")
        XCTAssertEqual(FrequencyMath.display(kHz: 7074.0004), "7,074.000")
        XCTAssertEqual(FrequencyMath.display(kHz: 7074.0006), "7,074.001")
        XCTAssertEqual(FrequencyMath.display(kHz: 999.9996), "1,000.000")
    }

    func testDisplayNeverShowsNegativeZero() {
        XCTAssertEqual(FrequencyMath.display(kHz: 0), "0.000")
        XCTAssertEqual(FrequencyMath.display(kHz: -0.0), "0.000")
        XCTAssertEqual(FrequencyMath.display(kHz: -0.0001), "0.000")
        XCTAssertEqual(FrequencyMath.display(kHz: -0.0625), "-0.063")
        XCTAssertEqual(FrequencyMath.display(kHz: -1234.5), "-1,234.500")
    }

    func testPlainKHzText() {
        XCTAssertEqual(FrequencyMath.plainKHzText(7074), "7074")
        XCTAssertEqual(FrequencyMath.plainKHzText(7074.5), "7074.5")
        XCTAssertEqual(FrequencyMath.plainKHzText(7074.25), "7074.25")
        XCTAssertEqual(FrequencyMath.plainKHzText(7074.001), "7074.001")
        XCTAssertEqual(FrequencyMath.plainKHzText(10_000), "10000")
    }
}
