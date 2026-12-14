import XCTest
@testable import KiwiRemoteCore

final class WaterfallTests: XCTestCase {

    // MARK: Bands and default view

    func testBandLookupPrefersNarrowestWideEnoughBand() {
        XCTAssertEqual(WaterfallBand.band(containing: 7074)?.name, "40 m")
        XCTAssertEqual(WaterfallBand.band(containing: 3950)?.name, "75 m BC")
        // WWV's 10 kHz "band" is too narrow to choose.
        XCTAssertNil(WaterfallBand.band(containing: 10000))
        XCTAssertNil(WaterfallBand.band(containing: 8000))
    }

    func testDefaultViewShowsWholeBand() {
        // 40 m: 300 kHz × 1.1 → zoom 6 (468.75 kHz), centred on the band.
        XCTAssertEqual(WaterfallViewport.defaultView(forKHz: 7074),
                       WaterfallViewport(zoom: 6, centerKHz: 7150))
        XCTAssertEqual(WaterfallViewport.defaultView(forKHz: 14074),
                       WaterfallViewport(zoom: 6, centerKHz: 14175))
        XCTAssertEqual(WaterfallViewport.defaultView(forKHz: 3950),
                       WaterfallViewport(zoom: 8, centerKHz: 3950))
    }

    func testDefaultViewWithoutBandCentresOnFrequency() {
        XCTAssertEqual(WaterfallViewport.defaultView(forKHz: 10000),
                       WaterfallViewport(zoom: 7, centerKHz: 10000))
    }

    func testDefaultViewClampsAtBottomEdge() {
        // 5 kHz, zoom 7 span 234.375: centre clamps to half a span.
        let view = WaterfallViewport.defaultView(forKHz: 5)
        XCTAssertEqual(view.zoom, 7)
        XCTAssertEqual(view.centerKHz, 117.1875, accuracy: 1e-9)
    }

    func testDefaultViewRespectsMaxZoom() {
        // Full 8 channel Kiwis cap zoom at 11.
        let view = WaterfallViewport.defaultView(forKHz: 3950, maxZoom: 5)
        XCTAssertEqual(view.zoom, 5)
    }

    func testDefaultViewWithFrequencyOffset() {
        // Transverter Kiwi: offset 110 000 kHz, nothing in the band table.
        let view = WaterfallViewport.defaultView(forKHz: 144_200, offsetKHz: 110_000)
        XCTAssertEqual(view.zoom, 7)
        XCTAssertEqual(view.centerKHz, 139_882.8125, accuracy: 1e-6)  // clamped to top
    }

    // MARK: Gestures

    func testPinchZoomsAroundAnchor() {
        let start = WaterfallViewport(zoom: 7, centerKHz: 10000)
        XCTAssertEqual(start.pinched(scale: 2, anchor: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 14),
                       WaterfallViewport(zoom: 8, centerKHz: 10000))
        let left = start.pinched(scale: 2, anchor: 0, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 14)
        XCTAssertEqual(left.zoom, 8)
        XCTAssertEqual(left.centerKHz, 9941.40625, accuracy: 1e-9)
        // Zooming out by 4× is two steps.
        XCTAssertEqual(start.pinched(scale: 0.25, anchor: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 14).zoom, 5)
    }

    func testPinchStopsAtLimits() {
        let view = WaterfallViewport(zoom: 11, centerKHz: 10000)
        XCTAssertEqual(view.pinched(scale: 8, anchor: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 11).zoom, 11)
        XCTAssertEqual(view.pinched(scale: 1.2, anchor: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 11), view)
        XCTAssertEqual(WaterfallViewport(zoom: 0, centerKHz: 15000)
            .pinched(scale: 0.1, anchor: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 14).zoom, 0)
    }

