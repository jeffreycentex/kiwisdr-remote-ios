import XCTest
@testable import KiwiRemoteCore

final class FrequencyRangeTests: XCTestCase {

    // MARK: FrequencyRange

    func testStandard() {
        XCTAssertEqual(FrequencyRange.standard, FrequencyRange(lowKHz: 1, highKHz: 32_000))
        XCTAssertEqual(FrequencyRange.standard.lowKHz, FrequencyMath.minimumKHz)
        XCTAssertEqual(FrequencyRange.standard.highKHz, FrequencyMath.maximumKHz)
    }

    func testReceiverExamples() {
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: 0, bandwidthHz: 30_000_000),
                       FrequencyRange(lowKHz: 1, highKHz: 30_000))
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: 110_000, bandwidthHz: 30_000_000),
                       FrequencyRange(lowKHz: 110_001, highKHz: 140_000))
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: 0, bandwidthHz: 32_000_000),
                       FrequencyRange(lowKHz: 1, highKHz: 32_000))
    }

    func testReceiverDegenerateInput() {
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: 0, bandwidthHz: 0), FrequencyRange(lowKHz: 1, highKHz: 1))
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: 0, bandwidthHz: -5), FrequencyRange(lowKHz: 1, highKHz: 1))
        XCTAssertEqual(FrequencyRange.receiver(offsetKHz: .nan, bandwidthHz: 30_000_000),
                       FrequencyRange(lowKHz: 1, highKHz: 30_000))
    }

    func testContains() {
        let range = FrequencyRange.standard
        XCTAssertTrue(range.contains(1))
        XCTAssertTrue(range.contains(7074))
        XCTAssertTrue(range.contains(32_000))
        XCTAssertFalse(range.contains(0.999))
        XCTAssertFalse(range.contains(32_000.001))
        XCTAssertFalse(range.contains(.nan))
        XCTAssertFalse(range.contains(.infinity))
    }

    func testClamp() {
        let range = FrequencyRange.receiver(offsetKHz: 110_000, bandwidthHz: 30_000_000)
        XCTAssertEqual(range.clamp(120_000), 120_000)
        XCTAssertEqual(range.clamp(10_000), 110_001)
        XCTAssertEqual(range.clamp(200_000), 140_000)
        XCTAssertEqual(range.clamp(.nan), 110_001)
        XCTAssertEqual(range.clamp(-.infinity), 110_001)
        XCTAssertEqual(range.clamp(.infinity), 140_000)
    }

    func testCodableRoundTrip() throws {
        let range = FrequencyRange(lowKHz: 116_001, highKHz: 146_000)
        let data = try JSONEncoder().encode(range)
        XCTAssertEqual(try JSONDecoder().decode(FrequencyRange.self, from: data), range)
    }

    // MARK: step / parse with a range

    /// A 2 m transverter: offset 116 000 kHz, 30 MHz bandwidth → 116 001 ... 146 000.
    private let transverter = FrequencyRange.receiver(offsetKHz: 116_000, bandwidthHz: 30_000_000)

    func testStepWithTransverterRange() {
        XCTAssertEqual(FrequencyMath.step(144_200, by: .khz1, direction: 1, range: transverter), 144_201, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(144_200, by: .khz10, direction: -1, range: transverter), 144_190, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(144_174.03, by: .hz100, direction: 1, range: transverter), 144_174.1, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(144_200.0004, by: .khz1, direction: 0, range: transverter), 144_200, accuracy: 1e-9)
        // Clamped at both ends.
        XCTAssertEqual(FrequencyMath.step(146_000, by: .khz1, direction: 1, range: transverter), 146_000, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(116_001, by: .khz1, direction: -1, range: transverter), 116_001, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(7074, by: .khz1, direction: 1, range: transverter), 116_001, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(500_000, by: .khz1, direction: -1, range: transverter), 146_000, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.step(.nan, by: .khz1, direction: 1, range: transverter), 116_001, accuracy: 1e-9)
        // The standard function clamps a transverter frequency to 32 MHz.
        XCTAssertEqual(FrequencyMath.step(144_200, by: .khz1, direction: 1), 32_000, accuracy: 1e-9)
    }

    func testStepStandardRangeMatchesOldFunction() {
        let values: [Double] = [-5, 0, 1, 1.005, 7074, 7074.03, 7073.999999999, 31_999.995, 32_000, 50_000, .nan]
        for value in values {
            for step in TuningStep.allCases {
                for direction in [-1, 0, 1] {
                    XCTAssertEqual(FrequencyMath.step(value, by: step, direction: direction),
                                   FrequencyMath.step(value, by: step, direction: direction, range: .standard),
                                   "\(value) \(step) \(direction)")
                }
            }
        }
    }

    func testParseWithTransverterRange() {
        XCTAssertEqual(FrequencyMath.parse("144200", range: transverter) ?? 0, 144_200, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.parse("144,200.5", range: transverter) ?? 0, 144_200.5, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.parse("144.2 MHz", range: transverter) ?? 0, 144_200, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.parse("116001", range: transverter) ?? 0, 116_001, accuracy: 1e-9)
        XCTAssertEqual(FrequencyMath.parse("146000 kHz", range: transverter) ?? 0, 146_000, accuracy: 1e-9)
        XCTAssertNil(FrequencyMath.parse("116000", range: transverter))
        XCTAssertNil(FrequencyMath.parse("146001", range: transverter))
        XCTAssertNil(FrequencyMath.parse("7074", range: transverter))
        XCTAssertNil(FrequencyMath.parse("abc", range: transverter))
        // The standard function rejects it.
        XCTAssertNil(FrequencyMath.parse("144200"))
    }

    func testParseStandardRangeMatchesOldFunction() {
        for text in ["7074", "7,074.5", "7.074 MHz", "1000 Hz", "999 Hz", "32 MHz", "32001", "0", "-1", "abc", ""] {
            XCTAssertEqual(FrequencyMath.parse(text), FrequencyMath.parse(text, range: .standard), text)
        }
    }
}
