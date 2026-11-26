import Foundation
import XCTest
@testable import KiwiKit

final class IMAADPCMDecoderTests: XCTestCase {

    // MARK: - Single codes from the initial state

    func testNibbleZeroFromInitialState() {
        // predictor 0, index 0, step 7.
        // diff = 7 >> 3 = 0. No bits set, so predictor = 0 + 0 = 0.
        // index = 0 + indexTable[0] (-1) = -1, clamped to 0.
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(decoder.decode(nibble: 0x0), 0)
        XCTAssertEqual(decoder.predictor, 0)
        XCTAssertEqual(decoder.stepIndex, 0)
    }

    func testNibbleSevenFromInitialState() {
        // step 7. diff = 7 >> 3 = 0.
        // bit 2: +7  -> 7
        // bit 1: +(7 >> 1) = +3 -> 10
        // bit 0: +(7 >> 2) = +1 -> 11
        // bit 3 clear, so predictor = 0 + 11 = 11.
        // index = 0 + indexTable[7] (8) = 8.
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(decoder.decode(nibble: 0x7), 11)
        XCTAssertEqual(decoder.predictor, 11)
        XCTAssertEqual(decoder.stepIndex, 8)
    }

    func testNibbleFifteenFromInitialState() {
        // Same magnitude as 0x7 (diff = 11), but bit 3 is set: predictor = 0 - 11 = -11.
        // index = 0 + indexTable[15] (8) = 8.
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(decoder.decode(nibble: 0xF), -11)
        XCTAssertEqual(decoder.stepIndex, 8)
    }

    func testOnlyLowFourBitsAreUsed() {
        // 0xF7 must decode exactly like 0x07.
        var decoder = IMAADPCMDecoder()
        XCTAssertEqual(decoder.decode(nibble: 0xF7), 11)
        XCTAssertEqual(decoder.stepIndex, 8)
    }

    func testSecondCodeUsesUpdatedStep() {
        // After 0x7: predictor 11, index 8, step 16.
        // 0x4: diff = 16 >> 3 = 2, bit 2: +16 -> 18. predictor = 11 + 18 = 29.
        // index = 8 + indexTable[4] (2) = 10.
        var decoder = IMAADPCMDecoder()
        _ = decoder.decode(nibble: 0x7)
        XCTAssertEqual(decoder.decode(nibble: 0x4), 29)
        XCTAssertEqual(decoder.stepIndex, 10)
    }

    // MARK: - Clamping

    func testPredictorClampsAtInt16Max() {
        var decoder = IMAADPCMDecoder()
        var last: Int16 = 0
        for _ in 0..<200 {
            let sample = decoder.decode(nibble: 0x7)
            // Positive codes never make the output go down.
            XCTAssertGreaterThanOrEqual(sample, last)
            last = sample
        }
        XCTAssertEqual(decoder.predictor, Int16.max)
        XCTAssertEqual(decoder.stepIndex, 88)
        // One more step at the top must stay at the top.
        XCTAssertEqual(decoder.decode(nibble: 0x7), Int16.max)
    }

    func testPredictorClampsAtInt16Min() {
        var decoder = IMAADPCMDecoder()
        var last: Int16 = 0
        for _ in 0..<200 {
            let sample = decoder.decode(nibble: 0xF)
            XCTAssertLessThanOrEqual(sample, last)
            last = sample
        }
        XCTAssertEqual(decoder.predictor, Int16.min)
        XCTAssertEqual(decoder.stepIndex, 88)
        XCTAssertEqual(decoder.decode(nibble: 0xF), Int16.min)
    }

    func testStepIndexClampsAtZero() {
        var decoder = IMAADPCMDecoder(stepIndex: 2)
        for _ in 0..<10 {
            _ = decoder.decode(nibble: 0x0)
        }
        XCTAssertEqual(decoder.stepIndex, 0)
        _ = decoder.decode(nibble: 0x3)
        XCTAssertEqual(decoder.stepIndex, 0)
    }

    func testStepIndexClampsAtEightyEight() {
        var decoder = IMAADPCMDecoder(stepIndex: 88)
        _ = decoder.decode(nibble: 0x7)
        XCTAssertEqual(decoder.stepIndex, 88)
        _ = decoder.decode(nibble: 0xC) // +2
        XCTAssertEqual(decoder.stepIndex, 88)
        _ = decoder.decode(nibble: 0x0) // -1
        XCTAssertEqual(decoder.stepIndex, 87)
    }

    func testInitClampsStepIndex() {
        XCTAssertEqual(IMAADPCMDecoder(stepIndex: 200).stepIndex, 88)
        XCTAssertEqual(IMAADPCMDecoder(stepIndex: -5).stepIndex, 0)
    }

    // MARK: - Byte decoding

    func testByteDecodeLowFirst() {
        // 0x70, low nibble first:
        //   0x0 from initial state -> 0, index stays 0.
        //   0x7 at index 0 (step 7) -> 11, index 8.
        var decoder = IMAADPCMDecoder(nibbleOrder: .lowFirst)
        let bytes: [UInt8] = [0x70]
        XCTAssertEqual(decoder.decode(bytes), [0, 11])
        XCTAssertEqual(decoder.stepIndex, 8)
    }

    func testByteDecodeHighFirst() {
        // 0x70, high nibble first:
        //   0x7 from initial state -> 11, index 8.
        //   0x0 at index 8 (step 16): diff = 16 >> 3 = 2, predictor = 11 + 2 = 13,
        //   index = 8 - 1 = 7.
        var decoder = IMAADPCMDecoder(nibbleOrder: .highFirst)
        let bytes: [UInt8] = [0x70]
        XCTAssertEqual(decoder.decode(bytes), [11, 13])
        XCTAssertEqual(decoder.stepIndex, 7)
    }

