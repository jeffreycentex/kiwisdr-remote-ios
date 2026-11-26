import Foundation
import XCTest
@testable import KiwiKit

final class SessionLimitPolicyTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let policy = SessionLimitPolicy()

    private func connectedState(hasPassword: Bool, local: Bool = false) -> SessionLimitState {
        var state = SessionLimitState(hasPassword: hasPassword, isLocalReceiver: local)
        state.markConnected(at: start)
        return state
    }

    func testLimitWithoutPasswordFiresAtExactly45Minutes() {
        let state = connectedState(hasPassword: false)
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(45 * 60 - 1), state: state), .keepGoing)
        XCTAssertFalse(policy.shouldDisconnect(at: start.addingTimeInterval(45 * 60 - 0.001), state: state))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(45 * 60), state: state), .endSession(limit: .seconds(2700)))
        XCTAssertTrue(policy.shouldDisconnect(at: start.addingTimeInterval(45 * 60), state: state))
        XCTAssertEqual(policy.limitDeadline(for: state), start.addingTimeInterval(2700))
    }

    func testNoLimitWithPassword() {
        let state = connectedState(hasPassword: true)
        XCTAssertNil(policy.limitDeadline(for: state))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(119 * 60), state: state), .keepGoing)
    }

    func testPeriodicResetAt120Minutes() {
        let state = connectedState(hasPassword: true)
        XCTAssertEqual(policy.nextResetAt(for: state), start.addingTimeInterval(7200))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(7199), state: state), .keepGoing)
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(7200), state: state), .periodicReset(pause: .seconds(15)))
    }

    func testResetCountsFromLatestConnection() {
        var state = connectedState(hasPassword: true)
        state.markDisconnected()
        XCTAssertNil(policy.nextResetAt(for: state))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(8000), state: state), .keepGoing)

        let reconnect = start.addingTimeInterval(3600)
        state.markConnected(at: reconnect)
        XCTAssertEqual(state.firstConnectedAt, start)
        XCTAssertEqual(state.latestConnectedAt, reconnect)
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(7200), state: state), .keepGoing)
        XCTAssertEqual(policy.action(at: reconnect.addingTimeInterval(7200), state: state), .periodicReset(pause: .seconds(15)))
    }

    func testLimitCountsFromFirstConnectionThroughReconnects() {
        var state = connectedState(hasPassword: false)
        state.markDisconnected()
        state.markConnected(at: start.addingTimeInterval(1800))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(2700), state: state), .endSession(limit: .seconds(2700)))
        // Also fires while disconnected (reconnect gap).
        state.markDisconnected()
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(2700), state: state), .endSession(limit: .seconds(2700)))
    }

    func testLimitTakesPriorityOverReset() {
        let custom = SessionLimitPolicy(limitWithoutPassword: .seconds(60), resetInterval: .seconds(60))
        let state = connectedState(hasPassword: false)
        XCTAssertEqual(custom.action(at: start.addingTimeInterval(60), state: state), .endSession(limit: .seconds(60)))
    }

    func testNotStartedBeforeFirstConnection() {
        let state = SessionLimitState(hasPassword: false)
        XCTAssertNil(policy.limitDeadline(for: state))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(1e6), state: state), .keepGoing)
    }

    func testLocalExemption() {
        let state = connectedState(hasPassword: false, local: true)
        XCTAssertNil(policy.limitDeadline(for: state))
        XCTAssertNil(policy.nextResetAt(for: state))
        XCTAssertEqual(policy.action(at: start.addingTimeInterval(1e6), state: state), .keepGoing)

        var noExemption = policy
        noExemption.exemptLocalReceivers = false
        XCTAssertEqual(noExemption.action(at: start.addingTimeInterval(2700), state: state), .endSession(limit: .seconds(2700)))
    }

    func testOverridesBeatEverything() {
        var custom = policy
        custom.limitOverride = .seconds(600)
        custom.resetIntervalOverride = .seconds(300)
        let local = connectedState(hasPassword: true, local: true)
        XCTAssertEqual(custom.limitDeadline(for: local), start.addingTimeInterval(600))
        XCTAssertEqual(custom.nextResetAt(for: local), start.addingTimeInterval(300))
        XCTAssertEqual(custom.action(at: start.addingTimeInterval(300), state: local), .periodicReset(pause: .seconds(15)))
        XCTAssertEqual(custom.action(at: start.addingTimeInterval(600), state: local), .endSession(limit: .seconds(600)))

        var disabled = policy
        disabled.limitOverride = .zero
        disabled.resetIntervalOverride = .zero
        let remote = connectedState(hasPassword: false)
        XCTAssertNil(disabled.limitDeadline(for: remote))
        XCTAssertNil(disabled.nextResetAt(for: remote))
    }

    func testZeroDisablesDefaults() {
        let custom = SessionLimitPolicy(limitWithoutPassword: .zero, resetInterval: .zero)
        let state = connectedState(hasPassword: false)
        XCTAssertEqual(custom.action(at: start.addingTimeInterval(1e6), state: state), .keepGoing)
    }

    func testLocalityFromRemoteAddress() {
        XCTAssertTrue(SessionLimitPolicy.isLocalReceiver(remoteAddress: "192.168.1.20"))
        XCTAssertFalse(SessionLimitPolicy.isLocalReceiver(remoteAddress: "203.0.113.5"))
        // Unknown address: limits apply.
        XCTAssertFalse(SessionLimitPolicy.isLocalReceiver(remoteAddress: nil))
    }

    func testLocalAddresses() {
        for local in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.20",
                      "169.254.10.10", "::1", "[::1]", "fe80::1%en0", "fd12:3456::1", "fc00::",
                      "::ffff:192.168.1.1", "::ffff:c0a8:0101"] {
            XCTAssertTrue(SessionLimitPolicy.isLocalAddress(local), local)
        }
        for remote in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "2001:db8::1",
                       "::ffff:8.8.8.8", "kiwi.example.net", "localhost", "", "1.2.3", "256.1.1.1",
                       "1:2:3:4:5:6:7:8:9", "fe80::1::2"] {
            XCTAssertFalse(SessionLimitPolicy.isLocalAddress(remote), remote)
        }
    }
}
