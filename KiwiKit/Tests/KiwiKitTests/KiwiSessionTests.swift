import Foundation
import XCTest
@testable import KiwiKit

final class KiwiSessionTests: XCTestCase {

    private static let start = Date(timeIntervalSince1970: 1_795_700_000.25)

    private struct Harness {
        let session: KiwiSession
        let clock: ManualClock
        let transports: TransportRecorder
        let events: StreamRecorder<KiwiEvent>
        let audio: StreamRecorder<KiwiAudioBlock>
        let collectors: [Task<Void, Never>]

        func stop() {
            for collector in collectors {
                collector.cancel()
            }
        }
    }

    private func makeHarness(
        server: KiwiServer = KiwiServer(host: "kiwi.example.net"),
        configuration: KiwiSessionConfiguration = KiwiSessionConfiguration(),
        transports: TransportRecorder = TransportRecorder()
    ) -> Harness {
        let clock = ManualClock(start: Self.start)
        let session = KiwiSession(
            server: server,
            configuration: configuration,
            transportFactory: { transports.make($0) },
            clock: clock
        )
        let events = StreamRecorder<KiwiEvent>()
        let audio = StreamRecorder<KiwiAudioBlock>()
        let collectors = [events.collect(session.events), audio.collect(session.audio)]
        return Harness(
            session: session,
            clock: clock,
            transports: transports,
            events: events,
            audio: audio,
            collectors: collectors
        )
    }

    /// Connects and waits until the first transport has sent its auth.
    private func connectFirst(_ harness: Harness, file: StaticString = #filePath, line: UInt = #line) async throws -> FakeTransport {
        await harness.session.connect()
        await waitUntil("first transport sends auth", file: file, line: line) {
            harness.transports.transports.first?.sent.count == 1
        }
        return try XCTUnwrap(harness.transports.transports.first, file: file, line: line)
    }

    /// Waits until transport number `index` (0-based) exists and has sent
    /// its auth.
    private func waitForAttempt(_ harness: Harness, _ index: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> FakeTransport {
        await waitUntil("attempt \(index + 1) sends auth", file: file, line: line) {
            let all = harness.transports.transports
            return all.count > index && all[index].sent.count >= 1
        }
        return try XCTUnwrap(harness.transports.transports.dropFirst(index).first, file: file, line: line)
    }

    private func waitForLastEvent(_ harness: Harness, _ event: KiwiEvent, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("last event \(event)", file: file, line: line) {
            harness.events.items.last == event
        }
    }

    private static let setupBurst: [String] = [
        "SET squelch=0 max=0",
        "SET genattn=0",
        "SET gen=0 mix=-1",
        "SET ident_user=kiwiremote",
        "SET mod=usb low_cut=200 high_cut=3000 freq=7074.000",
        "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50",
    ]

    // MARK: - Connection sequence

    /// The order seen on real v1.902 servers (spec §13): sample_rate arrives
    /// before audio_rate, so the setup burst goes out before `SET AR OK`.
    /// The first SND frame has the extra first-frame bits (0x15) and must be
    /// decoded so the ADPCM state carries into frame 2.
    func testSampleRateBeforeAudioRate() async throws {
        let harness = makeHarness(server: KiwiServer(host: "kiwi.example.net", identityName: "iOS Test"))
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        XCTAssertEqual(transport.url?.absoluteString, "ws://kiwi.example.net:8073/1795700000/SND")

        transport.push(msg("is_multi_core"))
        transport.push(msg("badp=0"))
        transport.push(msg("sample_rate=11998.987141"))
        transport.push(msg("is_local=4,1,0 cfg_loaded"))
        transport.push(msg("audio_rate=12000"))
        transport.push(snd(flags: 0x15, sequence: 1, rawSMeter: 470, payload: [0x77, 0x77]))
        transport.push(snd(flags: 0x10, sequence: 2, rawSMeter: 0x0154, payload: [0x08]))

        await waitUntil("two audio blocks") { harness.audio.items.count == 2 }
        await settle()

        XCTAssertEqual(transport.sent, [
            "SET auth t=kiwi p=",
            "SET squelch=0 max=0",
            "SET genattn=0",
            "SET gen=0 mix=-1",
            "SET ident_user=iOS%20Test",
            "SET mod=usb low_cut=200 high_cut=3000 freq=7074.000",
            "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50",
            "SET keepalive",
            "SET AR OK in=12000 out=44100",
        ])

        XCTAssertEqual(harness.events.items, [
            .stateChanged(.connecting),
            .stateChanged(.authenticating),
            .stateChanged(.streaming),
            .serverMessage(key: "is_local", value: "4,1,0"),
        ])
        XCTAssertEqual(harness.audio.items, [
            KiwiAudioBlock(
                samples: PCM.floats(from: [11, 41, 104, 240] as [Int16]),
                sampleRate: 11_998.987141,
                sequence: 1,
                rssiDBm: -80
            ),
            KiwiAudioBlock(
                samples: PCM.floats(from: [221, 238] as [Int16]),
                sampleRate: 11_998.987141,
                sequence: 2,
                rssiDBm: -93
            ),
        ])
        let address = await harness.session.remoteAddress
        XCTAssertEqual(address, "192.0.2.10")

        await harness.session.disconnect()
        XCTAssertTrue(transport.isClosed)
        await waitForLastEvent(harness, .stateChanged(.disconnected(reason: .userRequested)))
        let state = await harness.session.state
        XCTAssertEqual(state, .disconnected(reason: .userRequested))
        XCTAssertEqual(harness.transports.transports.count, 1)
    }

    /// The spec's order (§2.1): audio_rate, then sample_rate. Audio that
    /// arrives before sample_rate uses the nominal rate.
    func testAudioRateBeforeSampleRate() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)