    func testDefaultNibbleOrderIsLowFirst() {
        XCTAssertEqual(IMAADPCMDecoder().nibbleOrder, .lowFirst)
    }

    func testDecodeIntoAppends() {
        var decoder = IMAADPCMDecoder()
        var output: [Int16] = [42]
        let bytes: [UInt8] = [0x70]
        decoder.decode(bytes, into: &output)
        XCTAssertEqual(output, [42, 0, 11])
    }

    func testDecodeAcceptsData() {
        var decoder = IMAADPCMDecoder()
        let data = Data([0x70, 0x00])
        // Third code: 0x0 at index 8 -> 11 + 2 = 13, index 7.
        // Fourth code: 0x0 at index 7 (step 14): diff = 14 >> 3 = 1 -> 14, index 6.
        XCTAssertEqual(decoder.decode(data), [0, 11, 13, 14])
    }

    func testEmptyInput() {
        var decoder = IMAADPCMDecoder()
        let bytes: [UInt8] = []
        XCTAssertEqual(decoder.decode(bytes), [])
        XCTAssertEqual(decoder.predictor, 0)
        XCTAssertEqual(decoder.stepIndex, 0)
    }

    // MARK: - Reset

    func testResetRestoresState() {
        var decoder = IMAADPCMDecoder(nibbleOrder: .highFirst)
        let bytes: [UInt8] = [0x77, 0x77, 0x34]
        _ = decoder.decode(bytes)
        XCTAssertNotEqual(decoder.predictor, 0)
        XCTAssertNotEqual(decoder.stepIndex, 0)

        decoder.reset()
        XCTAssertEqual(decoder.predictor, 0)
        XCTAssertEqual(decoder.stepIndex, 0)
        XCTAssertEqual(decoder.nibbleOrder, .highFirst)
        XCTAssertEqual(decoder.decode(nibble: 0x7), 11)

        decoder.reset(predictor: -1234, stepIndex: 40)
        XCTAssertEqual(decoder.predictor, -1234)
        XCTAssertEqual(decoder.stepIndex, 40)

        decoder.reset(predictor: 5, stepIndex: 1000)
        XCTAssertEqual(decoder.stepIndex, 88)
    }

    func testInitialStateFromInit() {
        let decoder = IMAADPCMDecoder(predictor: 100, stepIndex: 8)
        XCTAssertEqual(decoder.predictor, 100)
        XCTAssertEqual(decoder.stepIndex, 8)
    }

    // MARK: - Round trip

    func testRoundTripSine() {
        let sampleRate = 12_000.0
        let frequency = 1_000.0
        let amplitude = 16_384.0 // half of full scale
        let count = 1_200

        var input: [Int16] = []
        input.reserveCapacity(count)
        for n in 0..<count {
            let value = amplitude * sin(2.0 * Double.pi * frequency * Double(n) / sampleRate)
            input.append(Int16(value.rounded()))
        }

        var encoder = ReferenceIMAADPCMEncoder()
        let codes = input.map { encoder.encode($0) }

        // Pack two codes per byte, low nibble first.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count / 2)
        var index = 0
        while index + 1 < codes.count {
            bytes.append(codes[index] | (codes[index + 1] << 4))
            index += 2
        }

        var decoder = IMAADPCMDecoder(nibbleOrder: .lowFirst)
        let output = decoder.decode(bytes)
        XCTAssertEqual(output.count, input.count)

        // The decoder must track the encoder's own reconstruction exactly.
        XCTAssertEqual(output, encoder.reconstructed)

        let skip = 32
        var sumSquares = 0.0
        for n in skip..<count {
            let error = Double(output[n]) - Double(input[n])
            sumSquares += error * error
        }
        let rms = (sumSquares / Double(count - skip)).squareRoot()
        let rmsFraction = rms / 32_768.0
        XCTAssertLessThan(rmsFraction, 0.02, "RMS error \(rms) is \(rmsFraction * 100)% of full scale")
    }
}

// MARK: - Reference encoder (standard IMA ADPCM)

/// A straightforward IMA ADPCM encoder, used only to test the decoder.
private struct ReferenceIMAADPCMEncoder {
    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]

    private static let stepTable: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]

    private var predictor: Int32 = 0
    private var stepIndex: Int = 0

    /// The samples the encoder predicts, which a correct decoder reproduces.
    private(set) var reconstructed: [Int16] = []

    /// Encodes one sample and returns its 4-bit code.
    mutating func encode(_ sample: Int16) -> UInt8 {
        var step = Self.stepTable[stepIndex]
        var diff = Int32(sample) - predictor
        var code: UInt8 = 0
        if diff < 0 {
            code = 8
            diff = -diff
        }

        var delta = step >> 3
        if diff >= step {
            code |= 4
            diff -= step
            delta += step
        }
        step >>= 1
        if diff >= step {
            code |= 2
            diff -= step
            delta += step
        }
        step >>= 1
        if diff >= step {
            code |= 1
            delta += step
        }

        if code & 8 != 0 {
            predictor -= delta
        } else {
            predictor += delta
        }
        predictor = min(max(predictor, Int32(Int16.min)), Int32(Int16.max))
        stepIndex = min(max(stepIndex + Self.indexTable[Int(code)], 0), 88)

        reconstructed.append(Int16(predictor))
        return code
    }
}
