import XCTest
@testable import KiwiKit

final class KiwiModeTests: XCTestCase {

    func testWireNames() {
        XCTAssertEqual(KiwiMode.usb.wireName, "usb")
        XCTAssertEqual(KiwiMode.lsb.wireName, "lsb")
        XCTAssertEqual(KiwiMode.am.wireName, "am")
        XCTAssertEqual(KiwiMode.amn.wireName, "amn")
        XCTAssertEqual(KiwiMode.amw.wireName, "amw")
        XCTAssertEqual(KiwiMode.fmn.wireName, "nnfm")
        XCTAssertEqual(KiwiMode(wireName: "nnfm"), .fmn)
        XCTAssertEqual(KiwiMode(wireName: "USB"), .usb)
        XCTAssertNil(KiwiMode(wireName: "nbfm"))
    }

    func testDefaultPassbandsMatchSpecTable() {
        // Spec §4.4 "Default bandwidths".
        XCTAssertEqual(KiwiMode.usb.defaultPassband, Passband(lowHz: 200, highHz: 3000))
        XCTAssertEqual(KiwiMode.lsb.defaultPassband, Passband(lowHz: -3000, highHz: -200))
        XCTAssertEqual(KiwiMode.am.defaultPassband, Passband(lowHz: -4900, highHz: 4900))
        XCTAssertEqual(KiwiMode.amn.defaultPassband, Passband(lowHz: -2500, highHz: 2500))
        XCTAssertEqual(KiwiMode.amw.defaultPassband, Passband(lowHz: -6000, highHz: 6000))
        XCTAssertEqual(KiwiMode.fmn.defaultPassband, Passband(lowHz: -3000, highHz: 3000))
    }

    func testDefaultBandwidths() {
        XCTAssertEqual(KiwiMode.usb.defaultBandwidthHz, 2800)
        XCTAssertEqual(KiwiMode.lsb.defaultBandwidthHz, 2800)
        XCTAssertEqual(KiwiMode.am.defaultBandwidthHz, 9800)
        XCTAssertEqual(KiwiMode.amn.defaultBandwidthHz, 5000)
        XCTAssertEqual(KiwiMode.amw.defaultBandwidthHz, 12_000)
        XCTAssertEqual(KiwiMode.fmn.defaultBandwidthHz, 6000)
    }

    func testExplicitBandwidthEveryMode() {
        XCTAssertEqual(Passband(mode: .usb, bandwidthHz: 2400), Passband(lowHz: 200, highHz: 2600))
        XCTAssertEqual(Passband(mode: .lsb, bandwidthHz: 2400), Passband(lowHz: -2600, highHz: -200))
        XCTAssertEqual(Passband(mode: .am, bandwidthHz: 6000), Passband(lowHz: -3000, highHz: 3000))
        XCTAssertEqual(Passband(mode: .amn, bandwidthHz: 4000), Passband(lowHz: -2000, highHz: 2000))
        XCTAssertEqual(Passband(mode: .amw, bandwidthHz: 10_000), Passband(lowHz: -5000, highHz: 5000))
        XCTAssertEqual(Passband(mode: .fmn, bandwidthHz: 8000), Passband(lowHz: -4000, highHz: 4000))
    }

    func testOddBandwidthRoundsHalfDown() {
        XCTAssertEqual(Passband(mode: .am, bandwidthHz: 2501), Passband(lowHz: -1250, highHz: 1250))
        XCTAssertEqual(Passband(mode: .fmn, bandwidthHz: 101), Passband(lowHz: -50, highHz: 50))
    }

    func testBandwidthClamping() {
        XCTAssertEqual(Passband(mode: .usb, bandwidthHz: 50), Passband(lowHz: 200, highHz: 300))
        XCTAssertEqual(Passband(mode: .usb, bandwidthHz: 99_999), Passband(lowHz: 200, highHz: 12_200))
        XCTAssertEqual(Passband(mode: .lsb, bandwidthHz: 20_000), Passband(lowHz: -12_200, highHz: -200))
        XCTAssertEqual(Passband(mode: .am, bandwidthHz: 1), Passband(lowHz: -50, highHz: 50))
        XCTAssertEqual(Passband.effectiveBandwidthHz(100, mode: .usb), 100)
        XCTAssertEqual(Passband.effectiveBandwidthHz(12_000, mode: .usb), 12_000)
    }

    func testZeroNegativeOrMissingBandwidthMeansDefault() {
        for mode in KiwiMode.allCases {
            XCTAssertEqual(Passband(mode: mode, bandwidthHz: 0), mode.defaultPassband)
            XCTAssertEqual(Passband(mode: mode, bandwidthHz: -5), mode.defaultPassband)
            XCTAssertEqual(Passband(mode: mode, bandwidthHz: nil), mode.defaultPassband)
        }
    }

    func testWidth() {
        XCTAssertEqual(KiwiMode.usb.defaultPassband.widthHz, 2800)
        XCTAssertEqual(KiwiMode.am.defaultPassband.widthHz, 9800)
    }
}