    func testPan() {
        let view = WaterfallViewport(zoom: 7, centerKHz: 10000)
        let moved = view.panned(byFraction: 0.5, fullSpanKHz: 30_000, offsetKHz: 0, maxZoom: 14)
        XCTAssertEqual(moved.centerKHz, 10117.1875, accuracy: 1e-9)
    }

    // MARK: Axis

    func testAxisTapToTune() {
        // zoom 10 frame from the capture: x_bin 5584213 → 9985.350966 kHz.
        let axis = WaterfallAxis(startKHz: 9985.350966, spanKHz: 29.296875)
        XCTAssertEqual(axis.tuneTarget(atFraction: 0.5, stepKHz: 1), 10000)
        XCTAssertEqual(axis.fraction(ofKHz: 10000), 0.5, accuracy: 0.001)
        XCTAssertEqual(axis.tuneTarget(atFraction: -1, stepKHz: 0), 9985.350966, accuracy: 1e-9)
    }

    // MARK: Colour

    func testIntensityUsesCalibration() {
        let map = WaterfallColorMap(floorDBm: -120, ceilingDBm: -60)
        // 177 − 255 − 13 = −91 dBm → 29/60.
        XCTAssertEqual(map.intensity(value: 177, calibrationDB: -13), 29.0 / 60.0, accuracy: 1e-9)
        XCTAssertEqual(map.intensity(value: 0, calibrationDB: 0), 0)
        XCTAssertEqual(map.intensity(value: 255, calibrationDB: 0), 1)
    }

    func testAutomaticLevelsSitBelowNoiseFloor() {
        let values = [UInt8](repeating: 150, count: 1000) + [UInt8](repeating: 200, count: 24)
        let map = WaterfallColorMap.automatic(values: values, calibrationDB: -13)
        XCTAssertEqual(map.floorDBm, 150 - 255 - 13 - 5)
        XCTAssertEqual(map.ceilingDBm - map.floorDBm, 55)
    }

    func testPaletteEnds() {
        XCTAssertEqual(WaterfallColorMap.palette.count, 256)
        XCTAssertEqual(WaterfallColorMap.palette[0], 0xFF00_0000)    // opaque black
        XCTAssertEqual(WaterfallColorMap.palette[255], 0xFFFF_FFFF)  // white
    }

    // MARK: Settings

    func testSettingsDefaultsAndCellularCap() {
        var settings = WaterfallSettings()
        XCTAssertTrue(settings.enabled)
        XCTAssertFalse(settings.showOnOuterScreen)
        XCTAssertTrue(settings.isShown(onInnerDisplay: true))
        XCTAssertFalse(settings.isShown(onInnerDisplay: false))
        XCTAssertTrue(settings.allowCellular)
        settings.speed = 4
        XCTAssertEqual(settings.effectiveSpeed(onCellular: false), 4)
        XCTAssertEqual(settings.effectiveSpeed(onCellular: true), 2)
    }

    func testReceiverSettingsWithoutWaterfallDecodeToDefault() throws {
        let json = #"{"address":"10.0.99.161:8073","volume":0.5}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(ReceiverSettings.self, from: json)
        XCTAssertEqual(settings.waterfall, WaterfallSettings())
        XCTAssertEqual(settings.address, "10.0.99.161:8073")
    }

    func testWaterfallSettingsRepairBadValues() throws {
        let json = #"{"speed":9,"floorDBm":-50,"ceilingDBm":-60,"allowCellular":false}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(WaterfallSettings.self, from: json)
        XCTAssertEqual(settings.speed, 2)
        XCTAssertEqual(settings.floorDBm, -120)
        XCTAssertEqual(settings.ceilingDBm, -60)
        XCTAssertFalse(settings.allowCellular)
    }

    func testReceiverSettingsRoundTrip() throws {
        var settings = ReceiverSettings()
        settings.waterfall.allowCellular = false
        settings.waterfall.speed = 3
        settings.waterfall.showOnOuterScreen = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(ReceiverSettings.self, from: data), settings)
    }
}
