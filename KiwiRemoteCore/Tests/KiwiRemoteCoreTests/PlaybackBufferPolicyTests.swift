import XCTest
@testable import KiwiRemoteCore

final class PlaybackBufferPolicyTests: XCTestCase {

    func testDefaults() {
        let policy = PlaybackBufferPolicy()
        XCTAssertEqual(policy.targetSeconds, 0.5)
        XCTAssertEqual(policy.maximumSeconds, 1.5)
        XCTAssertEqual(policy, PlaybackBufferPolicy(targetSeconds: 0.5, maximumSeconds: 1.5))
    }

    func testActionTable() {
        let policy = PlaybackBufferPolicy()
        let cases: [(queued: Double, playing: Bool, expected: PlaybackAction)] = [
            // Not playing: buffer until the target is reached.
            (0, false, .keepBuffering),
            (0.2, false, .keepBuffering),
            (0.49, false, .keepBuffering),
            (0.5, false, .play),
            (1.0, false, .play),
            // Playing: underrun re-primes.
            (0, true, .keepBuffering),
            // Playing: normal range.
            (0.1, true, .play),
            (0.5, true, .play),
            (1.5, true, .play),
            // Playing: too much queued.
            (2.0, true, .drop(seconds: 1.5)),
            (1.75, true, .drop(seconds: 1.25)),
        ]
        for entry in cases {
            XCTAssertEqual(
                policy.action(queuedSeconds: entry.queued, isPlaying: entry.playing),
                entry.expected,
                "queued \(entry.queued), playing \(entry.playing)"
            )
        }
    }

    func testCustomPolicy() {
        let policy = PlaybackBufferPolicy(targetSeconds: 0.25, maximumSeconds: 1)
        XCTAssertEqual(policy.action(queuedSeconds: 0.25, isPlaying: false), .play)
        XCTAssertEqual(policy.action(queuedSeconds: 1, isPlaying: true), .play)
        XCTAssertEqual(policy.action(queuedSeconds: 1.25, isPlaying: true), .drop(seconds: 1))
    }
}
