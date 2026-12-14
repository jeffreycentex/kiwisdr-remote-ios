import Foundation
import XCTest
@testable import KiwiKit

/// Parses real W/F frames (spec §14.4, §14.8) and checks them against values
/// from an independent reference decoder.
final class WaterfallFrameTests: XCTestCase {

    private typealias Fixtures = WaterfallCapturedFrames

    private func check(
        _ hex: String,
        _ expected: WaterfallCapturedFrames.Expected,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> WaterfallFrame {
        let data = Fixtures.data(hex)
        XCTAssertEqual(data.count, expected.length, file: file, line: line)
        let frame = try WaterfallFrame(parsing: data)
        XCTAssertEqual(frame.sequence, expected.sequence, file: file, line: line)
        XCTAssertEqual(frame.zoom, expected.zoom, file: file, line: line)
        XCTAssertEqual(frame.isCompressed, expected.isCompressed, file: file, line: line)
        XCTAssertEqual(frame.startCounter, expected.startCounter, file: file, line: line)
        XCTAssertEqual(frame.values.count, expected.valueCount, file: file, line: line)
        XCTAssertEqual(Array(frame.values.prefix(8)), expected.firstValues, file: file, line: line)
        XCTAssertEqual(Array(frame.values.suffix(4)), expected.lastValues, file: file, line: line)
        XCTAssertEqual(frame.values.reduce(0) { $0 + Int($1) }, expected.valueSum, file: file, line: line)
        XCTAssertEqual(Self.peakBin(frame.values), expected.peakBin, file: file, line: line)
        return frame
    }

    private static func peakBin(_ values: [UInt8]) -> Int {
        var best = 0
        for (index, value) in values.enumerated() where value > values[best] {
            best = index
        }
        return best
    }

    private static func meanAbsoluteDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return .infinity }
        var total = 0
        for index in 0..<count {
            total += abs(Int(a[index]) - Int(b[index]))
        }
        return Double(total) / Double(count)
    }

    func testZoom0Uncompressed() throws {
        let frame = try check(Fixtures.z0UncompressedHex, Fixtures.z0UncompressedExpected)
        XCTAssertEqual(frame.zoom, 0)
        XCTAssertFalse(frame.isCompressed)
        XCTAssertEqual(frame.startCounter, 0)
        XCTAssertEqual(frame.startKHz(fullSpanKHz: 30_000), 0)
        XCTAssertEqual(frame.spanKHz(fullSpanKHz: 30_000), 30_000)
    }

    func testZoom10UncompressedAndCompressed() throws {
        let raw = try check(Fixtures.z10UncompressedHex, Fixtures.z10UncompressedExpected)
        let compressed = try check(Fixtures.z10CompressedHex, Fixtures.z10CompressedExpected)

        for frame in [raw, compressed] {
            XCTAssertEqual(frame.zoom, 10)
            XCTAssertEqual(frame.startCounter, 5_584_213)
            XCTAssertEqual(frame.startKHz(fullSpanKHz: 30_000), 9_985.351, accuracy: 0.001)
            XCTAssertEqual(frame.spanKHz(fullSpanKHz: 30_000), 29.296875)
            XCTAssertEqual(frame.values.count, 1024)
            // WWV 10 MHz carrier in the middle of the view.
            XCTAssertLessThanOrEqual(abs(Self.peakBin(frame.values) - 511), 3)
        }
        XCTAssertFalse(raw.isCompressed)
        XCTAssertTrue(compressed.isCompressed)
    }

    /// Spec §14.8 (U-5): the 10 extra ADPCM values are a settling ramp at the
    /// start, so the decoded line must line up with the uncompressed one.
    func testCompressedDecodeDropsSettlingRampAtStart() throws {
        let raw = try WaterfallFrame(parsing: Fixtures.data(Fixtures.z10UncompressedHex))
        let compressed = try WaterfallFrame(parsing: Fixtures.data(Fixtures.z10CompressedHex))

        // No ramp (11, 41, 53, ...) at the start; first values match the raw line.
        XCTAssertEqual(compressed.values.first, 54)
        XCTAssertEqual(raw.values.first, 55)
        XCTAssertLessThanOrEqual(abs(Int(compressed.values[0]) - Int(raw.values[0])), 3)

        let dropFirst = Self.meanAbsoluteDifference(compressed.values, raw.values)
        XCTAssertLessThan(dropFirst, 6)

        // The other alignment (dropping the last 10) matches worse.
        let bytes = CapturedFrames.bytes(Fixtures.z10CompressedHex)
        var decoder = IMAADPCMDecoder()
        let all = decoder.decode(bytes[16...]).map { UInt8(clamping: $0) }
        XCTAssertEqual(all.count, 1034)
        XCTAssertEqual(Array(all.prefix(3)), [11, 41, 53])
        let dropLast = Self.meanAbsoluteDifference(Array(all.dropLast(10)), raw.values)
        XCTAssertLessThan(dropFirst, dropLast)
    }

    func testDecoderIsResetForEveryFrame() throws {
        let data = Fixtures.data(Fixtures.z10CompressedHex)
        let first = try WaterfallFrame(parsing: data)
        let second = try WaterfallFrame(parsing: data)
        XCTAssertEqual(first, second)
    }

    func testDecodeStrictlyByFlag() throws {
        // A 517-byte payload without the flag is 517 raw bins.
        var bytes = CapturedFrames.bytes(Fixtures.z10CompressedHex)
        bytes[10] = 0x00
        let frame = try WaterfallFrame(bytes: bytes)
        XCTAssertFalse(frame.isCompressed)
        XCTAssertEqual(frame.zoom, 10)
        XCTAssertEqual(frame.values, Array(bytes[16...]))
        XCTAssertEqual(frame.values.count, 517)
    }

    func testSyntheticHeader() throws {
        let bytes: [UInt8] = [0x57, 0x2F, 0x46, 0x20,
                              0x2F, 0x96, 0x38, 0x00, // x_bin 3 708 463
                              0x05, 0x00, 0x00, 0x00, // zoom 5, uncompressed
                              0x05, 0x00, 0x00, 0x00, // sequence 5
                              0x9B, 0x9A, 0x00, 0xFF]
        let frame = try WaterfallFrame(bytes: bytes)
        XCTAssertEqual(frame, WaterfallFrame(sequence: 5, zoom: 5, isCompressed: false, startCounter: 3_708_463, values: [155, 154, 0, 255]))
        // Quantised to one counter unit (30 000 / 2^24 kHz ≈ 1.8 Hz).
        XCTAssertEqual(frame.startKHz(fullSpanKHz: 30_000), 6_631.25, accuracy: 0.002)
        XCTAssertEqual(frame.spanKHz(fullSpanKHz: 30_000), 937.5)
        XCTAssertEqual(frame.binWidthKHz(fullSpanKHz: 30_000), 937.5 / 4)
    }

    func testRejectsShortAndForeignMessages() {
        XCTAssertThrowsError(try WaterfallFrame(bytes: [0x57, 0x2F, 0x46, 0x20, 0, 0])) { error in
            XCTAssertEqual(error as? WaterfallFrameError, .tooShort(length: 6))
        }
        XCTAssertThrowsError(try WaterfallFrame(parsing: Data("MSG wf_setup".utf8))) { error in
            XCTAssertEqual(error as? WaterfallFrameError, .notWaterfall)
        }
        XCTAssertThrowsError(try WaterfallFrame(bytes: [])) { error in
            XCTAssertEqual(error as? WaterfallFrameError, .notWaterfall)
        }
    }

    func testHeaderOnlyFrameHasNoBins() throws {
        let compressedEmpty: [UInt8] = [0x57, 0x2F, 0x46, 0x20, 0, 0, 0, 0, 0x0A, 0, 0x01, 0, 1, 0, 0, 0]
        let frame = try WaterfallFrame(bytes: compressedEmpty)
        XCTAssertTrue(frame.isCompressed)
        XCTAssertEqual(frame.values, [])
    }
}
