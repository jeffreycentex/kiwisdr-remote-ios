import Foundation
import XCTest
@testable import KiwiKit

final class WaterfallMathTests: XCTestCase {

    func testStartCounterWorkedExamples() {
        // Spec §14.3 worked example, confirmed by the server echo (§14.8).
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 10_000, zoom: 10, fullSpanKHz: 30_000), 5_584_213)
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 7_100, zoom: 5, fullSpanKHz: 30_000), 3_708_463)
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 15_000, zoom: 0, fullSpanKHz: 30_000), 0)
    }

    func testStartCounterClamping() {
        // Low edge: zoom 3 centred at 300 kHz would start below 0 (§14.8: server echoes start=0).
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 300, zoom: 3, fullSpanKHz: 30_000), 0)
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: -50, zoom: 10, fullSpanKHz: 30_000), 0)
        // High edge: the span stays inside the band.
        let top = WaterfallMath.startCounter(centerKHz: 40_000, zoom: 1, fullSpanKHz: 30_000)
        XCTAssertEqual(top, 8_388_608) // start 15 000 kHz
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 1e9, zoom: 0, fullSpanKHz: 30_000), 0)
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: .nan, zoom: 0, fullSpanKHz: 30_000), 0)
        XCTAssertEqual(WaterfallMath.startCounter(centerKHz: 10_000, zoom: 10, fullSpanKHz: 0), 0)
    }

    func testStartKHzAndSpan() {
        XCTAssertEqual(WaterfallMath.startKHz(counter: 5_584_213, fullSpanKHz: 30_000), 9_985.350966, accuracy: 1e-6)
        XCTAssertEqual(WaterfallMath.spanKHz(zoom: 14, fullSpanKHz: 30_000), 1.8310546875)
        XCTAssertEqual(WaterfallMath.spanKHz(zoom: 0, fullSpanKHz: 32_000), 32_000)
    }

    func testDBm() {
        XCTAssertEqual(WaterfallMath.dBm(value: 177, calibrationDB: -13), -91)
        XCTAssertEqual(WaterfallMath.dBm(value: 255, calibrationDB: 0), 0)
        XCTAssertEqual(WaterfallMath.dBm(value: 0, calibrationDB: 0), -255)
    }

    func testDecodeCompressed() {
        // §14.4 worked example: 0x07 from a fresh decoder → 11, 13. Then pad.
        var payload: [UInt8] = [0x07]
        payload.append(contentsOf: [UInt8](repeating: 0x00, count: 10))
        let values = WaterfallMath.decodeCompressed(payload)
        XCTAssertEqual(values.count, 22 - 10)

        var reference = IMAADPCMDecoder()
        let samples = reference.decode(payload)
        XCTAssertEqual(Array(samples.prefix(2)), [11, 13])
        XCTAssertEqual(values, samples.dropFirst(10).map { UInt8(clamping: $0) })

        // Too short to hold any bin.
        XCTAssertEqual(WaterfallMath.decodeCompressed([UInt8](repeating: 0x77, count: 5)), [])
        XCTAssertEqual(WaterfallMath.decodeCompressed([UInt8]()), [])
    }

    func testDecodeCompressedClamps() {
        // 0x77 repeatedly ramps far above 255; 0xFF ramps below 0.
        let high = WaterfallMath.decodeCompressed([UInt8](repeating: 0x77, count: 40))
        XCTAssertEqual(high.last, 255)
        let low = WaterfallMath.decodeCompressed([UInt8](repeating: 0xFF, count: 40))
        XCTAssertEqual(low.last, 0)
    }

    func testCommands() {
        XCTAssertEqual(
            WaterfallCommand.view(zoom: 10, centerKHz: 10_000, fullSpanKHz: 30_000, centerForm: true),
            "SET zoom=10 cf=10000.000000"
        )
        XCTAssertEqual(
            WaterfallCommand.view(zoom: 10, centerKHz: 10_000, fullSpanKHz: 30_000, centerForm: false),
            "SET zoom=10 start=5584213.000000"
        )
        XCTAssertEqual(
            WaterfallCommand.view(zoom: 0, centerKHz: 15_000, fullSpanKHz: 30_000, centerForm: true),
            "SET zoom=0 cf=15000.000000"
        )
        // Centre clamped so the span stays inside the band.
        XCTAssertEqual(
            WaterfallCommand.view(zoom: 3, centerKHz: 300, fullSpanKHz: 30_000, centerForm: true),
            "SET zoom=3 cf=1875.000000"
        )
        XCTAssertEqual(WaterfallCommand.speed(0), "SET wf_speed=1")
        XCTAssertEqual(WaterfallCommand.speed(9), "SET wf_speed=4")
        XCTAssertEqual(WaterfallCommand.compression(true), "SET wf_comp=1")
        XCTAssertEqual(WaterfallCommand.compression(false), "SET wf_comp=0")
    }

    func testVersionSelectsCommandForm() {
        XCTAssertTrue(WaterfallCommand.supportsCenterForm(versionMajor: 1, versionMinor: 902))
        XCTAssertTrue(WaterfallCommand.supportsCenterForm(versionMajor: 1, versionMinor: 329))
        XCTAssertFalse(WaterfallCommand.supportsCenterForm(versionMajor: 1, versionMinor: 328))
        XCTAssertTrue(WaterfallCommand.supportsCenterForm(versionMajor: 2, versionMinor: 0))
        XCTAssertFalse(WaterfallCommand.supportsCenterForm(versionMajor: nil, versionMinor: 902))
        XCTAssertFalse(WaterfallCommand.supportsCenterForm(versionMajor: 1, versionMinor: nil))
    }

    func testWaterfallURL() {
        let server = KiwiServer(host: "kiwi.example.net")
        XCTAssertEqual(server.url(pathTimestamp: 1_795_722_720, stream: .waterfall)?.absoluteString,
                       "ws://kiwi.example.net:8073/1795722720/W/F")
        XCTAssertEqual(server.url(pathTimestamp: 1, stream: .sound)?.absoluteString,
                       "ws://kiwi.example.net:8073/1/SND")
    }
}
