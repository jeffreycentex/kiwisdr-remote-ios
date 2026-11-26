import Foundation
import XCTest
@testable import KiwiKit

final class KiwiServerMessageTests: XCTestCase {

    private func frame(_ body: String, separator: UInt8 = 0x20) -> [UInt8] {
        [0x4D, 0x53, 0x47, separator] + Array(body.utf8)
    }

    func testParsesItemsLeftToRight() throws {
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame("audio_rate=12000 sample_rate=12001.135")))
        XCTAssertEqual(message.items.map(\.name), ["audio_rate", "sample_rate"])
        XCTAssertEqual(message.items[0].key, .audioRate(12_000))
        XCTAssertEqual(message.items[1].key, .sampleRate(12_001.135))
    }

    func testSeparatorByteIsSkippedWhateverItIs() throws {
        let zero = try XCTUnwrap(KiwiServerMessage(frame: frame("badp=0", separator: 0x00)))
        let space = try XCTUnwrap(KiwiServerMessage(frame: frame("badp=0", separator: 0x20)))
        XCTAssertEqual(zero, space)
        XCTAssertEqual(zero.items.first?.key, .badp(0))
    }

    func testSplitsAtFirstEquals() throws {
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame("foo=a=b")))
        XCTAssertEqual(message.items.first?.name, "foo")
        XCTAssertEqual(message.items.first?.rawValue, "a=b")
    }

    func testFlagsWithoutValueHaveEmptyValue() throws {
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame("is_multi_core cfg_loaded down")))
        XCTAssertEqual(message.items.map(\.name), ["is_multi_core", "cfg_loaded", "down"])
        XCTAssertEqual(message.items.map(\.rawValue), ["", "", ""])
        XCTAssertEqual(message.items.map(\.hasValue), [false, false, false])
        XCTAssertEqual(message.items[2].key, .down)
        XCTAssertEqual(message.items[0].key, .other(name: "is_multi_core", value: ""))
    }

    func testEmptyKeyValue() throws {
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame("cfg_loaded=")))
        XCTAssertEqual(message.items.first?.rawValue, "")
        XCTAssertEqual(message.items.first?.hasValue, true)
    }

    func testOnlySpecifiedKeysArePercentDecoded() throws {
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame(
            "redirect=http%3A%2F%2Fother.example%3A8074%2F ip_limit=1440%2C127.0.0.1 load_cfg=%7B%22a%22%3a1%7D last_community_download=2026%3a11"
        )))
        XCTAssertEqual(message.items[0].value, "http://other.example:8074/")
        XCTAssertEqual(message.items[0].key, .redirect("http://other.example:8074/"))
        // Not decoded.
        XCTAssertEqual(message.items[1].value, "1440%2C127.0.0.1")
        XCTAssertEqual(message.items[1].key, .ipLimit("1440%2C127.0.0.1"))
        // Decoded on demand, lower-case hex accepted.
        XCTAssertEqual(message.items[2].value, "{\"a\":1}")
        XCTAssertEqual(message.items[2].rawValue, "%7B%22a%22%3a1%7D")
        // Not in the list: raw.
        XCTAssertEqual(message.items[3].value, "2026%3a11")
    }

    func testLargeConfigBlobIsKeptRawInKey() throws {
        let blob = String(repeating: "%7B%22x%22%3A1%7D", count: 3000) // ~51 KB
        let message = try XCTUnwrap(KiwiServerMessage(frame: frame("load_dxcfg=\(blob)")))
        XCTAssertEqual(message.items.count, 1)
        XCTAssertEqual(message.items[0].key, .other(name: "load_dxcfg", value: blob))
    }

    func testTypedKeys() {
        XCTAssertEqual(KiwiServerKey(name: "bandwidth", rawValue: "30000000"), .bandwidth(30_000_000))
        XCTAssertEqual(KiwiServerKey(name: "freq_offset", rawValue: "0.000"), .frequencyOffset(0))
        XCTAssertEqual(KiwiServerKey(name: "freq_offset", rawValue: "116000.000"), .frequencyOffset(116_000))
        XCTAssertEqual(KiwiServerKey(name: "version_maj", rawValue: "1"), .versionMajor(1))
        XCTAssertEqual(KiwiServerKey(name: "version_min", rawValue: "902"), .versionMinor(902))
        XCTAssertEqual(KiwiServerKey(name: "badp", rawValue: "1"), .badp(1))
        XCTAssertEqual(KiwiServerKey(name: "too_busy", rawValue: "4"), .tooBusy(4))
        XCTAssertEqual(KiwiServerKey(name: "too_busy", rawValue: ""), .tooBusy(nil))
        XCTAssertEqual(KiwiServerKey(name: "down", rawValue: "1"), .down)
        XCTAssertEqual(KiwiServerKey(name: "ip_limit", rawValue: "1440,127.0.0.1"), .ipLimit("1440,127.0.0.1"))
        XCTAssertEqual(KiwiServerKey(name: "is_local", rawValue: "4,1,0"), .other(name: "is_local", value: "4,1,0"))
        XCTAssertEqual(KiwiServerKey(name: "audio_rate", rawValue: "12000.0"), .audioRate(12_000))
        XCTAssertEqual(KiwiServerKey(name: "sample_rate", rawValue: "11998.987141"), .sampleRate(11_998.987141))
    }

    func testMalformedValues() {
        XCTAssertEqual(KiwiServerKey(name: "audio_rate", rawValue: "abc"), .malformed(name: "audio_rate", value: "abc"))
        XCTAssertEqual(KiwiServerKey(name: "sample_rate", rawValue: "nan"), .malformed(name: "sample_rate", value: "nan"))
        XCTAssertEqual(KiwiServerKey(name: "sample_rate", rawValue: "0"), .malformed(name: "sample_rate", value: "0"))
        XCTAssertEqual(KiwiServerKey(name: "badp", rawValue: ""), .malformed(name: "badp", value: ""))
    }

    func testEmptyAndShortMessages() throws {
        XCTAssertEqual(try XCTUnwrap(KiwiServerMessage(frame: [0x4D, 0x53, 0x47])).items, [])
        XCTAssertEqual(try XCTUnwrap(KiwiServerMessage(frame: [0x4D, 0x53, 0x47, 0x20])).items, [])
        XCTAssertEqual(try XCTUnwrap(KiwiServerMessage(frame: frame("  a=1   b  "))).items.map(\.name), ["a", "b"])
        XCTAssertNil(KiwiServerMessage(frame: [0x53, 0x4E, 0x44, 0x00]))
        XCTAssertNil(KiwiServerMessage(frame: [0x4D, 0x53]))
    }

    func testItemLookup() {
        let message = KiwiServerMessage(body: "a=1 b=2 a=3")
        XCTAssertEqual(message.item(named: "a")?.rawValue, "1")
        XCTAssertNil(message.item(named: "c"))
    }
}