        transport.push(msg("audio_rate=12000"))
        transport.push(snd(flags: 0x05, sequence: 1, rawSMeter: 470, payload: [0x00, 0x00, 0x1F, 0x40]))
        transport.push(msg("sample_rate=12001.135"))
        transport.push(snd(flags: 0x00, sequence: 2, rawSMeter: 470, payload: [0xE0, 0xC0, 0x7F, 0xFF]))

        await waitUntil("two audio blocks") { harness.audio.items.count == 2 }
        await settle()

        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p=", "SET AR OK in=12000 out=44100"] + Self.setupBurst + ["SET keepalive"])
        let blocks = harness.audio.items
        XCTAssertEqual(blocks.map(\.sampleRate), [12_000, 12_001.135])
        XCTAssertEqual(blocks[0].samples, PCM.floats(from: [0, 8000] as [Int16]))
        XCTAssertEqual(blocks[1].samples, PCM.floats(from: [-8000, 32_767] as [Int16]))
        await harness.session.disconnect()
    }

    /// A compressed frame before any rate is known yields no block but is
    /// still decoded, so the next frame continues from its state.
    func testAudioBeforeAnyRateIsDecodedButNotEmitted() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(snd(flags: 0x15, sequence: 1, rawSMeter: 470, payload: [0x77, 0x77]))
        transport.push(msg("sample_rate=12000"))
        transport.push(snd(flags: 0x10, sequence: 2, rawSMeter: 470, payload: [0x08]))
        await waitUntil("one audio block") { harness.audio.items.count == 1 }
        await settle()
        XCTAssertEqual(harness.audio.items.count, 1)
        XCTAssertEqual(harness.audio.items.first?.sequence, 2)
        XCTAssertEqual(harness.audio.items.first?.samples, PCM.floats(from: [221, 238] as [Int16]))
        await harness.session.disconnect()
    }

    /// A stereo frame in the middle of a compressed stream is skipped and
    /// leaves the decoder state alone.
    func testStereoFrameMidSessionIsSkipped() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000"))
        transport.push(snd(flags: 0x10, sequence: 1, rawSMeter: 470, payload: [0x77, 0x77]))
        var stereo: [UInt8] = [UInt8](repeating: 0, count: 10) // GPS header
        stereo += [0x77, 0x77, 0x77, 0x77]
        transport.push(snd(flags: 0x18, sequence: 2, rawSMeter: 470, payload: stereo))
        transport.push(snd(flags: 0x10, sequence: 3, rawSMeter: 470, payload: [0x08]))
        await waitUntil("two audio blocks") { harness.audio.items.count == 2 }
        await settle()
        XCTAssertEqual(harness.audio.items.map(\.sequence), [1, 3])
        XCTAssertEqual(harness.audio.items[1].samples, PCM.floats(from: [221, 238] as [Int16]))
        await harness.session.disconnect()
    }

    /// Spec §13: any key may repeat. A repeated sample_rate never re-sends
    /// the setup burst (but a changed value is reported and used); a
    /// repeated audio_rate is answered again; repeated config blobs are
    /// ignored.
    func testRepeatedKeys() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        let blob = "load_cfg=" + String(repeating: "%7B%22x%22%3A1%7D", count: 2000)
        transport.push(msg("sample_rate=12000"))
        transport.push(msg(blob))
        transport.push(msg("audio_rate=12000 cfg_loaded"))
        transport.push(msg(blob + " cfg_loaded"))
        transport.push(msg("sample_rate=12000"))
        transport.push(msg("audio_rate=12000"))
        transport.push(msg("sample_rate=12001.5"))
        transport.push(snd(flags: 0x10, sequence: 1, rawSMeter: 470, payload: [0x00]))
        await waitUntil("audio block") { harness.audio.items.count == 1 }
        await settle()

        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="] + Self.setupBurst + [
            "SET keepalive",
            "SET AR OK in=12000 out=44100",
            "SET AR OK in=12000 out=44100",
        ])
        XCTAssertEqual(harness.events.items.filter { $0 == .stateChanged(.streaming) }.count, 1)
        XCTAssertEqual(
            harness.events.items.filter { if case .serverMessage = $0 { return true } else { return false } },
            [.serverMessage(key: "sample_rate", value: "12001.5")]
        )
        XCTAssertEqual(harness.audio.items.first?.sampleRate, 12_001.5)
        await harness.session.disconnect()
    }

    /// Settings made before connecting go out in the setup burst in the
    /// spec's order; changes while streaming go out at once.
    func testStoredSettingsAndLiveChanges() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let session = harness.session
        try await session.tune(frequencyKHz: 14_070.5, mode: .usb, passband: Passband(mode: .usb, bandwidthHz: 2400))
        try await session.setNoiseBlanker(enabled: true, gateMicroseconds: 200, threshold: 60)
        await session.setNoiseReduction(true)
        await session.setCompression(false)

        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000.000"))
        transport.push(msg("freq_offset=0.000 bandwidth=30000000 audio_rate=12000"))
        await waitUntil("burst sent") { transport.sent.count == 23 }
        await settle()

        XCTAssertEqual(transport.sent, [
            "SET auth t=kiwi p=",
            "SET squelch=0 max=0",
            "SET genattn=0",
            "SET gen=0 mix=-1",
            "SET ident_user=kiwiremote",
            "SET mod=usb low_cut=200 high_cut=2600 freq=14070.500",
            "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50",
            "SET nb algo=1",
            "SET nb type=0 param=0 pval=200",
            "SET nb type=0 param=1 pval=60",
            "SET nb type=0 en=1",
            "SET nb type=2 param=0 pval=1",
            "SET nb type=2 param=1 pval=1",
            "SET nb type=2 en=0",
            "SET nr algo=1",
            "SET nr type=0 param=0 pval=64",
            "SET nr type=0 param=1 pval=16",
            "SET nr type=0 param=2 pval=8e-05",
            "SET nr type=0 param=3 pval=0.125",
            "SET nr type=0 en=1",
            "SET compression=0",
            "SET keepalive",
            "SET AR OK in=12000 out=44100",
        ])

        // Live changes.
        await session.setAutoNotch(true)
        try await session.setNoiseBlanker(enabled: false, gateMicroseconds: 200, threshold: 60)
        try await session.tune(frequencyKHz: 7074, mode: .lsb)
        try await session.tune(frequencyKHz: 7074.01, mode: .lsb)
        await session.setNoiseReduction(true) // unchanged: nothing sent
        await waitUntil("live changes sent") { transport.sent.count == 31 }
        await settle()

        XCTAssertEqual(Array(transport.sent.dropFirst(23)), [
            "SET nr type=1 param=0 pval=64",
            "SET nr type=1 param=1 pval=16",
            "SET nr type=1 param=2 pval=8e-05",
            "SET nr type=1 param=3 pval=0.125",
            "SET nr type=1 en=1",
            "SET nb type=0 en=0",
            "SET mod=lsb low_cut=-3000 high_cut=-200 freq=7074.000",
            "SET mod=lsb low_cut=-3000 high_cut=-200 freq=7074.010",
        ])

        // Out of the receiver's known range while streaming: rejected.
        do {
            try await session.tune(frequencyKHz: 31_000, mode: .lsb)
            XCTFail("expected invalidParameter")
        } catch let error as KiwiError {
            guard case .invalidParameter = error else { return XCTFail("wrong error \(error)") }
        }
        do {
            try await session.setNoiseBlanker(enabled: true, gateMicroseconds: 50, threshold: 50)
            XCTFail("expected invalidParameter")
        } catch let error as KiwiError {
            guard case .invalidParameter = error else { return XCTFail("wrong error \(error)") }
        }
        do {
            try await session.tune(frequencyKHz: 0, mode: .lsb)
            XCTFail("expected invalidParameter")
        } catch let error as KiwiError {
            guard case .invalidParameter = error else { return XCTFail("wrong error \(error)") }
        }
        await settle()
        XCTAssertEqual(transport.sent.count, 31)
        let frequency = await session.frequencyHz
        XCTAssertEqual(frequency, 7_074_010)
        await session.disconnect()
    }

    // MARK: - Frequency limits

    /// Real order: the burst is built with default limits, then
    /// `freq_offset` / `bandwidth` arrive. The frequency is re-clamped and
    /// one more `SET mod` is sent; the requested frequency is kept.
    func testLimitsAfterSampleRateReclampAndResend() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000"))
        await waitUntil("burst sent") { transport.sent.count == 8 }
        XCTAssertEqual(transport.sent[5], "SET mod=usb low_cut=200 high_cut=3000 freq=7074.000")

        transport.push(msg("freq_offset=116000.000 bandwidth=30000000 audio_rate=12000"))
        await waitUntil("re-sent mod and AR OK") { transport.sent.count == 10 }
        await settle()
        XCTAssertEqual(Array(transport.sent.suffix(2)), [
            "SET mod=usb low_cut=200 high_cut=3000 freq=0.000",
            "SET AR OK in=12000 out=44100",
        ])
        let clampEvents = harness.events.items.filter { if case .frequencyClamped = $0 { return true } else { return false } }
        XCTAssertEqual(clampEvents, [.frequencyClamped(requestedHz: 7_074_000, tunedHz: 116_000_000)])
        let requested = await harness.session.frequencyHz
        let tuned = await harness.session.tunedFrequencyHz
        XCTAssertEqual(requested, 7_074_000)
        XCTAssertEqual(tuned, 116_000_000)

        try await harness.session.tune(frequencyKHz: 116_007.074, mode: .usb)
        await waitUntil("live tune sent") { transport.sent.count == 11 }
        XCTAssertEqual(transport.sent.last, "SET mod=usb low_cut=200 high_cut=3000 freq=7.074")
        await harness.session.disconnect()
    }

    /// A transverter frequency above 32 MHz is accepted before connecting.
    /// The burst clamps it to the default 30 MHz (no clamp event: the limits
    /// are not known yet); once the offset arrives the real frequency is
    /// sent.
    func testTransverterFrequencyBeforeLimitsAreKnown() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        try await harness.session.tune(frequencyKHz: 116_007.074, mode: .usb)
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000"))
        await waitUntil("burst sent") { transport.sent.count == 8 }
        XCTAssertEqual(transport.sent[5], "SET mod=usb low_cut=200 high_cut=3000 freq=30000.000")

        transport.push(msg("freq_offset=116000.000"))
        transport.push(msg("bandwidth=30000000"))
        await waitUntil("re-sent mod") { transport.sent.count == 9 }
        await settle()
        XCTAssertEqual(transport.sent.count, 9) // bandwidth changed nothing
        XCTAssertEqual(transport.sent.last, "SET mod=usb low_cut=200 high_cut=3000 freq=7.074")
        XCTAssertFalse(harness.events.items.contains { if case .frequencyClamped = $0 { return true } else { return false } })
        await harness.session.disconnect()
    }

    /// When the limits come in the same message as sample_rate, the burst's
    /// pending `SET mod` is replaced in place: one `SET mod`, in order.
    func testPendingModInBurstIsReplacedInPlace() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        try await harness.session.tune(frequencyKHz: 116_007.074, mode: .usb)
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000 freq_offset=116000.000 bandwidth=30000000"))
        await waitUntil("burst sent") { transport.sent.count == 8 }
        await settle()
        XCTAssertEqual(transport.sent, [
            "SET auth t=kiwi p=",
            "SET squelch=0 max=0",
            "SET genattn=0",
            "SET gen=0 mix=-1",
            "SET ident_user=kiwiremote",
            "SET mod=usb low_cut=200 high_cut=3000 freq=7.074",
            "SET agc=1 hang=0 thresh=-100 slope=6 decay=1000 manGain=50",
            "SET keepalive",
        ])
        await harness.session.disconnect()
    }

    /// Spec order variant: limits before sample_rate are used by the burst.
    func testLimitsBeforeSampleRateClampInBurst() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("freq_offset=116000.000 bandwidth=30000000 sample_rate=12000"))
        await waitUntil("burst sent") { transport.sent.count == 8 }
        await settle()
        XCTAssertEqual(transport.sent.count, 8)
        XCTAssertEqual(transport.sent[5], "SET mod=usb low_cut=200 high_cut=3000 freq=0.000")
        XCTAssertTrue(harness.events.items.contains(.frequencyClamped(requestedHz: 7_074_000, tunedHz: 116_000_000)))
        await harness.session.disconnect()
    }

    // MARK: - Errors and retries

    func testBadPasswordIsFatal() async throws {
        let harness = makeHarness(server: KiwiServer(host: "kiwi.example.net", password: "secret"))
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("badp=1"))

        let failed = KiwiEvent.stateChanged(.disconnected(reason: .failed(.badPassword(code: 1))))
        await waitForLastEvent(harness, failed)
        await settle()

        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p=secret"])
        XCTAssertTrue(transport.isClosed)
        XCTAssertEqual(harness.transports.transports.count, 1)
        XCTAssertEqual(Array(harness.events.items.suffix(2)), [.error(.badPassword(code: 1)), failed])
        XCTAssertFalse(harness.clock.pendingSleeps.contains(.seconds(5)))
        XCTAssertFalse(harness.clock.pendingSleeps.contains(.seconds(15)))
        let state = await harness.session.state
        XCTAssertEqual(state, .disconnected(reason: .failed(.badPassword(code: 1))))
    }

    func testBadp2AndUnknownBadpRetryAfter5Seconds() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("badp=2"))
        await waitUntil("retry 1 scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
                && harness.clock.pendingSleeps.contains(.seconds(5))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.badPassword(code: 2))))
        harness.clock.advance(by: .seconds(5))

        let second = try await waitForAttempt(harness, 1)
        second.push(msg("badp=99"))
        await waitUntil("retry 2 scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 2, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.badPassword(code: 99))))
        await harness.session.disconnect()
    }

    func testIPLimitStopsBeforeAnySetupCommand() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("audio_rate=12000"))
        transport.push(msg("ip_limit=1440,127.0.0.1 sample_rate=12000"))

        let failed = KiwiEvent.stateChanged(.disconnected(reason: .failed(.ipLimit("1440,127.0.0.1"))))
        await waitForLastEvent(harness, failed)
        await settle()
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p=", "SET AR OK in=12000 out=44100"])
        XCTAssertFalse(harness.events.items.contains(.stateChanged(.streaming)))
        XCTAssertEqual(harness.transports.transports.count, 1)
    }

    func testMalformedSampleRateRetries() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=abc"))
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.protocolViolation("Bad sample_rate value \"abc\""))))
        XCTAssertEqual(transport.sent, ["SET auth t=kiwi p="])
        await harness.session.disconnect()
    }

    func testTooBusyRetriesAfter15Seconds() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("too_busy=4"))

        let reconnecting = KiwiEvent.stateChanged(.reconnecting(attempt: 1, after: .seconds(15)))
        await waitUntil("busy retry scheduled") {
            harness.events.items.contains(reconnecting) && harness.clock.pendingSleeps.contains(.seconds(15))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.tooBusy)))
        XCTAssertTrue(first.isClosed)
        XCTAssertEqual(first.sent, ["SET auth t=kiwi p="])
        XCTAssertEqual(harness.transports.transports.count, 1)

        // Not yet: 14 s is not enough.
        harness.clock.advance(by: .seconds(14))
        await settle()
        XCTAssertEqual(harness.transports.transports.count, 1)

        harness.clock.advance(by: .seconds(1))
        let second = try await waitForAttempt(harness, 1)
        XCTAssertEqual(second.sent, ["SET auth t=kiwi p="])
        // New timestamp for the new attempt.
        XCTAssertEqual(second.url?.absoluteString, "ws://kiwi.example.net:8073/1795700015/SND")
        await harness.session.disconnect()
        XCTAssertTrue(second.isClosed)
    }

    func testRetryableBadpAndServerCloseRetryAfter5Seconds() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("badp=5"))
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
                && harness.clock.pendingSleeps.contains(.seconds(5))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.badPassword(code: 5))))
        harness.clock.advance(by: .seconds(5))
        let second = try await waitForAttempt(harness, 1)

        // Server closes the connection: retried after 5 s too.
        second.fail(with: KiwiTransportError.closed(code: 1000, reason: nil))
        await waitUntil("second retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 2, after: .seconds(5))))
        }
        await harness.session.disconnect()
        XCTAssertEqual(harness.transports.transports.count, 2)
    }

    /// Spec §12 item 1: more than 3 retryable failures within 60 s raise the
    /// delay to 30 s.
    func testRapidFailuresBackOffTo30Seconds() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        for index in 0..<4 {
            let transport: FakeTransport
            if index == 0 {
                transport = try await connectFirst(harness)
            } else {
                transport = try await waitForAttempt(harness, index)
            }
            transport.fail(with: KiwiTransportError.closed(code: nil, reason: nil))
            let expectedDelay: Duration = index < 3 ? .seconds(5) : .seconds(30)
            await waitUntil("retry \(index + 1)") {
                harness.events.items.contains(.stateChanged(.reconnecting(attempt: index + 1, after: expectedDelay)))
                    && harness.clock.pendingSleeps.contains(expectedDelay)
            }
            if index < 3 {
                harness.clock.advance(by: .seconds(5))
            }
        }
        XCTAssertEqual(harness.transports.transports.count, 4)
        await harness.session.disconnect()
    }

    func testMessageRedirectIsFollowedAfterOneSecond() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("redirect=http%3A%2F%2Fother.example%3A8074%2F"))
        await waitUntil("redirect scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(1))))
                && harness.clock.pendingSleeps.contains(.seconds(1))
        }
        harness.clock.advance(by: .seconds(1))
        let second = try await waitForAttempt(harness, 1)
        XCTAssertEqual(second.server.host, "other.example")
        XCTAssertEqual(second.url?.absoluteString, "ws://other.example:8074/1795700001/SND")
        await harness.session.disconnect()
    }

    func testMoreThanFiveConsecutiveRedirectsIsFatal() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        var transport = try await connectFirst(harness)
        for index in 0..<5 {
            transport.push(msg("redirect=http%3A%2F%2Fother\(index).example%3A8073%2F"))
            await waitUntil("redirect \(index + 1) scheduled") {
                harness.events.items.contains(.stateChanged(.reconnecting(attempt: index + 1, after: .seconds(1))))
                    && harness.clock.pendingSleeps.contains(.seconds(1))
            }
            harness.clock.advance(by: .seconds(1))
            transport = try await waitForAttempt(harness, index + 1)
        }
        transport.push(msg("redirect=http%3A%2F%2Fother9.example%3A8073%2F"))
        let failed = KiwiEvent.stateChanged(.disconnected(reason: .failed(.redirected("Too many redirects"))))
        await waitForLastEvent(harness, failed)
        XCTAssertEqual(harness.transports.transports.count, 6)
    }

    func testRedirectWithPasswordToOtherHostIsFatal() async throws {
        let harness = makeHarness(server: KiwiServer(host: "kiwi.example.net", password: "pw"))
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("redirect=http%3A%2F%2Fother.example%3A8073%2F"))
        await waitUntil("failed") {
            harness.events.items.contains { event in
                if case .stateChanged(.disconnected(reason: .failed(.redirected))) = event { return true }
                return false
            }
        }
        XCTAssertEqual(harness.transports.transports.count, 1)
    }

    func testConnectionRefusedWithTLSIsFatal() async throws {
        let harness = makeHarness(
            server: KiwiServer(host: "kiwi.example.net", useTLS: true),
            transports: TransportRecorder(connectError: KiwiTransportError.connectionRefused)
        )
        defer { harness.stop() }
        await harness.session.connect()
        let failed = KiwiEvent.stateChanged(.disconnected(reason: .failed(.connectionRefused(tlsRequested: true))))
        await waitForLastEvent(harness, failed)
        XCTAssertEqual(harness.transports.transports.count, 1)
        XCTAssertTrue(harness.transports.transports[0].isClosed)
    }

    func testConnectionRefusedWithoutTLSRetries() async throws {
        let harness = makeHarness(transports: TransportRecorder(connectError: KiwiTransportError.connectionRefused))
        defer { harness.stop() }
        await harness.session.connect()
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.connectionRefused(tlsRequested: false))))
        await harness.session.disconnect()
    }

    func testTransportTimeoutMapsToTimeout() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.fail(with: KiwiTransportError.timedOut)
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.timeout)))
        await harness.session.disconnect()
    }

    /// A CancellationError from the transport while the user still wants
    /// the connection is a retryable transport error, not a stop.
    func testTransportCancellationIsRetried() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.fail(with: CancellationError())
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.transport("Connection cancelled"))))
        let state = await harness.session.state
        XCTAssertEqual(state, .reconnecting(attempt: 1, after: .seconds(5)))
        await harness.session.disconnect()
        await waitForLastEvent(harness, .stateChanged(.disconnected(reason: .userRequested)))
    }

    func testCancellationDuringConnectIsRetried() async throws {
        let harness = makeHarness(transports: TransportRecorder(connectError: CancellationError()))
        defer { harness.stop() }
        await harness.session.connect()
        await waitUntil("retry scheduled") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        await harness.session.disconnect()
    }

    // MARK: - Keepalive and timeout

    func testKeepaliveOncePerSecondFallbackAndReceiveTimeout() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let transport = try await connectFirst(harness)
        transport.push(msg("sample_rate=12000 audio_rate=12000"))
        transport.push(snd(flags: 0x10, sequence: 1, rawSMeter: 470, payload: [0x00]))
        transport.push(snd(flags: 0x10, sequence: 2, rawSMeter: 470, payload: [0x00]))
        await waitUntil("streaming, two frames") { harness.audio.items.count == 2 }
        await settle()
        func keepalives() -> Int { transport.sent.filter { $0 == "SET keepalive" }.count }
        // Only the one after the setup burst: the frames came in the same second.
        XCTAssertEqual(keepalives(), 1)

        // +1 s: a frame in a new second triggers one keepalive.
        await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
        harness.clock.advance(by: .seconds(1))
        transport.push(snd(flags: 0x10, sequence: 3, rawSMeter: 470, payload: [0x00]))
        transport.push(snd(flags: 0x10, sequence: 4, rawSMeter: 470, payload: [0x00]))
        await waitUntil("frame keepalive") { keepalives() == 2 }
        await waitUntil("four frames") { harness.audio.items.count == 4 }
        await settle()
        XCTAssertEqual(keepalives(), 2)

        // +3 s without frames: the fallback timer sends one.
        await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
        harness.clock.advance(by: .seconds(3))
        await waitUntil("fallback keepalive") { keepalives() == 3 }

        // +10 s without frames: receive timeout, retry after 5 s.
        await waitUntil("ticker waiting") { harness.clock.pendingSleeps.contains(.seconds(1)) }
        harness.clock.advance(by: .seconds(10))
        await waitUntil("timeout retry") {
            harness.events.items.contains(.stateChanged(.reconnecting(attempt: 1, after: .seconds(5))))
        }
        XCTAssertTrue(harness.events.items.contains(.error(.timeout)))
        XCTAssertTrue(transport.isClosed)
        await harness.session.disconnect()
    }

    // MARK: - Lifecycle

    func testDisconnectWhileWaitingToRetry() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("too_busy=1"))
        await waitUntil("retry pending") { harness.clock.pendingSleeps.contains(.seconds(15)) }
        await harness.session.disconnect()
        XCTAssertFalse(harness.clock.pendingSleeps.contains(.seconds(15)))
        await waitForLastEvent(harness, .stateChanged(.disconnected(reason: .userRequested)))

        // Can connect again; a fresh attempt starts.
        await harness.session.connect()
        _ = try await waitForAttempt(harness, 1)
        await harness.session.disconnect()
    }

    /// connect() while disconnect() is suspended: the new connection wins
    /// and the late disconnect does not report `.disconnected` over it.
    func testConnectDuringDisconnectWins() async throws {
        let harness = makeHarness()
        defer { harness.stop() }
        let first = try await connectFirst(harness)
        first.push(msg("sample_rate=12000"))
        await waitUntil("streaming") { harness.events.items.contains(.stateChanged(.streaming)) }
        first.holdFirstCloseCall()

        let session = harness.session
        let disconnecting = Task { await session.disconnect() }
        // disconnect()'s close is held. The receive loop then closes the same
        // transport again on its way out (harmless; close is idempotent), so
        // the count can already be 2 by the first check.
        await waitUntil("disconnect is closing") { first.closeCallCount >= 1 }

        await session.connect()
        let second = try await waitForAttempt(harness, 1)
        first.releaseClose()
        await disconnecting.value
        await settle()

        XCTAssertFalse(harness.events.items.contains(.stateChanged(.disconnected(reason: .userRequested))))
        let state = await session.state
        XCTAssertEqual(state, .authenticating)
        XCTAssertFalse(second.isClosed)
        XCTAssertEqual(harness.transports.transports.count, 2)

        await session.disconnect()
        await waitForLastEvent(harness, .stateChanged(.disconnected(reason: .userRequested)))
        XCTAssertTrue(second.isClosed)
    }

    /// A session released without disconnect() stops at the next reconnect
    /// boundary instead of retrying forever.
    func testReleasedSessionStopsReconnecting() async throws {
        let clock = ManualClock(start: Self.start)
        let transports = TransportRecorder()
        let events = StreamRecorder<KiwiEvent>()
        var session: KiwiSession? = KiwiSession(
            server: KiwiServer(host: "kiwi.example.net"),
            transportFactory: { transports.make($0) },
            clock: clock
        )
        let collector = events.collect(try XCTUnwrap(session).events)
        defer { collector.cancel() }

        await session?.connect()
        await waitUntil("auth sent") { transports.transports.first?.sent.count == 1 }
        transports.transports[0].push(msg("too_busy=1"))
        await waitUntil("retry pending") { clock.pendingSleeps.contains(.seconds(15)) }

        session = nil
        await waitUntil("event stream finished (session deallocated)") { events.finished }
        clock.advance(by: .seconds(15))
        await settle()
        XCTAssertEqual(transports.transports.count, 1)
    }
}
