import XCTest
@testable import KiwiRemoteCore

final class SMeterTests: XCTestCase {

    func testLabels() {
        XCTAssertEqual(SMeter.label(dBm: -127), "S0")
        XCTAssertEqual(SMeter.label(dBm: -150), "S0")
        XCTAssertEqual(SMeter.label(dBm: -121), "S1")
        XCTAssertEqual(SMeter.label(dBm: -79), "S8")
        XCTAssertEqual(SMeter.label(dBm: -73), "S9")
        XCTAssertEqual(SMeter.label(dBm: -72.6), "S9", "+0.4 rounds to 0")
        XCTAssertEqual(SMeter.label(dBm: -72.4), "S9+1")
        XCTAssertEqual(SMeter.label(dBm: -53), "S9+20")
        XCTAssertEqual(SMeter.label(dBm: -13), "S9+60")
    }

    func testLabelNonFinite() {
        XCTAssertEqual(SMeter.label(dBm: .nan), "S0")
        XCTAssertEqual(SMeter.label(dBm: -.infinity), "S0")
        XCTAssertTrue(SMeter.label(dBm: .infinity).hasPrefix("S9+"))
    }

    func testFraction() {
        XCTAssertEqual(SMeter.fraction(dBm: -127), 0, accuracy: 1e-12)
        XCTAssertEqual(SMeter.fraction(dBm: -13), 1, accuracy: 1e-12)
        XCTAssertEqual(SMeter.fraction(dBm: -70), 0.5, accuracy: 1e-12)
        XCTAssertEqual(SMeter.fraction(dBm: -200), 0)
        XCTAssertEqual(SMeter.fraction(dBm: 0), 1)
        XCTAssertEqual(SMeter.fraction(dBm: .nan), 0)
        XCTAssertEqual(SMeter.fraction(dBm: .infinity), 1)
        XCTAssertEqual(SMeter.fraction(dBm: -.infinity), 0)
    }

    func testThrottle() {
        var throttle = MeterThrottle()
        let start = ContinuousClock.now
        XCTAssertTrue(throttle.shouldPublish(at: start), "first value publishes")
        XCTAssertFalse(throttle.shouldPublish(at: start))
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(50))))
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(99))))
        XCTAssertTrue(throttle.shouldPublish(at: start.advanced(by: .milliseconds(100))))
        // The interval counts from the last published value (100 ms), not the last call.
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(150))))
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(199))))
        XCTAssertTrue(throttle.shouldPublish(at: start.advanced(by: .milliseconds(250))))
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(349))))
        XCTAssertTrue(throttle.shouldPublish(at: start.advanced(by: .milliseconds(350))))
    }

    func testThrottleCustomInterval() {
        var throttle = MeterThrottle(interval: .seconds(1))
        let start = ContinuousClock.now
        XCTAssertTrue(throttle.shouldPublish(at: start))
        XCTAssertFalse(throttle.shouldPublish(at: start.advanced(by: .milliseconds(999))))
        XCTAssertTrue(throttle.shouldPublish(at: start.advanced(by: .seconds(1))))
    }
}
