import XCTest
@testable import KiwiRemoteCore

final class GeoTests: XCTestCase {

    // MARK: distanceKm

    func testKnownDistance() {
        // New Braunfels, TX to Austin, TX (city centres), about 73 km.
        let newBraunfels = GeoPoint(latitude: 29.703, longitude: -98.124)
        let austin = GeoPoint(latitude: 30.267, longitude: -97.743)
        let distance = Geo.distanceKm(newBraunfels, austin)
        XCTAssertGreaterThan(distance, 70)
        XCTAssertLessThan(distance, 76)
        XCTAssertEqual(Geo.distanceKm(austin, newBraunfels), distance, accuracy: 1e-9)
    }

    func testZeroAndAntipodes() {
        let point = GeoPoint(latitude: 12.5, longitude: -45)
        XCTAssertEqual(Geo.distanceKm(point, point), 0, accuracy: 1e-9)

        let halfCircumference = Double.pi * 6371.0088   // ≈ 20 015.1 km
        XCTAssertEqual(Geo.distanceKm(GeoPoint(latitude: 0, longitude: 0),
                                      GeoPoint(latitude: 0, longitude: 180)),
                       halfCircumference, accuracy: 0.01)
        XCTAssertEqual(Geo.distanceKm(GeoPoint(latitude: 10, longitude: 20),
                                      GeoPoint(latitude: -10, longitude: -160)),
                       halfCircumference, accuracy: 0.01)
        XCTAssertEqual(Geo.distanceKm(GeoPoint(latitude: 90, longitude: 0),
                                      GeoPoint(latitude: -90, longitude: 0)),
                       halfCircumference, accuracy: 0.01)
        XCTAssertEqual(halfCircumference, 20_015, accuracy: 1)
    }

    func testDateLineDistanceIsShort() {
        // 1 degree of longitude at the equator ≈ 111.2 km, across ±180.
        let distance = Geo.distanceKm(GeoPoint(latitude: 0, longitude: 179.5),
                                      GeoPoint(latitude: 0, longitude: -179.5))
        XCTAssertEqual(distance, 111.19, accuracy: 0.05)
    }

    // MARK: Maidenhead

    private func assertPoint(_ point: GeoPoint?, _ latitude: Double, _ longitude: Double,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let point else {
            return XCTFail("nil point", file: file, line: line)
        }
        XCTAssertEqual(point.latitude, latitude, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(point.longitude, longitude, accuracy: 1e-9, file: file, line: line)
    }

    func testMaidenheadCentres() {
        assertPoint(Geo.point(maidenhead: "AA"), -85, -170)
        assertPoint(Geo.point(maidenhead: "RR"), 85, 170)
        assertPoint(Geo.point(maidenhead: "EL"), 25, -90)
        assertPoint(Geo.point(maidenhead: "EL09"), 29.5, -99)
        assertPoint(Geo.point(maidenhead: "el09"), 29.5, -99)
        assertPoint(Geo.point(maidenhead: " EL09 "), 29.5, -99)
        assertPoint(Geo.point(maidenhead: "JO53cn"), 53.5625, 10 + 2.5 / 12)
        assertPoint(Geo.point(maidenhead: "JO53CN"), 53.5625, 10 + 2.5 / 12)
        assertPoint(Geo.point(maidenhead: "EL09wq"), 29.6875, -98.125)
        assertPoint(Geo.point(maidenhead: "JO53HO21"), 53 + 14.0 / 24 + 1.0 / 240 + 1.0 / 480,
                    10 + 7.0 / 12 + 2.0 / 120 + 1.0 / 240)
    }

    func testMaidenheadMatchesReceiverPositions() throws {
        // N5SNT: gps (29.67, -98.12), grid EL09wq.
        let grid = try XCTUnwrap(Geo.point(maidenhead: "EL09wq"))
        XCTAssertLessThan(Geo.distanceKm(grid, GeoPoint(latitude: 29.67, longitude: -98.12)), 5)
    }

    func testMaidenheadInvalid() {
        for text in ["", " ", "E", "EL0", "EL09r", "EL09rq4", "EL09rq456", "SL09", "ES09", "1L09",
                     "EL0A", "ELA9", "EL09yq", "EL09rz", "EL09r1", "EL09rqA5", "EL09rq4X", "É L09", "EL-9"] {
            XCTAssertNil(Geo.point(maidenhead: text), "\"\(text)\" should be invalid")
        }
    }

    // MARK: latLon

    func testLatLonParsing() {
        XCTAssertEqual(Geo.point(latLon: "29.67, -98.12"), GeoPoint(latitude: 29.67, longitude: -98.12))
        XCTAssertEqual(Geo.point(latLon: "(29.67, -98.12)"), GeoPoint(latitude: 29.67, longitude: -98.12))
        XCTAssertEqual(Geo.point(latLon: "  ( 29.67 ,-98.12 ) "), GeoPoint(latitude: 29.67, longitude: -98.12))
        XCTAssertEqual(Geo.point(latLon: "(46.427049, 0.888530)"), GeoPoint(latitude: 46.427049, longitude: 0.88853))
        XCTAssertEqual(Geo.point(latLon: "(0.00, 0.00)"), GeoPoint(latitude: 0, longitude: 0))
        XCTAssertEqual(Geo.point(latLon: "90, 180"), GeoPoint(latitude: 90, longitude: 180))
        XCTAssertEqual(Geo.point(latLon: "-90, -180"), GeoPoint(latitude: -90, longitude: -180))
        XCTAssertEqual(Geo.point(latLon: "10,20"), GeoPoint(latitude: 10, longitude: 20))
    }

    func testLatLonInvalid() {
        for text in ["", "()", "29.67", "(29.67)", "90.1, 0", "-90.5, 0", "0, 180.5", "0, -181",
                     "(29.67, -98.12", "29.67, -98.12)", "a, b", "1e1, 2", "nan, 0", "inf, 0",
                     "1, 2, 3", ", 1", "1, ", "29,67, -98,12"] {
            XCTAssertNil(Geo.point(latLon: text), "\"\(text)\" should be invalid")
        }
    }
}
