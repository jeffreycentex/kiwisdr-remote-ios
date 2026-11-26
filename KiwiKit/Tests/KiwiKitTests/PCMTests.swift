import Foundation
import XCTest
@testable import KiwiKit

final class PCMTests: XCTestCase {

    func testBigEndian() {
        let bytes: [UInt8] = [0x12, 0x34, 0xFF, 0xFE, 0x80, 0x00, 0x7F, 0xFF]
        XCTAssertEqual(PCM.int16BigEndian(bytes), [0x1234, -2, Int16.min, Int16.max])
    }

    func testLittleEndian() {
        let bytes: [UInt8] = [0x34, 0x12, 0xFE, 0xFF, 0x00, 0x80, 0xFF, 0x7F]
        XCTAssertEqual(PCM.int16LittleEndian(bytes), [0x1234, -2, Int16.min, Int16.max])
    }

    func testSameBytesDifferentEndianness() {
        let bytes: [UInt8] = [0x01, 0x02]
        XCTAssertEqual(PCM.int16BigEndian(bytes), [0x0102])
        XCTAssertEqual(PCM.int16LittleEndian(bytes), [0x0201])
    }

    func testOddTrailingByteIsIgnored() {
        let bytes: [UInt8] = [0x00, 0x01, 0x02]
        XCTAssertEqual(PCM.int16BigEndian(bytes), [0x0001])
        XCTAssertEqual(PCM.int16LittleEndian(bytes), [0x0100])

        let single: [UInt8] = [0xAB]
        XCTAssertEqual(PCM.int16BigEndian(single), [])
        XCTAssertEqual(PCM.int16LittleEndian(single), [])
    }

    func testEmptyInput() {
        let empty: [UInt8] = []
        XCTAssertEqual(PCM.int16BigEndian(empty), [])
        XCTAssertEqual(PCM.int16LittleEndian(empty), [])
    }

    func testDataInput() {
        let data = Data([0x80, 0x00, 0x00, 0x01])
        XCTAssertEqual(PCM.int16BigEndian(data), [Int16.min, 1])
    }

    func testFloatConversion() {
        let samples: [Int16] = [0, Int16.min, Int16.max, 16_384, -16_384]
        let floats = PCM.floats(from: samples)
        XCTAssertEqual(floats.count, 5)
        XCTAssertEqual(floats[0], 0.0)
        XCTAssertEqual(floats[1], -1.0)
        XCTAssertEqual(floats[2], Float(32_767) / 32_768.0, accuracy: 1e-7)
        XCTAssertLessThan(floats[2], 1.0)
        XCTAssertEqual(floats[3], 0.5)
        XCTAssertEqual(floats[4], -0.5)
    }
}
