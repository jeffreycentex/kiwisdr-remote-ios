import Foundation

/// What the receiver told the W/F socket about itself (spec §14.2, §14.8).
/// Reset to the defaults at the start of every connection attempt.
public struct WaterfallServerInfo: Sendable, Equatable {
    /// Full span (zoom 0), kHz: `bandwidth` ÷ 1000. Default 30 000.
    public var fullSpanKHz: Double
    /// Usable maximum zoom: the lower of `zoom_max` and `zoom_cap` when
    /// present. Default 14.
    public var maxZoom: Int
    /// `wf_cal`, dB. dBm per bin = value − 255 + calibrationDB. Default 0.
    public var calibrationDB: Int
    /// `rx_chan`: the channel this socket was given.
    public var channel: Int?
    /// `wf_chans`: how many waterfall channels the receiver has.
    public var waterfallChannels: Int?
    /// `wf_fps_max`.
    public var maxFPS: Int?
    /// `freq_offset`, kHz. Frame and echo frequencies are baseband; add this
    /// for display.
    public var frequencyOffsetKHz: Double
    /// `wf_fps`: the server's echo of the current speed (frames/s).
    public var framesPerSecond: Int?
    /// `version_maj`.
    public var versionMajor: Int?
    /// `version_min`.
    public var versionMinor: Int?

    public init(
        fullSpanKHz: Double = WaterfallMath.defaultFullSpanKHz,
        maxZoom: Int = WaterfallMath.protocolMaxZoom,
        calibrationDB: Int = 0,
        channel: Int? = nil,
        waterfallChannels: Int? = nil,
        maxFPS: Int? = nil,
        frequencyOffsetKHz: Double = 0,
        framesPerSecond: Int? = nil,
        versionMajor: Int? = nil,
        versionMinor: Int? = nil
    ) {
        self.fullSpanKHz = fullSpanKHz
        self.maxZoom = maxZoom
        self.calibrationDB = calibrationDB
        self.channel = channel
        self.waterfallChannels = waterfallChannels
        self.maxFPS = maxFPS
        self.frequencyOffsetKHz = frequencyOffsetKHz
        self.framesPerSecond = framesPerSecond
        self.versionMajor = versionMajor
        self.versionMinor = versionMinor
    }
}

/// A control event of `WaterfallSession`, on `events` (never dropped).
public enum WaterfallEvent: Sendable, Equatable {
    /// `connect()` was called (also before following a `MSG redirect`).
    case connecting
    /// `wf_setup` arrived and the setup burst was sent. Frames follow.
    case ready(WaterfallServerInfo)
    /// The server's echo of the current view (`MSG zoom=` / `start=`).
    /// `startKHz` is baseband (add `frequencyOffsetKHz` for display). It is
    /// authoritative: the server may clamp a request at the band edges.
    case viewChanged(zoom: Int, startKHz: Double)
    /// The waterfall stopped because of an error (badp, too_busy, down,
    /// timeout, transport error, refused redirect). Human-readable. A
    /// `.closed` follows. There is no automatic retry.
    case failed(String)
    /// The session stopped (after `disconnect()` or a failure).
    case closed
}

