import Foundation

/// One audio connection to a KiwiSDR, with automatic reconnects.
///
/// Usage: create, start reading `events` (control) and `audio`, call
/// `connect()`. Tuning and DSP setters can be called at any time: while
/// streaming the commands are sent at once; otherwise the values are stored
/// and sent in the next setup burst.
///
/// Lifetime: call `disconnect()` to stop. The background run loop holds the
/// session only weakly between attempts, so a session that is released
/// without `disconnect()` stops at the next reconnect boundary (after the
/// current connection ends); it does not reconnect forever.
///
/// The session never applies the client-side session limits itself; use
/// `SessionLimitPolicy` and call `disconnect()` / `connect()`.
public actor KiwiSession {

    /// Creates a transport for one connection attempt.
    public typealias TransportFactory = @Sendable (KiwiServer) -> any KiwiTransport

    /// How many audio blocks `audio` keeps if its consumer falls behind
    /// (about 40 s of compressed or 10 s of uncompressed audio).
    public static let audioBufferLimit = 256

    /// Control events for a single consumer: state changes, errors, server
    /// information. Unbounded, so none are dropped.
    public nonisolated let events: AsyncStream<KiwiEvent>
    /// Decoded audio (with each frame's S-meter value) for a single
    /// consumer. Keeps the newest `audioBufferLimit` blocks if the consumer
    /// falls behind.
    public nonisolated let audio: AsyncStream<KiwiAudioBlock>
    private let eventContinuation: AsyncStream<KiwiEvent>.Continuation
    private let audioContinuation: AsyncStream<KiwiAudioBlock>.Continuation

    /// The server passed to `init`. Each `connect()` starts from it.
    public nonisolated let server: KiwiServer
    public let configuration: KiwiSessionConfiguration
    private let makeTransport: TransportFactory
    private let clock: any KiwiClock

    /// The current state (also reported through `events`).
    public private(set) var state: KiwiConnectionState = .idle

    /// The frequency the user asked for, in Hz. Never overwritten by
    /// clamping.
    public private(set) var frequencyHz: Int = 7_074_000
    /// The (displayed, offset-included) frequency last sent to the receiver
    /// on the current connection, after clamping to its limits; nil when not
    /// streaming.
    public private(set) var tunedFrequencyHz: Int?
    public private(set) var mode: KiwiMode = .usb
    public private(set) var passband: Passband = KiwiMode.usb.defaultPassband
    public private(set) var noiseBlanker: NoiseBlankerSettings = .off
    public private(set) var noiseFilters: NoiseFilterSettings = .off
    public private(set) var compression: Bool
    /// The receiver's numeric IP address, from the transport, set when a
    /// connection starts streaming. Use it (not `MSG is_local`, which a
    /// reverse proxy distorts, spec §13) for the local-receiver exemption.
    public private(set) var remoteAddress: String?
    /// The `<timestamp>` path component of the current (or last) connection
    /// attempt's URL; nil before the first attempt. Pass it to
    /// `WaterfallSession(timestamp:)` to open the waterfall with the same
    /// timestamp (optional, spec §14.8).
    public private(set) var urlTimestamp: UInt32?

    // Run state.
    private var activeServer: KiwiServer
    private var wantsConnection = false
    private var runTask: Task<Void, Never>?
    private var runToken = 0
    private var generation = 0
    private var current: Connection?
    private var reconnectCount = 0
    private var consecutiveRedirects = 0
    private var recentFailures: [Date] = []

    /// - Parameters:
    ///   - server: The receiver and credentials.
    ///   - configuration: Timeouts, delays, compression.
    ///   - transportFactory: Makes one transport per attempt. Defaults to
    ///     `URLSessionKiwiTransport`.
    ///   - clock: Time source. Defaults to the system clock.
    public init(
        server: KiwiServer,
        configuration: KiwiSessionConfiguration = KiwiSessionConfiguration(),
        transportFactory: @escaping TransportFactory = { URLSessionKiwiTransport(server: $0) },
        clock: any KiwiClock = SystemKiwiClock()
    ) {
        let (eventStream, eventContinuation) = AsyncStream.makeStream(
            of: KiwiEvent.self,
            bufferingPolicy: .unbounded
        )
        let (audioStream, audioContinuation) = AsyncStream.makeStream(
            of: KiwiAudioBlock.self,
            bufferingPolicy: .bufferingNewest(KiwiSession.audioBufferLimit)
        )
        self.events = eventStream
        self.eventContinuation = eventContinuation
        self.audio = audioStream
        self.audioContinuation = audioContinuation
        self.server = server
        self.activeServer = server
        self.configuration = configuration
        self.makeTransport = transportFactory
        self.clock = clock
        self.compression = configuration.compression
    }

    deinit {
        eventContinuation.finish()
        audioContinuation.finish()
    }

    // MARK: - Public control

    /// Starts connecting (and reconnecting after failures) in the
    /// background. Does nothing if already running.
    public func connect() {
        guard runTask == nil else { return }
        wantsConnection = true
        activeServer = server
        reconnectCount = 0
        consecutiveRedirects = 0
        recentFailures = []
        runToken += 1
        let token = runToken
        let clock = self.clock
        // The loop holds the session strongly only while an attempt runs;
        // the delay between attempts is slept without a reference, so a
        // released session ends the loop.
        runTask = Task { [weak self] in
            while true {
                let nextDelay: Duration?
                if let session = self {
                    nextDelay = await session.runAttempt(token: token)
                } else {
                    nextDelay = nil
                }
                guard let delay = nextDelay else { return }
                do {
                    try await clock.sleep(for: delay)
                } catch {
                    return
                }
                guard let session = self, await session.isRunActive(token: token) else { return }
            }
        }
    }

    /// Closes the connection (Close 1001), cancels any pending retry, and
    /// reports `.disconnected(.userRequested)`. Returns when the background
    /// work has stopped. If `connect()` is called while this is still
    /// running, the new connection wins and no disconnected state is
    /// reported.
    public func disconnect() async {
        let token = runToken
        let wasActive = wantsConnection || runTask != nil
        wantsConnection = false
        let task = runTask
        runTask = nil
        task?.cancel()
        if let conn = current {
            conn.pendingOutcome = .stopped
            conn.outbox.removeAll()
            conn.ticker?.cancel()
            await conn.transport.close()
        }
        await task?.value
        guard wasActive, runToken == token else { return }
        setState(.disconnected(reason: .userRequested))
    }

    /// Sets frequency, mode and passband.
    ///
    /// `passband == nil` keeps the current passband if the mode is unchanged,
    /// else uses the new mode's default (spec §4.4 mode-change rule).
    ///
    /// Until the receiver's limits are known (its `freq_offset` or
    /// `bandwidth` message), any positive frequency is accepted, including
    /// above 32 MHz for Kiwis behind a transverter with a frequency offset; it
    /// is clamped once the limits arrive, and the requested value is kept.
    /// (Deliberate deviation from the desktop's 1 kHz–32 MHz pre-connect
    /// check.) While streaming with known limits, an out-of-range frequency
    /// is rejected, not clamped (spec §4.4). Throws
    /// `KiwiError.invalidParameter`.
    ///
    /// While streaming the `SET mod` is sent at once; a `SET mod` still
    /// waiting to be sent is replaced (coalescing).
    public func tune(frequencyKHz: Double, mode: KiwiMode, passband: Passband? = nil) async throws {
        guard frequencyKHz.isFinite, frequencyKHz > 0 else {
            throw KiwiError.invalidParameter("Frequency must be a positive number")
        }
        let hz = FrequencyLimits.roundedInt(frequencyKHz * 1000)
        guard hz > 0 else {
            throw KiwiError.invalidParameter("Frequency must be a positive number")
        }
        if let conn = current, conn.isStreaming, conn.limitsKnown, !conn.limits.contains(hz) {
            let low = KiwiCommand.formatKHz(hz: conn.limits.lowestHz)
            let high = KiwiCommand.formatKHz(hz: conn.limits.highestHz)
            throw KiwiError.invalidParameter(
                "\(KiwiCommand.formatKHz(hz: hz)) kHz is outside this receiver's range (\(low)–\(high) kHz)"
            )
        }
        let newPassband = passband ?? (mode == self.mode ? self.passband : mode.defaultPassband)
        self.frequencyHz = hz
        self.mode = mode
        self.passband = newPassband
        guard let conn = current, conn.isStreaming else { return }
        queueMod(conn)
        await drain(conn)
    }

    /// Sets the Kiwi noise blanker: gate time in microseconds (100...5000)
    /// and threshold in percent (0...100). Throws
    /// `KiwiError.invalidParameter` if out of range.
    public func setNoiseBlanker(enabled: Bool, gateMicroseconds: Int = 100, threshold: Int = 50) async throws {
        let settings = NoiseBlankerSettings(
            isEnabled: enabled,
            gateMicroseconds: gateMicroseconds,
            thresholdPercent: threshold
        )
        guard settings.isValid else {
            throw KiwiError.invalidParameter("Noise blanker gate must be 100–5000 µs and threshold 0–100 %")
        }
        noiseBlanker = settings
        guard let conn = current, conn.isStreaming else { return }
        let commands = KiwiCommand.noiseBlanker(applied: conn.appliedNoiseBlanker, desired: settings)
        conn.appliedNoiseBlanker = settings
        conn.outbox.append(contentsOf: commands)
        await drain(conn)
    }

    /// Kiwi-side Noise Reduction on/off.
    public func setNoiseReduction(_ enabled: Bool) async {
        var filters = noiseFilters
        filters.noiseReduction = enabled
        await applyNoiseFilters(filters)
    }

    /// Kiwi-side Auto Notch on/off.
    public func setAutoNotch(_ enabled: Bool) async {
        var filters = noiseFilters
        filters.autoNotch = enabled
        await applyNoiseFilters(filters)
    }

    /// Compression for the next connection. Not sent mid-session (spec
    /// §7.5: the desktop never changes it mid-session, and never sends
    /// `SET compression=1`).
    public func setCompression(_ enabled: Bool) {
        compression = enabled
    }

    // MARK: - Run loop

    /// True while the run identified by `token` should keep going.
    private func isRunActive(token: Int) -> Bool {
        wantsConnection && runToken == token && !Task.isCancelled
    }

    private func endRun(token: Int) {
        if runToken == token {
            runTask = nil
        }
    }

    /// Runs one connection attempt and decides what follows. Returns the
    /// delay before the next attempt, or nil to stop the loop.
    private func runAttempt(token: Int) async -> Duration? {
        guard isRunActive(token: token) else {
            endRun(token: token)
            return nil
        }
        let outcome = await attemptConnection()
        guard isRunActive(token: token) else {
            endRun(token: token)
            return nil
        }
        switch outcome {
        case .stopped:
            endRun(token: token)
            return nil
        case .fatal(let error):
            wantsConnection = false
            emit(.error(error))
            setState(.disconnected(reason: .failed(error)))
            endRun(token: token)
            return nil
        case .retry(let error, let baseDelay):
            emit(.error(error))
            var delay = baseDelay
            if error != .tooBusy {
                // Spec §12 item 1: back off when failures come in quick
                // succession (e.g. a server that keeps closing us).
                let now = clock.now()
                let window = configuration.rapidFailureWindow.timeInterval
                recentFailures = recentFailures.filter { now.timeIntervalSince($0) < window }
                recentFailures.append(now)
                if recentFailures.count > configuration.rapidFailureThreshold {
                    delay = max(delay, configuration.rapidFailureDelay)
                }
            }
            reconnectCount += 1
            setState(.reconnecting(attempt: reconnectCount, after: delay))
            return delay
        case .redirect(let target):
            activeServer = target
            emit(.serverMessage(key: "redirect", value: target.description))
            reconnectCount += 1
            setState(.reconnecting(attempt: reconnectCount, after: configuration.redirectDelay))
            return configuration.redirectDelay
        }
    }

    /// One complete connection attempt: open, authenticate, stream until the
    /// connection ends. Each attempt starts fresh (new URL timestamp, new
    /// auth, ADPCM decoder at 0/0, nothing applied, default limits).
    private func attemptConnection() async -> AttemptOutcome {
        generation += 1
        let attemptGeneration = generation
        setState(.connecting)

        let target = activeServer
        let pathTimestamp = KiwiServer.urlTimestamp(for: clock.now())
        urlTimestamp = pathTimestamp
        guard let url = target.url(pathTimestamp: pathTimestamp) else {
            return .fatal(.invalidParameter("Invalid receiver address"))
        }
        let transport = makeTransport(target)
        do {
            try await transport.connect(url: url)
        } catch {
            await transport.close()
            return classify(error)
        }
        guard wantsConnection, !Task.isCancelled, generation == attemptGeneration else {
            await transport.close()
            return .stopped
        }

        let conn = Connection(generation: attemptGeneration, transport: transport, startedAt: clock.now())
        current = conn
        setState(.authenticating)
        // Spec §2 step 3: auth is the first message, sent without waiting.
        conn.outbox.append(KiwiCommand.auth(for: target, mapping: configuration.authMapping))
        conn.ticker = Task { [weak self] in
            await self?.runTicker(generation: attemptGeneration)
        }
        await drain(conn)

        let outcome = await receiveLoop(conn)

        conn.isFinished = true
        conn.outbox.removeAll()
        conn.ticker?.cancel()
        conn.ticker = nil
        if current === conn {
            current = nil
            tunedFrequencyHz = nil
        }
        await transport.close()
        return outcome
    }

    private func receiveLoop(_ conn: Connection) async -> AttemptOutcome {
        while true {
            if let outcome = conn.pendingOutcome { return outcome }
            let data: Data
            do {
                data = try await conn.transport.receive()
            } catch {
                if let outcome = conn.pendingOutcome { return outcome }
                return classify(error)
            }
            if let outcome = conn.pendingOutcome { return outcome }
            let now = clock.now()
            conn.lastMessageAt = now
            if let outcome = handleFrame(data, conn: conn, now: now) {
                // Stop at once: nothing queued (e.g. setup) may follow a fatal
                // key such as ip_limit (spec §4.2, §5.3).
                conn.outbox.removeAll()
                return outcome
            }
            await drain(conn)
        }
    }

    // MARK: - Incoming frames

    private func handleFrame(_ data: Data, conn: Connection, now: Date) -> AttemptOutcome? {
        switch KiwiFrame.parse(data) {
        case .message(let message):
            // Left to right; stop at the first item that ends the attempt.
            for item in message.items {
                if let outcome = handleItem(item, conn: conn, now: now) {
                    return outcome
                }
            }
        case .sound(let result):
            switch result {
            case .mono(let frame):
                handleAudio(frame, conn: conn, now: now)
            case .stereo:
                // Spec §6.5: skip without touching the decoder. Still counts
                // as audio for the timeout and keepalive.
                conn.lastAudioAt = now
                sendKeepaliveIfDue(conn, now: now)
            case .tooShort, .notSND:
                // Rejected and ignored; one bad frame does not end the
                // connection.
                break
            }
        case .ignored:
            break
        }
        return nil
    }

    /// Handles one MSG item. Any key may repeat (spec §13): a repeated
    /// `sample_rate` never re-sends the setup burst, a repeated
    /// `audio_rate` is answered again, repeated config blobs are ignored
    /// without being decoded.
    private func handleItem(_ item: KiwiServerMessage.Item, conn: Connection, now: Date) -> AttemptOutcome? {
        switch item.key {
        case .audioRate(let rate):
            // Reply to every audio_rate. Real servers send sample_rate
            // first, so this usually comes after the setup burst.
            conn.audioRate = rate
            conn.outbox.append(KiwiCommand.audioRateOK(audioRate: rate))
        case .sampleRate(let rate):
            let previous = conn.sampleRate
            conn.sampleRate = rate
            if !conn.isStreaming {
                beginStreaming(conn, now: now)
            } else if previous != rate {
                emit(.serverMessage(key: item.name, value: item.rawValue))
            }
        case .bandwidth(let hz):
            conn.limits.bandwidthKHz = hz / 1000
            limitsChanged(conn)
            emit(.serverMessage(key: item.name, value: item.rawValue))
        case .frequencyOffset(let kHz):
            conn.limits.offsetKHz = kHz
            limitsChanged(conn)
            emit(.serverMessage(key: item.name, value: item.rawValue))
        case .versionMajor, .versionMinor:
            emit(.serverMessage(key: item.name, value: item.rawValue))
        case .badp(let code):
            switch code {
            case 0:
                break
            case 1, 3, 4:
                return .fatal(.badPassword(code: code))
            case 2 where !configuration.retryBadPasswordCode2:
                return .fatal(.badPassword(code: code))
            default:
                // 2, 5, 6, 7 and unknown codes: retry (spec §5.3, §11.3
                // "any unexpected error").
                return .retry(.badPassword(code: code), configuration.retryDelay)
            }
        case .tooBusy:
            return .retry(.tooBusy, configuration.busyRetryDelay)
        case .down:
            return .fatal(.serverDown)
        case .ipLimit(let value):
            return .fatal(.ipLimit(value))
        case .redirect(let value):
            return handleRedirect(value)
        case .malformed(let name, let value):
            if name == "audio_rate" || name == "sample_rate" || name == "badp" {
                return .retry(.protocolViolation("Bad \(name) value \"\(value)\""), configuration.retryDelay)
            }
        case .other(let name, _):
            // Informational; everything else (config blobs, camp, waterfall,
            // unknown keys) is ignored without decoding. `is_local` is only
            // a server-side hint (spec §13) and is not used for the
            // session-limit exemption.
            if name == "is_local" {
                emit(.serverMessage(key: name, value: item.rawValue))
            }
        }
        return nil
    }

    private func handleRedirect(_ value: String) -> AttemptOutcome {
        let target = activeServer
        let resolution = KiwiRedirect.resolveMessageRedirect(
            value,
            from: KiwiEndpoint(target),
            hasPassword: target.hasPassword
        )
        switch resolution {
        case .retryCurrent:
            return .retry(.protocolViolation("Redirect without a host"), configuration.retryDelay)
        case .refuse(let reason):
            return .fatal(.redirected(reason))
        case .follow(let endpoint):
            consecutiveRedirects += 1
            if consecutiveRedirects > configuration.maximumConsecutiveRedirects {
                return .fatal(.redirected("Too many redirects"))
            }
            var next = target
            next.host = endpoint.host
            next.port = endpoint.port
            next.useTLS = endpoint.useTLS
            return .redirect(next)
        }
    }

    /// Spec §2 step 8: the setup burst, then the first keepalive.
    private func beginStreaming(_ conn: Connection, now: Date) {
        conn.outbox.append(contentsOf: [
            KiwiCommand.squelchOff,
            KiwiCommand.generatorAttenuation,
            KiwiCommand.generatorOff,
            KiwiCommand.identUser(activeServer.identityName),
        ])
        queueMod(conn)
        conn.outbox.append(KiwiCommand.agc)
        conn.outbox.append(contentsOf: KiwiCommand.noiseBlanker(applied: .off, desired: noiseBlanker))
        conn.appliedNoiseBlanker = noiseBlanker
        let filterCommands = KiwiCommand.noiseFilters(
            applied: .off,
            desired: noiseFilters,
            algorithmSelected: false
        )
        if !filterCommands.isEmpty {
            conn.noiseFilterAlgorithmSent = true
        }
        conn.appliedNoiseFilters = noiseFilters
        conn.outbox.append(contentsOf: filterCommands)
        if !compression {
            conn.outbox.append(KiwiCommand.compressionOff)
        }
        conn.outbox.append(KiwiCommand.keepalive)

        conn.isStreaming = true
        conn.lastAudioAt = now
        conn.lastKeepaliveAt = now
        conn.lastKeepaliveSecond = Self.unixSecond(now)
        consecutiveRedirects = 0
        remoteAddress = conn.transport.remoteAddress
        setState(.streaming)
    }

    /// Called when `freq_offset` or `bandwidth` arrives. On real servers
    /// these come after `sample_rate`, i.e. after the setup burst was built
    /// with default limits, so the frequency is re-clamped and `SET mod`
    /// re-sent if it changes.
    private func limitsChanged(_ conn: Connection) {
        conn.limitsKnown = true
        if conn.isStreaming {
            queueMod(conn)
        }
    }

    /// Queues `SET mod` for the current tuning, clamped to the connection's
    /// limits. Replaces a `SET mod` that is still waiting in the outbox (so
    /// it keeps its place, e.g. inside the setup burst) instead of adding a
    /// second one, and queues nothing if the command equals the last one.
    private func queueMod(_ conn: Connection) {
        let requested = frequencyHz
        let tuned = conn.limits.clamp(requested)
        tunedFrequencyHz = tuned
        // Report clamping only against the receiver's real limits.
        if conn.limitsKnown && tuned != requested
            && (conn.reportedClampRequestedHz != requested || conn.reportedClampTunedHz != tuned) {
            conn.reportedClampRequestedHz = requested
            conn.reportedClampTunedHz = tuned
            emit(.frequencyClamped(requestedHz: requested, tunedHz: tuned))
        }
        let command = KiwiCommand.mod(mode: mode, passband: passband, frequencyHz: tuned, limits: conn.limits)
        guard command != conn.lastModCommand else { return }
        conn.lastModCommand = command
        if let index = conn.outbox.lastIndex(where: { $0.hasPrefix("SET mod=") }) {
            conn.outbox[index] = command
        } else {
            conn.outbox.append(command)
        }
    }

    private func handleAudio(_ frame: SNDFrame, conn: Connection, now: Date) {
        // Always decode, including the first frame of a connection and
        // frames that arrive before any rate is known: the ADPCM state
        // carries into the next frame (spec §7.3, §13).
        let samples = frame.decodeSamples(using: &conn.decoder)
        conn.lastAudioAt = now
        let rate = conn.sampleRate ?? conn.audioRate.map { Double($0) }
        if let rate {
            audioContinuation.yield(KiwiAudioBlock(
                samples: PCM.floats(from: samples),
                sampleRate: rate,
                sequence: frame.sequence,
                rssiDBm: frame.rssiDBm,
                adcOverflow: frame.hasADCOverflow
            ))
        }
        // else: no rate known yet; the samples were decoded (keeping the
        // decoder in step) but cannot be played.
        sendKeepaliveIfDue(conn, now: now)
    }

    /// Spec §9.2: on an SND frame, send a keepalive if the wall-clock second
    /// differs from the last keepalive's. The keepalive that ends the setup
    /// burst counts too, so there is never more than one per second.
    private func sendKeepaliveIfDue(_ conn: Connection, now: Date) {
        guard conn.isStreaming else { return }
        let second = Self.unixSecond(now)
        guard second != conn.lastKeepaliveSecond else { return }
        conn.lastKeepaliveSecond = second
        conn.lastKeepaliveAt = now
        conn.outbox.append(KiwiCommand.keepalive)
    }

    // MARK: - Timer

    /// Per-connection timer: receive timeout (spec §9.3) and the keepalive
    /// fallback (deviation, see `KiwiSessionConfiguration`).
    private func runTicker(generation tickerGeneration: Int) async {
        while !Task.isCancelled {
            do {
                try await clock.sleep(for: configuration.tickInterval)
            } catch {
                return
            }
            guard let conn = current, conn.generation == tickerGeneration,
                  !conn.isFinished, conn.pendingOutcome == nil else {
                return
            }
            let now = clock.now()
            // Before streaming: no message at all; after: no SND frame.
            let reference = conn.isStreaming ? conn.lastAudioAt : conn.lastMessageAt
            if now.timeIntervalSince(reference) >= configuration.receiveTimeout.timeInterval {
                conn.pendingOutcome = .retry(.timeout, configuration.retryDelay)
                conn.outbox.removeAll()
                await conn.transport.close()
                return
            }
            if conn.isStreaming,
               now.timeIntervalSince(conn.lastKeepaliveAt) >= configuration.keepaliveFallbackInterval.timeInterval {
                let second = Self.unixSecond(now)
                if second != conn.lastKeepaliveSecond {
                    conn.lastKeepaliveSecond = second
                    conn.lastKeepaliveAt = now
                    conn.outbox.append(KiwiCommand.keepalive)
                    await drain(conn)
                }
            }
        }
    }

    // MARK: - Sending

    /// Sends queued commands in order. Only one drain runs per connection;
    /// commands queued meanwhile are sent by the running drain, so the wire
    /// order always matches the queue order.
    private func drain(_ conn: Connection) async {
        guard !conn.isDraining else { return }
        conn.isDraining = true
        while !conn.outbox.isEmpty && !conn.isFinished && conn.pendingOutcome == nil {
            let command = conn.outbox.removeFirst()
            do {
                try await conn.transport.send(text: command)
            } catch {
                if conn.pendingOutcome == nil {
                    conn.pendingOutcome = classify(error)
                }
                conn.outbox.removeAll()
                conn.isDraining = false
                await conn.transport.close()
                return
            }
        }
        conn.isDraining = false
    }

    // MARK: - Helpers

    private func applyNoiseFilters(_ filters: NoiseFilterSettings) async {
        noiseFilters = filters
        guard let conn = current, conn.isStreaming else { return }
        let commands = KiwiCommand.noiseFilters(
            applied: conn.appliedNoiseFilters,
            desired: filters,
            algorithmSelected: conn.noiseFilterAlgorithmSent
        )
        if !commands.isEmpty {
            conn.noiseFilterAlgorithmSent = true
        }
        conn.appliedNoiseFilters = filters
        conn.outbox.append(contentsOf: commands)
        await drain(conn)
    }

    /// Maps a transport error to what happens next.
    private func classify(_ error: any Error) -> AttemptOutcome {
        if error is CancellationError {
            // Only a user stop (or cancelling the run) ends the session; a
            // cancellation coming from the transport on its own is retried.
            if !wantsConnection || Task.isCancelled {
                return .stopped
            }
            return .retry(.transport("Connection cancelled"), configuration.retryDelay)
        }
        if let transportError = error as? KiwiTransportError {
            switch transportError {
            case .tlsFailure(let message):
                return .fatal(.tlsFailure(message))
            case .redirectRefused(let message):
                return .fatal(.redirected(message))
            case .timedOut:
                return .retry(.timeout, configuration.retryDelay)
            case .connectionRefused:
                // Spec §13: TLS is optional on Kiwis; a refused connection
                // with TLS is a configuration problem, so do not retry.
                if activeServer.useTLS {
                    return .fatal(.connectionRefused(tlsRequested: true))
                }
                return .retry(.connectionRefused(tlsRequested: false), configuration.retryDelay)
            default:
                // Spec §12 item 1: close codes are reported, not interpreted.
                return .retry(.transport(transportError.description), configuration.retryDelay)
            }
        }
        return .retry(.transport(String(describing: error)), configuration.retryDelay)
    }

    private func setState(_ newState: KiwiConnectionState) {
        state = newState
        emit(.stateChanged(newState))
    }

    private func emit(_ event: KiwiEvent) {
        eventContinuation.yield(event)
    }

    private static func unixSecond(_ date: Date) -> Int64 {
        let seconds = date.timeIntervalSince1970.rounded(.down)
        guard seconds.isFinite else { return 0 }
        return Int64(min(max(seconds, -9e18), 9e18))
    }
}

