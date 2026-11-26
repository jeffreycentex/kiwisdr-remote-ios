import XCTest
@testable import KiwiRemoteCore

final class DSPTests: XCTestCase {

    // MARK: DSPSettings

    func testDefaults() {
        let dsp = DSPSettings()
        XCTAssertFalse(dsp.noiseBlanker)
        XCTAssertEqual(dsp.noiseBlankerGateMicroseconds, 100)
        XCTAssertEqual(dsp.noiseBlankerThreshold, 50)
        XCTAssertFalse(dsp.noiseReduction)
        XCTAssertFalse(dsp.autoNotch)
        XCTAssertFalse(dsp.bandpassEnabled)
        XCTAssertEqual(dsp.bandpassLowHz, 300)
        XCTAssertEqual(dsp.bandpassHighHz, 2700)
        XCTAssertFalse(dsp.notchEnabled)
        XCTAssertEqual(dsp.notchHz, 1000)
        XCTAssertEqual(dsp.notchWidthHz, 100)
    }

    func testRoundTrip() throws {
        var dsp = DSPSettings()
        dsp.noiseBlanker = true
        dsp.noiseBlankerGateMicroseconds = 200
        dsp.noiseBlankerThreshold = 70
        dsp.noiseReduction = true
        dsp.autoNotch = true
        dsp.bandpassEnabled = true
        dsp.bandpassLowHz = 250
        dsp.bandpassHighHz = 3100.5
        dsp.notchEnabled = true
        dsp.notchHz = 1234
        dsp.notchWidthHz = 80
        let data = try JSONEncoder().encode(dsp)
        XCTAssertEqual(try JSONDecoder().decode(DSPSettings.self, from: data), dsp)
    }

    func testEmptyObjectDecodesToDefaults() throws {
        XCTAssertEqual(try JSONDecoder().decode(DSPSettings.self, from: Data("{}".utf8)), DSPSettings())
    }

    func testTolerantDecoding() throws {
        let json = #"""
        {"noiseBlanker":true,"noiseBlankerGateMicroseconds":"x","noiseBlankerThreshold":7.5,
         "noiseReduction":"yes","autoNotch":null,"bandpassLowHz":200,"bandpassHighHz":"wide",
         "notchHz":1500,"notchWidthHz":{"a":1},"futureField":[1,2]}
        """#
        let dsp = try JSONDecoder().decode(DSPSettings.self, from: Data(json.utf8))
        var expected = DSPSettings()
        expected.noiseBlanker = true
        expected.bandpassLowHz = 200
        expected.notchHz = 1500
        XCTAssertEqual(dsp, expected)
    }

    // MARK: EQMath.octaves

    func testOctaves() {
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 100), 0.1443899, accuracy: 1e-6)
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 1000), log2(3.0), accuracy: 1e-12)
        XCTAssertEqual(EQMath.octaves(centerHz: 2000, widthHz: 200), 0.1443899, accuracy: 1e-6)
    }

    func testOctavesClamping() {
        // Too narrow → minimum.
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 1), 0.05)
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 0), 0.05)
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: -50), 0.05)
        // Width larger than the centre allows: w clamped so c − w/2 = 1 Hz,
        // log2(1999) ≈ 10.97 → maximum.
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 10_000), 5.0)
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: 1998), 5.0)
        // Just under the maximum: c = 100, w = 187.5 → log2(193.75 / 6.25) = log2(31) ≈ 4.954.
        XCTAssertEqual(EQMath.octaves(centerHz: 100, widthHz: 187.5), log2(31.0), accuracy: 1e-12)
        // Degenerate input.
        XCTAssertEqual(EQMath.octaves(centerHz: 1, widthHz: 100), 0.05)
        XCTAssertEqual(EQMath.octaves(centerHz: 0, widthHz: 100), 0.05)
        XCTAssertEqual(EQMath.octaves(centerHz: .nan, widthHz: 100), 0.05)
        XCTAssertEqual(EQMath.octaves(centerHz: 1000, widthHz: .infinity), 0.05)
    }

    // MARK: EQMath.clampedBandpass

    private func assertBandpass(_ low: Double, _ high: Double, _ sampleRate: Double,
                                _ expectedLow: Double, _ expectedHigh: Double,
                                file: StaticString = #filePath, line: UInt = #line) {
        let result = EQMath.clampedBandpass(lowHz: low, highHz: high, sampleRate: sampleRate)
        XCTAssertEqual(result.low, expectedLow, accuracy: 1e-9, "low", file: file, line: line)
        XCTAssertEqual(result.high, expectedHigh, accuracy: 1e-9, "high", file: file, line: line)
    }

    func testClampedBandpass() {
        assertBandpass(300, 2700, 12_000, 300, 2700)
        assertBandpass(10, 2700, 12_000, 50, 2700)
        assertBandpass(300, 9000, 12_000, 300, 5950)
        assertBandpass(300, 30_000, 48_000, 300, 23_950)
        // Too close: high moves up to keep 100 Hz.
        assertBandpass(2000, 2050, 12_000, 2000, 2100)
        assertBandpass(2000, 2000, 12_000, 2000, 2100)
        // Inverted: low kept, high pushed above it.
        assertBandpass(3000, 300, 12_000, 3000, 3100)
        // At the top: low moves down.
        assertBandpass(5900, 5950, 12_000, 5850, 5950)
        assertBandpass(9000, 9500, 12_000, 5850, 5950)
        // At the bottom.
        assertBandpass(0, 0, 12_000, 50, 150)
        // Non-finite edges.
        assertBandpass(.nan, .nan, 12_000, 50, 5950)
        // Sample rate too low for the range.
        assertBandpass(300, 2700, 200, 50, 150)
        assertBandpass(300, 2700, .nan, 50, 150)
    }

    func testClampedBandpassInvariants() {
        for sampleRate in [8_000.0, 12_000, 20_250, 48_000] {
            for low in stride(from: -500.0, through: 30_000, by: 731) {
                for high in stride(from: -500.0, through: 30_000, by: 977) {
                    let result = EQMath.clampedBandpass(lowHz: low, highHz: high, sampleRate: sampleRate)
                    XCTAssertGreaterThanOrEqual(result.low, 50)
                    XCTAssertLessThanOrEqual(result.high, sampleRate / 2 - 50)
                    XCTAssertGreaterThanOrEqual(result.high - result.low, 100 - 1e-9)
                }
            }
        }
    }
}
