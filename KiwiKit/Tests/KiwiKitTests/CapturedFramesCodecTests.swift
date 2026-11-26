import XCTest
@testable import KiwiKit

/// Decodes real SND frames from a KiwiSDR capture with the codec alone, checking
/// against values from an independent reference decoder.
final class CapturedFramesCodecTests: XCTestCase {
    func testADPCMStateCarriesAcrossRealFrames() {
        var decoder = IMAADPCMDecoder()
        for (index, hex) in CapturedFrames.adpcmHex.enumerated() {
            let frame = CapturedFrames.bytes(hex)
            XCTAssertEqual(frame.count, 1034, "frame \(index)")
            let samples = decoder.decode(frame[10...])
            let expected = CapturedFrames.adpcmExpected[index]
            XCTAssertEqual(samples.count, expected.sampleCount, "frame \(index)")
            XCTAssertEqual(Array(samples.prefix(8)), expected.firstSamples, "frame \(index)")
            XCTAssertEqual(Array(samples.suffix(4)), expected.lastSamples, "frame \(index)")
            XCTAssertEqual(samples.reduce(0) { $0 + Int($1) }, expected.sampleSum, "frame \(index)")
            XCTAssertEqual(decoder.predictor, expected.predictorAfter, "frame \(index)")
            XCTAssertEqual(decoder.stepIndex, expected.stepIndexAfter, "frame \(index)")
        }
    }

    /// Skipping the first (leftover) frame desynchronises the decoder: frame 2
    /// decoded from a fresh state must not match the carried-state result.
    func testSkippingFirstFrameGivesDifferentAudio() {
        var fresh = IMAADPCMDecoder()
        let second = CapturedFrames.bytes(CapturedFrames.adpcmHex[1])
        let samples = fresh.decode(second[10...])
        XCTAssertNotEqual(Array(samples.prefix(8)), CapturedFrames.adpcmExpected[1].firstSamples)
    }

    func testBigEndianPCMRealFrames() {
        for (index, hex) in CapturedFrames.pcmHex.enumerated() {
            let frame = CapturedFrames.bytes(hex)
            let samples = PCM.int16BigEndian(frame[10...])
            let expected = CapturedFrames.pcmExpected[index]
            XCTAssertEqual(samples.count, expected.sampleCount, "frame \(index)")
            XCTAssertEqual(Array(samples.prefix(8)), expected.firstSamples, "frame \(index)")
            XCTAssertEqual(samples.reduce(0) { $0 + Int($1) }, expected.sampleSum, "frame \(index)")
        }
    }

    func testRealHeaderFields() {
        for (index, hex) in CapturedFrames.adpcmHex.enumerated() {
            let frame = CapturedFrames.bytes(hex)
            XCTAssertEqual(Array(frame[0..<3]), Array("SND".utf8))
            XCTAssertEqual(frame[3], CapturedFrames.adpcmFlags[index])
            let sequence = UInt32(frame[4]) | UInt32(frame[5]) << 8 | UInt32(frame[6]) << 16 | UInt32(frame[7]) << 24
            XCTAssertEqual(sequence, CapturedFrames.adpcmSequences[index])
            let raw = UInt16(frame[8]) << 8 | UInt16(frame[9])
            XCTAssertEqual(raw, CapturedFrames.adpcmRSSIRaw[index])
        }
        // raw 340 -> 0.1 * 340 - 127 = -93.0 dBm
        XCTAssertEqual(0.1 * Double(CapturedFrames.adpcmRSSIRaw[0]) - 127, -93.0, accuracy: 1e-9)
    }
}