// MARK: - Per-connection state

/// How a connection attempt ended.
private enum AttemptOutcome {
    /// User disconnect or cancellation; no retry.
    case stopped
    /// Fatal error; no retry.
    case fatal(KiwiError)
    /// Retry after the delay.
    case retry(KiwiError, Duration)
    /// Follow a `MSG redirect` to this server after the redirect delay.
    case redirect(KiwiServer)
}

/// State that lives for one WebSocket connection. Only touched from the
/// `KiwiSession` actor.
private final class Connection {
    let generation: Int
    let transport: any KiwiTransport

    var outbox: [String] = []
    var isDraining = false
    var pendingOutcome: AttemptOutcome?
    var isFinished = false
    var ticker: Task<Void, Never>?

    var isStreaming = false
    var audioRate: Int?
    var sampleRate: Double?
    /// Defaults (offset 0, 30 MHz) until `freq_offset` / `bandwidth` arrive.
    var limits = FrequencyLimits()
    /// True once `freq_offset` or `bandwidth` has been received.
    var limitsKnown = false
    var lastModCommand: String?
    var reportedClampRequestedHz: Int?
    var reportedClampTunedHz: Int?
    /// Starts at predictor 0, index 0 for every connection (spec §7.3).
    /// `audio_adpcm_state` is ignored (spec §12 item 8).
    var decoder = IMAADPCMDecoder(predictor: 0, stepIndex: 0, nibbleOrder: .lowFirst)
    var appliedNoiseBlanker: NoiseBlankerSettings = .off
    var appliedNoiseFilters: NoiseFilterSettings = .off
    var noiseFilterAlgorithmSent = false

    var lastMessageAt: Date
    var lastAudioAt: Date
    var lastKeepaliveAt: Date
    var lastKeepaliveSecond: Int64 = Int64.min

    init(generation: Int, transport: any KiwiTransport, startedAt: Date) {
        self.generation = generation
        self.transport = transport
        self.lastMessageAt = startedAt
        self.lastAudioAt = startedAt
        self.lastKeepaliveAt = startedAt
    }
}