/// One waterfall (`W/F`) connection to a KiwiSDR (spec §14).
///
/// Independent of `KiwiSession`: it has its own socket, auth, keepalive and
/// timeout, and its failures never touch audio. It follows `MSG redirect`
/// (and the transport follows HTTP redirects) with the same security rules
/// as audio, but does **not** retry on errors: after `.failed` and `.closed`
/// the app decides when to call `connect()` again (spec §14.6 recommends
/// treating the waterfall as subordinate to audio and reconnecting it only
/// once audio is streaming). Receiving no frames is a normal outcome (the
/// receiver may have fewer waterfall channels than audio channels).
///
/// All frequencies here are baseband (0…full span), like the frame header
/// and the server's echo; add `info.frequencyOffsetKHz` for display.
///
/// Call `disconnect()` to stop; a live connection keeps the session alive
/// until it ends.
public actor WaterfallSession {

    /// Creates a transport for one connection attempt.
    public typealias TransportFactory = KiwiSession.TransportFactory

    /// How many frames `frames` keeps if its consumer falls behind.
    public static let frameBufferLimit = 8
    /// Nothing at all received for this long means the link is lost (§9.3).
    public static let receiveTimeout: Duration = .seconds(10)
    /// Keepalive period (§14.6: a 1-second timer per socket).
    public static let keepaliveInterval: Duration = .seconds(1)
    /// Minimum time between two zoom/centre commands; calls in between are
    /// coalesced and the last one wins (at most 4 per second).
    public static let viewCommandInterval: Duration = .milliseconds(250)
    /// Delay before following `MSG redirect`.
    public static let redirectDelay: Duration = .seconds(1)
    /// More consecutive `MSG redirect`s than this without reaching
    /// `wf_setup` is a failure.
    public static let maximumConsecutiveRedirects = 5

    /// Control events for a single consumer. Unbounded.
    public nonisolated let events: AsyncStream<WaterfallEvent>
    /// Waterfall lines for a single consumer; keeps the newest 8.
    public nonisolated let frames: AsyncStream<WaterfallFrame>
    private let eventContinuation: AsyncStream<WaterfallEvent>.Continuation
    private let frameContinuation: AsyncStream<WaterfallFrame>.Continuation

    /// The server passed to `init`, with `password` applied.
    public nonisolated let server: KiwiServer
    /// The fixed URL timestamp, or nil to make one per attempt from the clock.
    public nonisolated let timestamp: UInt32?
    public nonisolated let authMapping: KiwiAuthMapping
    private let makeTransport: TransportFactory
    private let clock: any KiwiClock

    /// Receiver information for the current (or last) connection.
    public private(set) var info: WaterfallServerInfo = WaterfallServerInfo()
    /// Requested zoom (clamped to 0...info.maxZoom when set).
    public private(set) var zoom: Int
    /// Requested centre, kHz, baseband.
    public private(set) var centerKHz: Double
    /// Requested speed, 1...4.
    public private(set) var speed: Int
    /// Requested compression (`wf_comp`). Frames are decoded by their own
    /// flag; zoom 0 is never compressed by the server.
    public private(set) var compression: Bool
    /// True between `.ready` and the end of that connection.
    public private(set) var isReady = false
    /// The error that ended the last run, if any.
    public private(set) var lastError: KiwiError?

    private var runTask: Task<Void, Never>?
    private var runToken = 0
    private var wantsConnection = false
    private var generation = 0
    private var current: WaterfallConnection?

    /// - Parameters:
    ///   - server: The receiver and credentials.
    ///   - password: If non-nil, replaces `server.password`.
    ///   - timestamp: URL path timestamp (e.g. `KiwiSession.urlTimestamp`).
    ///     Nil makes a fresh one from `clock` for every attempt.
    ///   - zoom, centerKHz, speed, compression: Initial view and settings,
    ///     sent in the setup burst. `centerKHz` is baseband.
    ///   - authMapping: How the two passwords map onto `p` and `ipl`.
    ///   - transportFactory: Makes one transport per attempt. Defaults to
    ///     `URLSessionKiwiTransport`.
    ///   - clock: Time source. Defaults to the system clock.
    public init(
        server: KiwiServer,
        password: String? = nil,
        timestamp: UInt32? = nil,
        zoom: Int = 0,
        centerKHz: Double = 15_000,
        speed: Int = 1,
        compression: Bool = true,
        authMapping: KiwiAuthMapping = .independent,
        transportFactory: @escaping TransportFactory = { URLSessionKiwiTransport(server: $0) },
        clock: any KiwiClock = SystemKiwiClock()
    ) {
        let (eventStream, eventContinuation) = AsyncStream.makeStream(
            of: WaterfallEvent.self,
            bufferingPolicy: .unbounded
        )
        let (frameStream, frameContinuation) = AsyncStream.makeStream(
            of: WaterfallFrame.self,
            bufferingPolicy: .bufferingNewest(WaterfallSession.frameBufferLimit)
        )
        self.events = eventStream
        self.eventContinuation = eventContinuation
        self.frames = frameStream
        self.frameContinuation = frameContinuation
        var effective = server
        if let password {
            effective.password = password
        }
        self.server = effective
        self.timestamp = timestamp
        self.authMapping = authMapping
        self.makeTransport = transportFactory
        self.clock = clock
        self.zoom = min(max(zoom, 0), WaterfallMath.protocolMaxZoom)
        self.centerKHz = centerKHz.isFinite ? centerKHz : WaterfallMath.defaultFullSpanKHz / 2
        self.speed = min(max(speed, 1), 4)
        self.compression = compression
    }

    deinit {
        eventContinuation.finish()
        frameContinuation.finish()
    }

    // MARK: - Public control

    /// Starts connecting in the background. Does nothing if already running.
    public func connect() {
        guard runTask == nil else { return }
        wantsConnection = true
        lastError = nil
        runToken += 1
        let token = runToken
        emit(.connecting)
        runTask = Task { [weak self] in
            await self?.run(token: token)
        }
    }

    /// Closes the connection (Close 1001) and stops. `.closed` is reported
    /// unless `connect()` is called again before this returns.
    public func disconnect() async {
        wantsConnection = false
        let task = runTask
        runTask = nil
        task?.cancel()
        if let conn = current {
            conn.pendingOutcome = .stopped
            conn.outbox.removeAll()
            conn.stopTimers()
            await conn.transport.close()
        }
        await task?.value
    }

    /// Sets zoom (clamped to 0...info.maxZoom) and centre (kHz, baseband).
    /// While connected the command is sent at once, or, if one was sent less
    /// than `viewCommandInterval` ago, when that interval has passed, with
    /// the latest values (last call wins). Watch `.viewChanged` and the
    /// frame headers for when the new view takes effect.
    public func setView(zoom: Int, centerKHz: Double) async {
        guard centerKHz.isFinite else { return }
        self.zoom = min(max(zoom, 0), info.maxZoom)
        self.centerKHz = centerKHz
        guard let conn = current, conn.isReady, !conn.isFinished, conn.pendingOutcome == nil else { return }
        guard conn.viewFlushTask == nil else { return } // the pending flush sends the latest values
        let now = clock.now()
        let interval = Self.viewCommandInterval.timeInterval
        let elapsed = conn.lastViewSentAt.map { now.timeIntervalSince($0) } ?? interval
        if elapsed >= interval {
            queueView(conn, now: now)
            await drain(conn)
            return
        }
        let wait = Duration.seconds(max(interval - elapsed, 0))
        let flushGeneration = conn.generation
        let clock = self.clock
        conn.viewFlushTask = Task { [weak self] in
            do {
                try await clock.sleep(for: wait)
            } catch {
                return
            }
            await self?.flushView(generation: flushGeneration)
        }
    }

    /// Sets the speed (clamped to 1...4; 1 ≈ 1 frame/s, 4 ≈ 23 frames/s).
    /// Sent at once while connected.
    public func setSpeed(_ speed: Int) async {
        self.speed = min(max(speed, 1), 4)
        guard let conn = current, conn.isReady, !conn.isFinished else { return }
        conn.outbox.append(WaterfallCommand.speed(self.speed))
        await drain(conn)
    }

    /// Asks for compressed (ADPCM) lines or not. Sent at once while
    /// connected. The server never compresses zoom 0.
    public func setCompression(_ enabled: Bool) async {
        compression = enabled
        guard let conn = current, conn.isReady, !conn.isFinished else { return }
        conn.outbox.append(WaterfallCommand.compression(enabled))
        await drain(conn)
    }

    // MARK: - Run loop

    private func isRunActive(token: Int) -> Bool {
        wantsConnection && runToken == token && !Task.isCancelled
    }

    private func run(token: Int) async {
        var target = server
        var consecutiveRedirects = 0
        loop: while isRunActive(token: token) {
            let outcome = await attemptConnection(to: target, token: token)
            guard isRunActive(token: token) else { break loop }
            switch outcome {
            case .stopped:
                break loop
            case .failed(let error):
                fail(error, token: token)
                break loop
            case .redirect(let next, let reachedSetup):
                consecutiveRedirects = reachedSetup ? 1 : consecutiveRedirects + 1
                if consecutiveRedirects > Self.maximumConsecutiveRedirects {
                    fail(.redirected("Too many redirects"), token: token)
                    break loop
                }
                target = next
                do {
                    try await clock.sleep(for: Self.redirectDelay)
                } catch {
                    break loop
                }
                guard isRunActive(token: token) else { break loop }
                emit(.connecting)
            }
        }
        if runToken == token {
            runTask = nil
            wantsConnection = false
            emit(.closed)
        }
    }

    private func fail(_ error: KiwiError, token: Int) {
        guard runToken == token else { return }
        lastError = error
        emit(.failed(error.description))
    }

    /// One connection attempt: open, authenticate, stream until it ends.
    private func attemptConnection(to target: KiwiServer, token: Int) async -> WaterfallOutcome {
        generation += 1
        let attemptGeneration = generation
        let pathTimestamp = timestamp ?? KiwiServer.urlTimestamp(for: clock.now())
        guard let url = target.url(pathTimestamp: pathTimestamp, stream: .waterfall) else {
            return .failed(.invalidParameter("Invalid receiver address"))
        }
        let transport = makeTransport(target)
        do {
            try await transport.connect(url: url)
        } catch {
            await transport.close()
            return classify(error, target: target)
        }
        guard isRunActive(token: token), generation == attemptGeneration else {
            await transport.close()
            return .stopped
        }

        info = WaterfallServerInfo()
        isReady = false
        let conn = WaterfallConnection(
            generation: attemptGeneration,
            transport: transport,
            target: target,
            startedAt: clock.now()
        )
        current = conn
        // Spec §14.2 step 2: auth first, sent without waiting.
        conn.outbox.append(KiwiCommand.auth(for: target, mapping: authMapping))
        conn.ticker = Task { [weak self] in
            await self?.runTicker(generation: attemptGeneration)
        }
        await drain(conn)

        var outcome = await receiveLoop(conn)
        if case .redirect(let next, _) = outcome {
            outcome = .redirect(next, reachedSetup: conn.isReady)
        }

        conn.isFinished = true
        conn.outbox.removeAll()
        conn.stopTimers()
        if current === conn {
            current = nil
            isReady = false
        }
        await transport.close()
        return outcome
    }

    private func receiveLoop(_ conn: WaterfallConnection) async -> WaterfallOutcome {
        while true {
            if let outcome = conn.pendingOutcome { return outcome }
            let data: Data
            do {
                data = try await conn.transport.receive()
            } catch {
                if let outcome = conn.pendingOutcome { return outcome }
                return classify(error, target: conn.target)
            }
            if let outcome = conn.pendingOutcome { return outcome }
            conn.lastMessageAt = clock.now()
            if let outcome = handleMessage(data, conn: conn) {
                conn.outbox.removeAll()
                return outcome
            }
            await drain(conn)
            if conn.readyPending && !conn.isFinished && conn.pendingOutcome == nil {
                conn.readyPending = false
                emit(.ready(info))
            }
        }
    }

    // MARK: - Incoming

    private func handleMessage(_ data: Data, conn: WaterfallConnection) -> WaterfallOutcome? {
        let bytes = [UInt8](data)
        if let message = KiwiServerMessage(frame: bytes) {
            for item in message.items {
                if let outcome = handleItem(item, conn: conn) {
                    return outcome
                }
            }
            return nil
        }
        if bytes.count >= 3, bytes[0] == WaterfallFrame.tag[0], bytes[1] == WaterfallFrame.tag[1],
           bytes[2] == WaterfallFrame.tag[2] {
            // A malformed frame is skipped; it does not end the connection.
            if let frame = try? WaterfallFrame(bytes: bytes) {
                frameContinuation.yield(frame)
            }
        }
        // Anything else (SND, EXT, unknown) is ignored on W/F.
        return nil
    }

    private func handleItem(_ item: KiwiServerMessage.Item, conn: WaterfallConnection) -> WaterfallOutcome? {
        switch item.key {
        case .bandwidth(let hz):
            info.fullSpanKHz = hz / 1000
        case .frequencyOffset(let kHz):
            info.frequencyOffsetKHz = kHz
        case .versionMajor(let value):
            info.versionMajor = value
        case .versionMinor(let value):
            info.versionMinor = value
        case .audioRate, .sampleRate:
            // SND-only; never answered on W/F (spec §14.2, §14.8).
            break
        case .badp(let code):
            if code != 0 {
                return .failed(.badPassword(code: code))
            }
        case .tooBusy:
            return .failed(.tooBusy)
        case .down:
            return .failed(.serverDown)
        case .ipLimit(let value):
            return .failed(.ipLimit(value))
        case .redirect(let value):
            return handleRedirect(value, conn: conn)
        case .malformed(let name, let value):
            if name == "badp" {
                return .failed(.protocolViolation("Bad \(name) value \"\(value)\""))
            }
        case .other(let name, let value):
            handleWaterfallKey(name, value: value, conn: conn)
        }
        return nil
    }

    private func handleWaterfallKey(_ name: String, value: String, conn: WaterfallConnection) {
        switch name {
        case "wf_setup":
            if !conn.isReady {
                beginStreaming(conn)
            }
        case "wf_cal":
            if let number = KiwiServerKey.parseInt(value) { info.calibrationDB = number }
        case "rx_chan":
            if let number = KiwiServerKey.parseInt(value) { info.channel = number }
        case "wf_chans":
            if let number = KiwiServerKey.parseInt(value) { info.waterfallChannels = number }
        case "wf_fps_max":
            if let number = KiwiServerKey.parseInt(value) { info.maxFPS = number }
        case "wf_fps":
            if let number = KiwiServerKey.parseInt(value) { info.framesPerSecond = number }
        case "zoom_max":
            if let number = KiwiServerKey.parseInt(value) {
                conn.zoomMax = number
                updateMaxZoom(conn)
            }
        case "zoom_cap":
            if let number = KiwiServerKey.parseInt(value) {
                conn.zoomCap = number
                updateMaxZoom(conn)
            }
        case "zoom":
            if let number = KiwiServerKey.parseInt(value) { conn.echoedZoom = number }
        case "start":
            if let counter = KiwiServerKey.parseDouble(value), counter >= 0, counter <= Double(UInt32.max) {
                let startKHz = WaterfallMath.startKHz(
                    counter: UInt32(counter.rounded()),
                    fullSpanKHz: info.fullSpanKHz
                )
                emit(.viewChanged(zoom: conn.echoedZoom ?? zoom, startKHz: startKHz))
            }
        default:
            // mkr, wf_share, center_freq, request_dx_update, config blobs,
            // antsw_*, ...: ignored without decoding.
            break
        }
    }

    private func updateMaxZoom(_ conn: WaterfallConnection) {
        let limits = [conn.zoomMax, conn.zoomCap].compactMap { $0 }
        let usable = limits.min() ?? WaterfallMath.protocolMaxZoom
        info.maxZoom = min(max(usable, 0), WaterfallMath.protocolMaxZoom)
    }

    private func handleRedirect(_ value: String, conn: WaterfallConnection) -> WaterfallOutcome {
        let target = conn.target
        let resolution = KiwiRedirect.resolveMessageRedirect(
            value,
            from: KiwiEndpoint(target),
            hasPassword: target.hasPassword
        )
        switch resolution {
        case .retryCurrent:
            return .failed(.protocolViolation("Redirect without a host"))
        case .refuse(let reason):
            return .failed(.redirected(reason))
        case .follow(let endpoint):
            var next = target
            next.host = endpoint.host
            next.port = endpoint.port
            next.useTLS = endpoint.useTLS
            return .redirect(next, reachedSetup: false)
        }
    }

    /// Spec §14.2 steps 5–6 (§14.8): the setup burst, then a keepalive.
    private func beginStreaming(_ conn: WaterfallConnection) {
        let now = clock.now()
        zoom = min(zoom, info.maxZoom)
        conn.outbox.append(viewCommand())
        conn.outbox.append(WaterfallCommand.displayRange)
        conn.outbox.append(WaterfallCommand.speed(speed))
        conn.outbox.append(WaterfallCommand.interpolation)
        conn.outbox.append(WaterfallCommand.compression(compression))
        conn.outbox.append(WaterfallCommand.keepalive)
        conn.lastViewSentAt = now
        conn.isReady = true
        conn.readyPending = true
        isReady = true
    }

    private func viewCommand() -> String {
        WaterfallCommand.view(
            zoom: min(zoom, info.maxZoom),
            centerKHz: centerKHz,
            fullSpanKHz: info.fullSpanKHz,
            centerForm: WaterfallCommand.supportsCenterForm(
                versionMajor: info.versionMajor,
                versionMinor: info.versionMinor
            )
        )
    }

    /// Queues the zoom/centre command, replacing one still waiting in the
    /// outbox.
    private func queueView(_ conn: WaterfallConnection, now: Date) {
        let command = viewCommand()
        conn.lastViewSentAt = now
        if let index = conn.outbox.lastIndex(where: { $0.hasPrefix("SET zoom=") }) {
            conn.outbox[index] = command
        } else {
            conn.outbox.append(command)
        }
    }

    private func flushView(generation flushGeneration: Int) async {
        guard let conn = current, conn.generation == flushGeneration,
              !conn.isFinished, conn.pendingOutcome == nil else { return }
        conn.viewFlushTask = nil
        queueView(conn, now: clock.now())
        await drain(conn)
    }

    // MARK: - Timer

    /// Keepalive every second once ready, and the 10 s receive timeout.
    private func runTicker(generation tickerGeneration: Int) async {
        while !Task.isCancelled {
            do {
                try await clock.sleep(for: Self.keepaliveInterval)
            } catch {
                return
            }
            guard let conn = current, conn.generation == tickerGeneration,
                  !conn.isFinished, conn.pendingOutcome == nil else {
                return
            }
            let now = clock.now()
            if now.timeIntervalSince(conn.lastMessageAt) >= Self.receiveTimeout.timeInterval {
                conn.pendingOutcome = .failed(.timeout)
                conn.outbox.removeAll()
                await conn.transport.close()
                return
            }
            if conn.isReady {
                conn.outbox.append(WaterfallCommand.keepalive)
                await drain(conn)
            }
        }
    }

    // MARK: - Sending

    /// Sends queued commands in order; one drain per connection at a time.
    private func drain(_ conn: WaterfallConnection) async {
        guard !conn.isDraining else { return }
        conn.isDraining = true
        while !conn.outbox.isEmpty && !conn.isFinished && conn.pendingOutcome == nil {
            let command = conn.outbox.removeFirst()
            do {
                try await conn.transport.send(text: command)
            } catch {
                if conn.pendingOutcome == nil {
                    conn.pendingOutcome = classify(error, target: conn.target)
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

    private func classify(_ error: any Error, target: KiwiServer) -> WaterfallOutcome {
        if error is CancellationError {
            if !wantsConnection || Task.isCancelled {
                return .stopped
            }
            return .failed(.transport("Connection cancelled"))
        }
        if let transportError = error as? KiwiTransportError {
            switch transportError {
            case .tlsFailure(let message):
                return .failed(.tlsFailure(message))
            case .redirectRefused(let message):
                return .failed(.redirected(message))
            case .timedOut:
                return .failed(.timeout)
            case .connectionRefused:
                return .failed(.connectionRefused(tlsRequested: target.useTLS))
            default:
                return .failed(.transport(transportError.description))
            }
        }
        return .failed(.transport(String(describing: error)))
    }

    private func emit(_ event: WaterfallEvent) {
        eventContinuation.yield(event)
    }
}

// MARK: - Per-connection state

private enum WaterfallOutcome {
    case stopped
    case failed(KiwiError)
    case redirect(KiwiServer, reachedSetup: Bool)
}

/// State for one W/F WebSocket. Only touched from the `WaterfallSession`
/// actor.
private final class WaterfallConnection {
    let generation: Int
    let transport: any KiwiTransport
    let target: KiwiServer

    var outbox: [String] = []
    var isDraining = false
    var pendingOutcome: WaterfallOutcome?
    var isFinished = false
    var ticker: Task<Void, Never>?
    var viewFlushTask: Task<Void, Never>?

    var isReady = false
    var readyPending = false
    var zoomMax: Int?
    var zoomCap: Int?
    var echoedZoom: Int?
    var lastViewSentAt: Date?
    var lastMessageAt: Date

    init(generation: Int, transport: any KiwiTransport, target: KiwiServer, startedAt: Date) {
        self.generation = generation
        self.transport = transport
        self.target = target
        self.lastMessageAt = startedAt
    }

    func stopTimers() {
        ticker?.cancel()
        ticker = nil
        viewFlushTask?.cancel()
        viewFlushTask = nil
    }
}
