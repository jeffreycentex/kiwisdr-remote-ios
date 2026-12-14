import Foundation
import XCTest
@testable import KiwiKit

final class WaterfallSessionTests: XCTestCase {

    private static let start = Date(timeIntervalSince1970: 1_795_700_000.25)

    private struct Harness {
        let session: WaterfallSession
        let clock: ManualClock
        let transports: TransportRecorder
        let events: StreamRecorder<WaterfallEvent>
        let frames: StreamRecorder<WaterfallFrame>
        let collectors: [Task<Void, Never>]

        func stop() {
            for collector in collectors {
                collector.cancel()
            }
        }
    }

    private func makeHarness(
        server: KiwiServer = KiwiServer(host: "kiwi.example.net"),
        password: String? = nil,
        timestamp: UInt32? = nil,
        zoom: Int = 0,
        centerKHz: Double = 15_000,
        speed: Int = 1,
        compression: Bool = true
    ) -> Harness {
        let clock = ManualClock(start: Self.start)
        let transports = TransportRecorder()
        let session = WaterfallSession(
            server: server,
            password: password,
            timestamp: timestamp,
            zoom: zoom,
            centerKHz: centerKHz,
            speed: speed,
            compression: compression,
            transportFactory: { transports.make($0) },
            clock: clock
        )
        let events = StreamRecorder<WaterfallEvent>()
        let frames = StreamRecorder<WaterfallFrame>()
        let collectors = [events.collect(session.events), frames.collect(session.frames)]
        return Harness(
            session: session,
            clock: clock,
            transports: transports,
            events: events,
            frames: frames,
            collectors: collectors
        )
    }

    private func connectFirst(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) async throws -> FakeTransport {
        await harness.session.connect()
        await waitUntil("first transport sends auth", file: file, line: line) {
            harness.transports.transports.first?.sent.count == 1
        }
        return try XCTUnwrap(harness.transports.transports.first, file: file, line: line)
    }

    /// What a v1.902 Kiwi sends on W/F before `wf_setup` (§14.8 capture),
    /// including SND keys that must not be answered.
    private static let preamble: [Data] = [
        msg("is_multi_core"),
        msg("rx_chans=8 badp=0 version_maj=1 version_min=902"),
        msg("freq_offset=0.000 center_freq=15000000 bandwidth=30000000 kiwi_up=1 rx_chan=4"),
        msg("wf_fft_size=1024 wf_fps=23 wf_fps_max=23 zoom_max=14 zoom_cap=11"),
        msg("rx_chans=8 wf_chans=3 wf_chans_real=3 wf_share=1 wf_cal=-13"),
        msg("audio_rate=12000 sample_rate=12000.000"),
    ]

    private static let expectedInfo = WaterfallServerInfo(
        fullSpanKHz: 30_000,
        maxZoom: 11,
        calibrationDB: -13,
        channel: 4,
        waterfallChannels: 3,
        maxFPS: 23,
        frequencyOffsetKHz: 0,
        framesPerSecond: 23,
        versionMajor: 1,
        versionMinor: 902
    )

    private static let defaultBurst: [String] = [
        "SET zoom=0 cf=15000.000000",
        "SET maxdb=-10 mindb=-110",
        "SET wf_speed=1",
        "SET interp=13",
        "SET wf_comp=1",
        "SET keepalive",
    ]

    /// Connects, sends the preamble and `wf_setup`, waits for `.ready`.
    private func connectReady(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) async throws -> FakeTransport {
        let transport = try await connectFirst(harness, file: file, line: line)
        for message in Self.preamble {
            transport.push(message)
        }
        transport.push(msg("wf_setup"))
        await waitUntil("ready", file: file, line: line) {
            harness.events.items.contains { if case .ready = $0 { return true } else { return false } }
        }
        return transport
    }

    private func keepalives(_ transport: FakeTransport) -> Int {
        transport.sent.filter { $0 == "SET keepalive" }.count
    }

