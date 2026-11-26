import Foundation
import XCTest
@testable import KiwiKit

final class SNDFrameTests: XCTestCase {

    /// Spec §6.6, uncompressed example.
    static let pcmExample: [UInt8] = [
        0x53, 0x4E, 0x44, 0x00, 0x05, 0x00, 0x00, 0x00, 0x01, 0xD6,
        0x00, 0x00, 0x1F, 0x40, 0xE0, 0xC0, 0x7F, 0xFF,
    ]

    /// Spec §6.6, compressed example.
    static let adpcmExample: [UInt8] = [
        0x53, 0x4E, 0x44, 0x10, 0x00, 0x00, 0x00, 0x00, 0x01, 0xD6, 0x77, 0x77, 0x08,
    ]

    private func mono(_ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line) -> SNDFrame? {
        guard case .mono(let frame) = SNDFrame.parse(bytes) else {
            XCTFail("expected a mono frame", file: file, line: line)
            return nil
        }
        return frame
    }

    func testUncompressedWorkedExample() throws {
        let frame = try XCTUnwrap(mono(Self.pcmExample))
        XCTAssertEqual(frame.flags, [])
        XCTAssertEqual(frame.sequence, 5)
        XCTAssertEqual(frame.rawSMeter, 470)
        XCTAssertEqual(frame.rssiDBm, -80.0, accuracy: 1e-9)
        XCTAssertFalse(frame.isCompressed)
        XCTAssertEqual(frame.payload.count, 8)

        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [0, 8000, -8000, 32_767])
        // PCM leaves the decoder alone.
        XCTAssertEqual(decoder.predictor, 0)
        XCTAssertEqual(decoder.stepIndex, 0)
    }

    func testCompressedWorkedExample() throws {
        let frame = try XCTUnwrap(mono(Self.adpcmExample))
        XCTAssertTrue(frame.isCompressed)
        XCTAssertEqual(frame.sequence, 0)
        XCTAssertEqual(frame.rssiDBm, -80.0, accuracy: 1e-9)

        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [11, 41, 104, 240, 221, 238])
        XCTAssertEqual(decoder.predictor, 238)
        XCTAssertEqual(decoder.stepIndex, 30)
    }

    func testADPCMStateCarriesAcrossFrames() throws {
        // The worked example split over two frames: 77 77 | 08.
        let first = try XCTUnwrap(mono([0x53, 0x4E, 0x44, 0x10, 0x01, 0, 0, 0, 0x01, 0xD6, 0x77, 0x77]))
        let second = try XCTUnwrap(mono([0x53, 0x4E, 0x44, 0x10, 0x02, 0, 0, 0, 0x01, 0xD6, 0x08]))

        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(first.decodeSamples(using: &decoder), [11, 41, 104, 240])
        XCTAssertEqual(decoder.predictor, 240)
        XCTAssertEqual(decoder.stepIndex, 32)
        XCTAssertEqual(second.decodeSamples(using: &decoder), [221, 238])
        XCTAssertEqual(decoder.predictor, 238)
        XCTAssertEqual(decoder.stepIndex, 30)

        // Decoding the second frame from a fresh state gives different audio:
        // the first frame must never be skipped.
        var fresh = IMAADPCMDecoder()
        XCTAssertNotEqual(second.decodeSamples(using: &fresh), [221, 238])
    }

    func testLowNibbleFirstEvenWithHighFirstDecoder() throws {
        let frame = try XCTUnwrap(mono(Self.adpcmExample))
        var decoder = IMAADPCMDecoder(nibbleOrder: .highFirst)
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [11, 41, 104, 240, 221, 238])
    }

    func testFirstFrameExtraFlagBitsAreIgnored() throws {
        // Real servers set 0x01 and 0x04 on the first frame: 0x15 / 0x05.
        var compressed = Self.adpcmExample
        compressed[3] = 0x15
        let first = try XCTUnwrap(mono(compressed))
        XCTAssertEqual(first.flags.rawValue, 0x15)
        XCTAssertTrue(first.isCompressed)
        XCTAssertFalse(first.isStereo)
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(first.decodeSamples(using: &decoder), [11, 41, 104, 240, 221, 238])

        var pcm = Self.pcmExample
        pcm[3] = 0x05
        let pcmFirst = try XCTUnwrap(mono(pcm))
        XCTAssertEqual(pcmFirst.flags.rawValue, 0x05)
        var unused = IMAADPCMDecoder()
        XCTAssertEqual(pcmFirst.decodeSamples(using: &unused), [0, 8000, -8000, 32_767])
    }

    func testLittleEndianFlag() throws {
        let frame = try XCTUnwrap(mono([0x53, 0x4E, 0x44, 0x80, 0, 0, 0, 0, 0, 0, 0x40, 0x1F, 0xC0, 0xE0]))
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [8000, -8000])
    }

    func testFlagDecoding() {
        let flags = SNDFlags(rawValue: 0x9A)
        XCTAssertTrue(flags.contains(.adcOverflow))
        XCTAssertTrue(flags.contains(.stereo))
        XCTAssertTrue(flags.contains(.compressed))
        XCTAssertTrue(flags.contains(.littleEndian))
        XCTAssertEqual(SNDFlags(rawValue: 0x02), .adcOverflow)
        XCTAssertEqual(SNDFlags([.compressed, .adcOverflow]).rawValue, 0x12)
    }

    func testSequenceIsLittleEndianAndSMeterBigEndian() throws {
        let frame = try XCTUnwrap(mono([0x53, 0x4E, 0x44, 0x02, 0x04, 0x03, 0x02, 0x01, 0x01, 0x54]))
        XCTAssertEqual(frame.sequence, 0x0102_0304)
        XCTAssertEqual(frame.rawSMeter, 0x0154)
        XCTAssertEqual(frame.rssiDBm, -93.0, accuracy: 1e-9)
        XCTAssertTrue(frame.hasADCOverflow)
        XCTAssertEqual(frame.payload, [])
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [])
    }

    func testRSSIFormula() {
        XCTAssertEqual(SNDFrame.rssiDBm(raw: 0), -127.0, accuracy: 1e-9)
        XCTAssertEqual(SNDFrame.rssiDBm(raw: 470), -80.0, accuracy: 1e-9)
        XCTAssertEqual(SNDFrame.rssiDBm(raw: 1140), -13.0, accuracy: 1e-9)
        XCTAssertEqual(SNDFrame.rssiDBm(raw: 0x0154), -93.0, accuracy: 1e-9)
        XCTAssertEqual(SNDFrame.rssiDBm(raw: 471), 0.1 * 471 - 127, accuracy: 1e-9)
    }

    func testShortFrameIsRejected() {
        XCTAssertEqual(SNDFrame.parse([0x53, 0x4E, 0x44, 0x00, 0x05, 0x00, 0x00, 0x00, 0x01]), .tooShort(length: 9))
        XCTAssertEqual(SNDFrame.parse([0x53, 0x4E, 0x44]), .tooShort(length: 3))
        XCTAssertEqual(SNDFrame.parse([0x4D, 0x53, 0x47, 0x20]), .notSND)
        XCTAssertEqual(SNDFrame.parse([UInt8]()), .notSND)
    }

    func testStereoFrameIsSkippedWithoutTouchingDecoder() throws {
        var bytes: [UInt8] = [0x53, 0x4E, 0x44, 0x18, 0x07, 0, 0, 0, 0x01, 0xD6]
        bytes += [UInt8](repeating: 0, count: 10) // GPS header
        bytes += [0x77, 0x77, 0x77, 0x77]
        guard case .stereo(let frame) = SNDFrame.parse(bytes) else {
            return XCTFail("expected stereo")
        }
        XCTAssertEqual(frame.sequence, 7)
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(frame.decodeSamples(using: &decoder), [])
        XCTAssertEqual(decoder.predictor, 0)
        XCTAssertEqual(decoder.stepIndex, 0)
    }

    func testRealSizedFrames() throws {
        var compressed: [UInt8] = [0x53, 0x4E, 0x44, 0x10, 0x01, 0, 0, 0, 0x01, 0x54]
        compressed += [UInt8](repeating: 0x00, count: 1024)
        var decoder = IMAADPCMDecoder()
        let compressedFrame = try XCTUnwrap(mono(compressed))
        let compressedSamples = compressedFrame.decodeSamples(using: &decoder)
        XCTAssertEqual(compressedSamples.count, 2048)

        var pcm: [UInt8] = [0x53, 0x4E, 0x44, 0x00, 0x01, 0, 0, 0, 0x01, 0x54]
        pcm += [UInt8](repeating: 0x00, count: 1024)
        let pcmFrame = try XCTUnwrap(mono(pcm))
        let pcmSamples = pcmFrame.decodeSamples(using: &decoder)
        XCTAssertEqual(pcmSamples.count, 512)
    }

    // MARK: - KiwiFrame dispatch

    func testFrameDispatch() {
        if case .message(let message) = KiwiFrame.parse(Data("MSG badp=0".utf8)) {
            XCTAssertEqual(message.items.first?.key, .badp(0))
        } else {
            XCTFail("expected MSG")
        }
        XCTAssertEqual(KiwiFrame.parse(Self.pcmExample), .sound(SNDFrame.parse(Self.pcmExample)))
        XCTAssertEqual(KiwiFrame.parse([0x53, 0x4E, 0x44, 0x00]), .sound(.tooShort(length: 4)))
        XCTAssertEqual(KiwiFrame.parse(Data("W/F xyz".utf8)), .ignored(tag: "W/F"))
        XCTAssertEqual(KiwiFrame.parse(Data("EXT a=b".utf8)), .ignored(tag: "EXT"))
        XCTAssertEqual(KiwiFrame.parse([UInt8]()), .ignored(tag: ""))
    }

    func testDataSliceWithNonZeroStartIndex() {
        let full = Data([0xAA, 0xBB] + Self.pcmExample)
        let slice = full.dropFirst(2)
        XCTAssertEqual(SNDFrame.parse(slice), SNDFrame.parse(Self.pcmExample))
    }
}