    // MARK: - Connection sequence

    func testAuthFirstNothingUntilSetupThenBurst() async throws {
        let harness = makeHarness(timestamp: 1_795_722_720)
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        XCTAssertEqual(transport.url?.absoluteString, "ws://kiwi.example.net:8073/1795722720/W/F")

        for message in Self.preamble {
            transport.push(message)
        }
        await settle()
        // No SND answers (AR OK etc.) and no setup before wf_setup.
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="])
        XCTAssertEqual(harness.events.items, [.connecting])

        transport.push(msg("wf_setup"))
        await waitUntil("ready") { harness.events.items.count == 2 }
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="] + Self.defaultBurst)
        XCTAssertEqual(harness.events.items, [.connecting, .ready(Self.expectedInfo)])
        let info = await harness.session.info
        XCTAssertEqual(info, Self.expectedInfo)
        let ready = await harness.session.isReady
        XCTAssertTrue(ready)

        // A repeated wf_setup does not resend the burst.
        transport.push(msg("wf_setup"))
        await settle()
        XCTAssertEqual(transport.sent.count, 7)
        await harness.session.disconnect()
    }

    func testOldVersionUsesStartForm() async throws {
        let harness = makeHarness(zoom: 10, centerKHz: 10_000, speed: 4, compression: false)
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("badp=0 version_maj=1 version_min=300 bandwidth=30000000"))
        transport.push(msg("wf_setup"))
        await waitUntil("burst") { transport.sent.count == 7 }
        XCTAssertEqual(transport.sent, [
            "SET auth t=kiwi p=",
            "SET zoom=10 start=5584213.000000",
            "SET maxdb=-10 mindb=-110",
            "SET wf_speed=4",
            "SET interp=13",
            "SET wf_comp=0",
            "SET keepalive",
        ])
        await harness.session.disconnect()
    }

    func testUnknownVersionUsesStartForm() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("wf_setup"))
        await waitUntil("burst") { transport.sent.count == 7 }
        XCTAssertEqual(transport.sent[1], "SET zoom=0 start=0.000000")
        await harness.session.disconnect()
    }

    func testURLTimestampFromClockWhenNotGiven() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        XCTAssertEqual(transport.url?.absoluteString, "ws://kiwi.example.net:8073/1795700000/W/F")
        await harness.session.disconnect()
    }

    // MARK: - Server echoes

    func testEchoProducesViewChanged() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        transport.push(msg("zoom=10"))
        transport.push(msg("start=5584213"))
        transport.push(msg("wf_fps=1 request_dx_update"))
        transport.push(msg("zoom=3 start=0"))
        await waitUntil("two view changes") {
            harness.events.items.filter { if case .viewChanged = $0 { return true } else { return false } }.count == 2
        }
        let views: [(Int, Double)] = harness.events.items.compactMap {
            if case .viewChanged(let zoom, let startKHz) = $0 { return (zoom, startKHz) }
            return nil
        }
        XCTAssertEqual(views[0].0, 10)
        XCTAssertEqual(views[0].1, 9_985.350966, accuracy: 1e-6)
        XCTAssertEqual(views[1].0, 3)
        XCTAssertEqual(views[1].1, 0)
        let info = await harness.session.info
        XCTAssertEqual(info.framesPerSecond, 1)
        await harness.session.disconnect()
    }

    // MARK: - Errors

    func testBadPasswordFails() async throws {
        let harness = makeHarness(password: "secret")
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("badp=1"))
        await waitUntil("closed") { harness.events.items.last == .closed }
        await settle()

        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p=secret"])
        XCTAssertTrue(transport.isClosed)
        XCTAssertEqual(harness.events.items, [
            .connecting,
            .failed(KiwiError.badPassword(code: 1).description),
            .closed,
        ])
        XCTAssertEqual(harness.transports.transports.count, 1)
        let error = await harness.session.lastError
        XCTAssertEqual(error, .badPassword(code: 1))
    }

    func testTooBusyFailsWithoutRetry() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("too_busy=3"))
        await waitUntil("closed") { harness.events.items.last == .closed }
        XCTAssertEqual(harness.events.items, [.connecting, .failed(KiwiError.tooBusy.description), .closed])
        harness.clock.advance(by: .seconds(30))
        await settle()
        XCTAssertEqual(harness.transports.transports.count, 1)
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="])

        // The app can connect again.
        await harness.session.connect()
        await waitUntil("second attempt") { harness.transports.transports.count == 2 }
        await harness.session.disconnect()
    }

    func testTransportFailureReportsFailed() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        transport.fail(with: KiwiTransportError.closed(code: 1006, reason: nil))
        await waitUntil("closed") { harness.events.items.last == .closed }
        let failure = KiwiError.transport(KiwiTransportError.closed(code: 1006, reason: nil).description).description
        XCTAssertEqual(Array(harness.events.items.suffix(2)), [.failed(failure), .closed])
    }

    func testMessageRedirectIsFollowed() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("redirect=http%3A%2F%2Fother.example%3A8074%2F"))
        await waitUntil("redirect pending") {
            first.isClosed && harness.clock.pendingSleeps == [.seconds(1)]
        }
        harness.clock.advance(by: .seconds(1))
        await waitUntil("second attempt sends auth") {
            harness.transports.transports.count == 2 && harness.transports.transports[1].sent.count == 1
        }
        let second = harness.transports.transports[1]
        XCTAssertEqual(second.url?.absoluteString, "ws://other.example:8074/1795700001/W/F")
        XCTAssertEqual(harness.events.items, [.connecting, .connecting])
        await harness.session.disconnect()
        await waitUntil("closed") { harness.events.items.last == .closed }
    }

    // MARK: - Live changes

    func testSetViewCoalescing() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        XCTAssertEqual(transport.sent.count, 7)

        // Within 250 ms of the burst's view command: coalesced, last wins.
        await harness.session.setView(zoom: 5, centerKHz: 7_100)
        await harness.session.setView(zoom: 8, centerKHz: 7_000)
        await harness.session.setView(zoom: 20, centerKHz: 10_000)
        await settle()
        XCTAssertEqual(transport.sent.count, 7)
        let zoom = await harness.session.zoom
        XCTAssertEqual(zoom, 11) // clamped to min(zoom_max, zoom_cap)

        await waitUntil("flush pending") { harness.clock.pendingSleeps.contains { $0 < .seconds(1) } }
        harness.clock.advance(by: .milliseconds(250))
        await waitUntil("view sent") { transport.sent.count == 8 }
        XCTAssertEqual(transport.sent.last, "SET zoom=11 cf=10000.000000")
        await settle()
        XCTAssertEqual(transport.sent.filter { $0.hasPrefix("SET zoom=") }.count, 2)

        // Long after the last one: sent at once.
        harness.clock.advance(by: .seconds(1))
        await waitUntil("ticker keepalive") { self.keepalives(transport) == 2 }
        await settle() // let the ticker's drain finish
        await harness.session.setView(zoom: 5, centerKHz: 7_100)
        XCTAssertEqual(transport.sent.last, "SET zoom=5 cf=7100.000000")
        await harness.session.disconnect()
    }

    func testSetViewBeforeConnectIsUsedInBurst() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        await harness.session.setView(zoom: 5, centerKHz: 7_100)
        await harness.session.setSpeed(2)
        await harness.session.setCompression(false)
        let transport = try await connectFirst(harness)
        transport.push(msg("version_maj=1 version_min=902"))
        transport.push(msg("wf_setup"))
        await waitUntil("burst") { transport.sent.count == 7 }
        XCTAssertEqual(Array(transport.sent.dropFirst()), [
            "SET zoom=5 cf=7100.000000",
            "SET maxdb=-10 mindb=-110",
            "SET wf_speed=2",
            "SET interp=13",
            "SET wf_comp=0",
            "SET keepalive",
        ])
        await harness.session.disconnect()
    }

    func testSpeedAndCompressionLive() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        await harness.session.setSpeed(9)
        XCTAssertEqual(transport.sent.last, "SET wf_speed=4")
        await harness.session.setSpeed(0)
        XCTAssertEqual(transport.sent.last, "SET wf_speed=1")
        await harness.session.setCompression(false)
        XCTAssertEqual(transport.sent.last, "SET wf_comp=0")
        await harness.session.setCompression(true)
        XCTAssertEqual(transport.sent.last, "SET wf_comp=1")
        await harness.session.disconnect()
    }

    // MARK: - Keepalive and timeout

    func testKeepaliveEverySecond() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)

        // Not before wf_setup.
        await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
        harness.clock.advance(by: .seconds(1))
        await waitUntil("ticker waiting again") { harness.clock.pendingSleeps.contains(.seconds(1)) }
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="])

        transport.push(msg("version_maj=1 version_min=902"))
        transport.push(msg("wf_setup"))
        await waitUntil("burst") { transport.sent.count == 7 }
        XCTAssertEqual(keepalives(transport), 1)

        for expected in 2...4 {
            await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
            harness.clock.advance(by: .seconds(1))
            await waitUntil("keepalive \(expected)") { self.keepalives(transport) == expected }
        }
        await settle()
        XCTAssertEqual(keepalives(transport), 4)
        XCTAssertFalse(transport.isClosed)
        await harness.session.disconnect()
    }

    func testReceiveTimeoutAfterTenSeconds() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        for _ in 0..<10 {
            await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
            harness.clock.advance(by: .seconds(1))
        }
        await waitUntil("closed") { harness.events.items.last == .closed }
        XCTAssertTrue(transport.isClosed)
        XCTAssertEqual(Array(harness.events.items.suffix(2)), [.failed(KiwiError.timeout.description), .closed])
        let error = await harness.session.lastError
        XCTAssertEqual(error, .timeout)
    }

    // MARK: - Frames

    func testFramesDelivered() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectReady(harness)
        let compressed = WaterfallCapturedFrames.data(WaterfallCapturedFrames.z10CompressedHex)
        let raw = WaterfallCapturedFrames.data(WaterfallCapturedFrames.z0UncompressedHex)
        transport.push(compressed)
        transport.push(Data([0x57, 0x2F, 0x46, 0x20, 0x00])) // too short: skipped
        transport.push(snd(flags: 0x10, sequence: 1, rawSMeter: 0, payload: [0x00])) // not W/F: ignored
        transport.push(raw)
        await waitUntil("two frames") { harness.frames.items.count == 2 }
        await settle()
        XCTAssertEqual(harness.frames.items, [
            try WaterfallFrame(parsing: compressed),
            try WaterfallFrame(parsing: raw),
        ])
        XCTAssertEqual(harness.frames.items.map(\.sequence), [155, 47])
        XCTAssertEqual(harness.frames.items.map(\.values.count), [1024, 1024])
        XCTAssertEqual(transport.sent.count, 7) // frames trigger no commands
        await harness.session.disconnect()
    }

    // MARK: - Lifecycle

    func testDisconnectEmitsClosedAndCanReconnect() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectReady(harness)
        await harness.session.disconnect()
        XCTAssertTrue(first.isClosed)
        await waitUntil("closed") { harness.events.items.last == .closed }
        let ready = await harness.session.isReady
        XCTAssertFalse(ready)

        await harness.session.connect()
        await waitUntil("second attempt") { harness.transports.transports.count == 2 }
        XCTAssertEqual(harness.events.items.last, .connecting)
        await harness.session.disconnect()
        await waitUntil("closed again") {
            harness.events.items.filter { $0 == .closed }.count == 2
        }
    }
}
