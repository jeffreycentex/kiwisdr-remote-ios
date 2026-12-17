import Foundation
import KiwiKit
import KiwiRemoteCore
import Observation
import UIKit

/// Coarse connection status for the UI.
enum RadioStatus: Equatable {
    case idle
    case connecting
    case streaming
    case reconnecting
    case failed(String)
}

/// The app's single radio model: settings, credentials, the current
/// `KiwiSession`, audio output, DSP and the client-side session limits.
///
/// Threading: everything here is main-actor state. Per session:
/// - `eventsTask` (main actor): `session.events` → status, errors, range.
/// - `audioTask` (detached, off the main actor): `session.audio` → directly
///   into `AudioOutput.enqueue(_:)` and `audioTap.deliver(_:)` (neither
///   blocks); only throttled meter values (≤ 10/s) hop to the main actor.
/// - `limitTask` (main actor): evaluates `SessionLimitPolicy` every 0.5 s and
///   performs the periodic reset. It lives across periodic resets and ends on
///   a user disconnect, a fatal error or the session limit.
///
/// Phase 3: the `Recorder` is attached to `audioTap` (native Kiwi rate,
/// before the local EQ). Recording, the Live Activity and Now Playing end in
/// `stopEverything()` (user disconnect, new connect, session-limit end, fatal
/// failure) and survive the periodic reset and automatic reconnects.
@MainActor
@Observable
final class RadioController {

    // MARK: Settings (persisted)

    private(set) var settings: ReceiverSettings
    private let store: SettingsStore

    /// Receiver address as typed, e.g. "10.0.99.161:8073". Editing it clears
    /// the list name and list range of a receiver picked in the Finder.
    var address: String {
        get { settings.address }
        set {
            guard newValue != settings.address else { return }
            settings.address = newValue
            settings.receiverName = nil
            listRange = nil
            refreshCredentialState(for: newValue)
            saveSettings()
            refreshSystemUI()
        }
    }

    /// ADPCM compression for the next connection.
    var compression: Bool {
        get { settings.compression }
        set { settings.compression = newValue; saveSettings() }
    }

    /// Waterfall preferences (Duo inner display).
    var waterfallSettings: WaterfallSettings {
        get { settings.waterfall }
        set {
            guard newValue != settings.waterfall else { return }
            settings.waterfall = newValue
            saveSettings()
            waterfall.apply(settings: newValue)
        }
    }

    /// Format for the next recording (not changed while recording).
    var recordingFormat: RecordingFormat {
        get { settings.recordingFormat }
        set {
            guard !isRecording, newValue != settings.recordingFormat else { return }
            settings.recordingFormat = newValue
            saveSettings()
        }
    }

    var frequencyKHz: Double { settings.frequencyKHz }
    var mode: KiwiMode { settings.mode }
    var tuningStep: TuningStep { settings.tuningStep }
    var presets: [QuickTunePreset] { settings.presets }
    var dsp: DSPSettings { settings.dsp }
    var favorites: [FavoriteReceiver] { settings.favorites }
    /// Name of the current receiver (from the list or a favorite), if known.
    var receiverName: String? { settings.receiverName }

    /// Output volume, 0...1 (`settings.volume`).
    var volume: Double {
        get { settings.volume }
        set { setVolume(newValue) }
    }

    // MARK: Credentials (per-host Keychain; committed on submit / focus loss / connect)

    /// Uncommitted receiver password typed for the current address's host.
    var passwordDraft = ""
    /// Uncommitted time-limit exemption password typed for the current address's host.
    var exemptionPasswordDraft = ""
    /// Normalized host the saved-password flags belong to.
    private(set) var credentialsHost: String?
    /// True when a receiver password is saved in Keychain for `credentialsHost`.
    private(set) var hasSavedPassword = false
    /// True when a time-limit exemption password is saved in Keychain for `credentialsHost`.
    private(set) var hasSavedExemptionPassword = false

    // MARK: Published state

    private(set) var status: RadioStatus = .idle
    private(set) var statusText = "Not connected"
    private(set) var lastError: String?
    /// A persistent informational message (not an error, e.g. session limit),
    /// cleared on the next connect or disconnect.
    private(set) var statusInfo: String?
    /// A short informational message (not an error), cleared after a few seconds.
    private(set) var notice: String?
    /// True while connect()/disconnect() is running (debounces the button).
    private(set) var isBusy = false
    private(set) var remoteAddress: String?
    private(set) var sampleRate: Double?
    private(set) var sMeterDBm: Double?
    private(set) var adcOverflow = false
    private(set) var queuedAudioSeconds: Double = 0

    /// The receiver's range from its `freq_offset` / `bandwidth` messages.
    private(set) var receiverRange: FrequencyRange?
    /// The range of the receiver picked in the Finder, until the receiver
    /// reports its own.
    private(set) var listRange: FrequencyRange?
    /// The tuning range in use.
    var frequencyRange: FrequencyRange { receiverRange ?? listRange ?? .standard }

    /// Inside the pause of a periodic reset (no session, reconnect pending).
    private(set) var isResetting = false
    /// When the 45-minute limit will end the session (for the UI and the
    /// Live Activity); nil when no limit applies.
    private(set) var sessionEndsAt: Date?
    /// When the next periodic reset happens; nil when none applies.
    private(set) var nextResetAt: Date?
    /// "Session limit 12:34" / "Reset in 1:02:03" under the status line.
    private(set) var limitCountdownText: String?

    var sMeterLabel: String {
        guard let dBm = sMeterDBm else { return "—" }
        return SMeter.label(dBm: dBm)
    }

    /// A session exists or a periodic reset will reconnect: the button shows
    /// Disconnect and the connection fields are locked.
    var hasSession: Bool { session != nil || isResetting }

    // MARK: Hooks

    /// Receives every `KiwiAudioBlock` of every session, on the audio
    /// consumer task (off the main actor). For the recorder (Phase 3).
    let audioTap = AudioBlockTap()
    /// Waterfall for the inner display; runs only while audio streams.
    let waterfall = WaterfallController()

    // MARK: Session plumbing

    /// Observed so `hasSession` updates the UI.
    private var session: KiwiSession?
    private let audio = AudioOutput()

    // MARK: Phase 3 (recording, Lock Screen, Live Activity)

    /// nil only if Documents can't be resolved (never in practice).
    private let recorder: Recorder? = {
        guard let directory = try? Recorder.recordingsDirectory() else { return nil }
        return Recorder(directory: directory)
    }()
    private let nowPlaying = NowPlayingController()
    private let liveActivity = LiveActivityController()

    /// The file being written, or nil.
    private(set) var recordingURL: URL?
    /// When the current recording started (Live Activity timer).
    private(set) var recordingStartedAt: Date?
    var isRecording: Bool { recordingURL != nil }
    /// Seconds actually written. Not observed: read it from a `TimelineView`.
    var recordedSeconds: Double { recorder?.recordedSeconds ?? 0 }
    /// Recording can start once streaming and the Kiwi's rate is known.
    var canRecord: Bool { status == .streaming && sampleRate != nil && recorder != nil }

    /// The list/favorite name, else the address as typed.
    var receiverDisplayName: String {
        if let name = settings.receiverName, !name.isEmpty { return name }
        let address = settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
        return address.isEmpty ? "KiwiSDR" : address
    }
    @ObservationIgnored private var currentServer: KiwiServer?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var lastOverflowAt: ContinuousClock.Instant?
    @ObservationIgnored private var tuneSendInFlight = false
    @ObservationIgnored private var tuneDirty = false
    @ObservationIgnored private var dspSendInFlight = false
    @ObservationIgnored private var dspDirty = false
    @ObservationIgnored private var receiverOffsetKHz: Double?
    @ObservationIgnored private var receiverBandwidthHz: Double?
    @ObservationIgnored private var limitState: SessionLimitState?
    private let limitPolicy = SessionLimitPolicy()
    @ObservationIgnored private var resetResumesAt: Date?
    /// When KiwiKit's next automatic reconnect attempt starts.
    @ObservationIgnored private var reconnectDeadline: Date?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?

    private static let legacyVolumeKey = "outputVolume"
    private static let overflowHold: Duration = .seconds(1)
    private static let defaultBandwidthHz: Double = 30_000_000

    init(store: SettingsStore = SettingsStore()) {
        self.store = store
        var loaded = store.load()
        // Phase 1 kept the volume under its own key; move it once.
        let defaults = UserDefaults.standard
        if let legacy = defaults.object(forKey: Self.legacyVolumeKey) as? Double {
            loaded.volume = min(max(legacy, 0), 1)
            store.save(loaded)
            defaults.removeObject(forKey: Self.legacyVolumeKey)
        }
        self.settings = loaded
        let initialHost = Self.credentialHost(for: loaded.address)
        Self.migrateLegacyCredentials(to: initialHost)
        self.credentialsHost = initialHost
        if let initialHost {
            self.hasSavedPassword = Keychain.get(Keychain.Account.password(forHost: initialHost)) != nil
            self.hasSavedExemptionPassword = Keychain.get(Keychain.Account.exemptionPassword(forHost: initialHost)) != nil
        }
        audio.setVolume(Float(min(max(loaded.volume, 0), 1)))
        audio.setFilters(loaded.dsp)
        setUpPhase3()
    }

    private func setUpPhase3() {
        if let recorder {
            // Fed from the audio consumer task, off the main actor; append
            // never blocks.
            audioTap.add { block in
                if recorder.isRecording {
                    recorder.append(block)
                }
            }
            recorder.onError = { [weak self] message in
                // Called on the recorder's queue: hop to the main actor with
                // a strong `let`, not the captured weak reference.
                guard let self else { return }
                Task { @MainActor in
                    self.recordingDidFail(message)
                }
            }
        }
        nowPlaying.configure(
            isActive: { [weak self] in
                self?.hasSession ?? false
            },
            onPlay: { [weak self] in
                guard let self, !self.hasSession else { return }
                Task { await self.connect() }
            },
            onPause: { [weak self] in
                guard let self, self.hasSession else { return }
                Task { await self.disconnect() }
            },
            onNext: { [weak self] in self?.selectAdjacentPreset(+1) },
            onPrevious: { [weak self] in self?.selectAdjacentPreset(-1) }
        )
        // Finish the file if iOS terminates the app while recording (flushes
        // the final M4A fragment / updates the WAV header). Delivered on main.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.stopRecording()
                self.liveActivity.end()
            }
        }
    }

    // MARK: - Connection

    func toggleConnection() async {
        if hasSession {
            await disconnect()
        } else {
            await connect()
        }
    }

    /// Connects with the stored address, per-host passwords, frequency, mode and DSP.
    /// Stops any existing session (or pending periodic reset) first.
    func connect() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        commitCredentials()
        await stopEverything()
        lastError = nil
        statusInfo = nil

        let trimmedAddress = settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = Self.credentialHost(for: trimmedAddress)
        let storedPassword = host.flatMap { Keychain.get(Keychain.Account.password(forHost: $0)) }
        let storedExemption = host.flatMap { Keychain.get(Keychain.Account.exemptionPassword(forHost: $0)) }
        guard let server = KiwiServer(
            address: trimmedAddress,
            password: storedPassword,
            exemptionPassword: storedExemption,
            identityName: settings.identityName
        ) else {
            fail(trimmedAddress.isEmpty
                 ? "Enter the receiver's address, e.g. kiwi.example.net:8073."
                 : "“\(trimmedAddress)” is not a valid receiver address.")
            return
        }

        do {
            try await audio.start()
        } catch {
            fail("Couldn't start audio: \(error.localizedDescription)")
            return
        }

        // A new receiver: forget the previous one's range and limits.
        receiverRange = nil
        receiverOffsetKHz = nil
        receiverBandwidthHz = nil
        currentServer = server
        limitState = SessionLimitState(hasPassword: server.hasPassword)
        await startSession(server: server)
        startLimitLoop()
    }

    /// Connects to a receiver from the public list.
    func connect(to receiver: PublicReceiver) async {
        settings.address = receiver.addressText
        settings.receiverName = receiver.name
        listRange = receiver.frequencyRange
        if !receiver.frequencyRange.contains(settings.frequencyKHz) {
            // E.g. a 2 m transverter Kiwi: start inside its range.
            settings.frequencyKHz = receiver.frequencyRange.clamp(settings.frequencyKHz)
        }
        refreshCredentialState(for: settings.address)
        saveSettings()
        refreshSystemUI()
        await connect()
    }

    /// Connects to a favorite.
    func connect(favorite: FavoriteReceiver) async {
        settings.address = favorite.address
        settings.receiverName = favorite.name
        listRange = nil
        refreshCredentialState(for: settings.address)
        saveSettings()
        refreshSystemUI()
        await connect()
    }

    /// Saves any non-empty draft passwords to the Keychain for the current
    /// address's host. Empty drafts leave existing Keychain entries untouched.
    func commitCredentials() {
        guard let host = Self.credentialHost(for: settings.address) else { return }
        credentialsHost = host
        if !passwordDraft.isEmpty {
            if Keychain.set(passwordDraft, for: Keychain.Account.password(forHost: host)) {
                hasSavedPassword = true
            }
            passwordDraft = ""
        }
        if !exemptionPasswordDraft.isEmpty {
            if Keychain.set(exemptionPasswordDraft, for: Keychain.Account.exemptionPassword(forHost: host)) {
                hasSavedExemptionPassword = true
            }
            exemptionPasswordDraft = ""
        }
    }

    /// Deletes the saved receiver password for the current address's host.
    func clearPassword() {
        passwordDraft = ""
        if let host = Self.credentialHost(for: settings.address) {
            Keychain.delete(Keychain.Account.password(forHost: host))
        }
        hasSavedPassword = false
    }

    /// Deletes the saved time-limit exemption password for the current address's host.
    func clearExemptionPassword() {
        exemptionPasswordDraft = ""
        if let host = Self.credentialHost(for: settings.address) {
            Keychain.delete(Keychain.Account.exemptionPassword(forHost: host))
        }
        hasSavedExemptionPassword = false
    }

    private func refreshCredentialState(for address: String) {
        let host = Self.credentialHost(for: address)
        if host != credentialsHost {
            credentialsHost = host
            passwordDraft = ""
            exemptionPasswordDraft = ""
        }
        if let host {
            hasSavedPassword = Keychain.get(Keychain.Account.password(forHost: host)) != nil
            hasSavedExemptionPassword = Keychain.get(Keychain.Account.exemptionPassword(forHost: host)) != nil
        } else {
            hasSavedPassword = false
            hasSavedExemptionPassword = false
        }
    }

    private static func credentialHost(for address: String) -> String? {
        guard let parsed = KiwiAddress.parse(address) else { return nil }
        return KiwiEndpoint(host: parsed.host, port: parsed.port, useTLS: parsed.useTLS).normalizedHost
    }

    /// One-time migration from legacy global Keychain keys to per-host keys.
    private static func migrateLegacyCredentials(to host: String?) {
        if let legacy = Keychain.get(Keychain.Account.legacyPassword) {
            if let host, !legacy.isEmpty,
               Keychain.get(Keychain.Account.password(forHost: host)) == nil {
                Keychain.set(legacy, for: Keychain.Account.password(forHost: host))
            }
            Keychain.delete(Keychain.Account.legacyPassword)
        }
        if let legacy = Keychain.get(Keychain.Account.legacyExemptionPassword) {
            if let host, !legacy.isEmpty,
               Keychain.get(Keychain.Account.exemptionPassword(forHost: host)) == nil {
                Keychain.set(legacy, for: Keychain.Account.exemptionPassword(forHost: host))
            }
            Keychain.delete(Keychain.Account.legacyExemptionPassword)
        }
    }

    /// Stops the session, audio and any pending periodic reset.
    func disconnect() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await stopEverything()
        lastError = nil
        statusInfo = nil
        setStatus(.idle, text: "Not connected")
    }

    /// Call when the scene becomes active: restarts audio after an
    /// interruption that ended without `.shouldResume`.
    func sceneDidBecomeActive() {
        if session != nil {
            audio.resumeIfNeeded()
        }
    }

    /// Scene phase: the Live Activity sends S-meter-only updates every 5 s
    /// while active, every 30 s otherwise.
    func sceneActivityChanged(isActive: Bool) {
        liveActivity.isAppActive = isActive
        if isActive {
            sceneDidBecomeActive()
        }
    }

    /// Creates a session for `server`, starts its consumers, hands it the
    /// stored tuning and DSP (KiwiSession keeps them for the setup burst),
    /// and connects.
    private func startSession(server: KiwiServer) async {
        var configuration = KiwiSessionConfiguration()
        configuration.compression = settings.compression
        let session = KiwiSession(server: server, configuration: configuration)

        self.session = session
        remoteAddress = nil
        sampleRate = nil
        sMeterDBm = nil
        adcOverflow = false
        lastOverflowAt = nil
        setStatus(.connecting, text: "Connecting to \(server.host)…")
        startConsumers(for: session)

        do {
            try await session.tune(frequencyKHz: settings.frequencyKHz, mode: settings.mode)
        } catch {
            lastError = Self.message(for: error)
        }
        await Self.applyKiwiDSP(settings.dsp, to: session)
        // The user may have disconnected while we were suspended.
        guard self.session === session else { return }
        await session.connect()
    }

    /// Ends everything: limit loop (and with it a pending reset), session, audio.
    private func stopEverything() async {
        // Not on the periodic reset or automatic reconnects (those keep the
        // recording, with a gap, and the Live Activity showing the status).
        stopRecording()
        liveActivity.end()
        limitTask?.cancel()
        limitTask = nil
        isResetting = false
        resetResumesAt = nil
        limitState = nil
        sessionEndsAt = nil
        nextResetAt = nil
        limitCountdownText = nil
        currentServer = nil
        await tearDownSession(stopAudio: true)
    }

    /// Stops the current session. With `stopAudio == false` (periodic reset)
    /// the audio engine keeps running, so the next session re-primes quickly.
    private func tearDownSession(stopAudio: Bool) async {
        let old = session
        session = nil
        // A periodic reset (audio kept running) brings the same receiver
        // back: keep the waterfall's picture and view.
        waterfall.detach(keepView: !stopAudio)
        eventsTask?.cancel()
        audioTask?.cancel()
        eventsTask = nil
        audioTask = nil
        tuneDirty = false
        dspDirty = false
        if let old {
            await old.disconnect()
        }
        if stopAudio {
            audio.stop()
        }
        sMeterDBm = nil
        adcOverflow = false
        queuedAudioSeconds = 0
        remoteAddress = nil
    }

    private func fail(_ message: String) {
        lastError = message
        setStatus(.failed(message), text: "Not connected")
    }

    private func setStatus(_ status: RadioStatus, text: String) {
        guard status != self.status || text != statusText else { return }
        self.status = status
        self.statusText = text
        refreshSystemUI()
    }

    // MARK: - Consumers

    private func startConsumers(for session: KiwiSession) {
        let events = session.events
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event, from: session)
            }
        }

        let audioStream = session.audio
        let output = audio
        let tap = audioTap
        audioTask = Task.detached(priority: .userInitiated) { [weak self] in
            var throttle = MeterThrottle(interval: .milliseconds(100))
            var overflowSinceLastPublish = false
            for await block in audioStream {
                if Task.isCancelled { return }
                // Straight to the audio queue and the tap; no main-actor hop per block.
                tap.deliver(block) // recorder first (non-blocking)
                output.enqueue(block)
                if block.adcOverflow { overflowSinceLastPublish = true }
                guard throttle.shouldPublish(at: ContinuousClock.now) else { continue }
                let reading = MeterReading(
                    dBm: block.rssiDBm,
                    overflow: overflowSinceLastPublish,
                    sampleRate: block.sampleRate,
                    queuedSeconds: output.queuedSeconds
                )
                overflowSinceLastPublish = false
                await self?.apply(reading, from: session)
            }
        }
    }

    private func apply(_ reading: MeterReading, from source: KiwiSession) {
        guard source === session else { return }
        sMeterDBm = reading.dBm
        let now = ContinuousClock.now
        if reading.overflow { lastOverflowAt = now }
        if let last = lastOverflowAt {
            adcOverflow = now - last < Self.overflowHold
        } else {
            adcOverflow = false
        }
        if sampleRate != reading.sampleRate {
            sampleRate = reading.sampleRate
            audio.setFilters(settings.dsp) // re-clamp the bandpass to the new rate
        }
        queuedAudioSeconds = reading.queuedSeconds
        // S-meter: Live Activity only (it throttles meter-only changes).
        liveActivity.update(activityState())
    }

    private func handle(_ event: KiwiEvent, from source: KiwiSession) {
        guard source === session else { return }
        switch event {
        case .stateChanged(let state):
            handle(state, from: source)
        case .error(let error):
            lastError = error.description
        case .frequencyClamped(_, let tunedHz):
            // Only once both limits are known: an intermediate clamp (e.g.
            // bandwidth known, transverter offset not yet) is undone by the
            // session when the offset arrives; handleServerMessage re-clamps.
            if receiverOffsetKHz != nil, receiverBandwidthHz != nil {
                adoptReceiverFrequency(Double(tunedHz) / 1000)
            }
        case .serverMessage(let key, let value):
            handleServerMessage(key: key, value: value)
        }
    }

    private func handleServerMessage(key: String, value: String) {
        let number = Double(value.trimmingCharacters(in: .whitespaces))
        switch key {
        case "freq_offset":
            guard let number, number.isFinite else { return }
            receiverOffsetKHz = number
        case "bandwidth":
            guard let number, number.isFinite, number > 0 else { return }
            receiverBandwidthHz = number
        default:
            return
        }
        let range = FrequencyRange.receiver(
            offsetKHz: receiverOffsetKHz ?? 0,
            bandwidthHz: receiverBandwidthHz ?? Self.defaultBandwidthHz
        )
        if range != receiverRange {
            receiverRange = range
        }
        // With both limits known, keep the stored frequency inside the range
        // (the session clamps the same way, so display and receiver agree).
        if receiverOffsetKHz != nil, receiverBandwidthHz != nil,
           !range.contains(settings.frequencyKHz) {
            adoptReceiverFrequency(range.clamp(settings.frequencyKHz))
            pushTuning()
        }
    }

    /// Stores a frequency the receiver forced (clamping) and says so briefly.
    private func adoptReceiverFrequency(_ kHz: Double) {
        let rounded = (kHz * 1000).rounded() / 1000
        guard rounded != settings.frequencyKHz else { return }
        settings.frequencyKHz = rounded
        saveSettings()
        refreshSystemUI()
        showNotice("Outside this receiver's range; tuned to \(FrequencyMath.display(kHz: rounded)) kHz.")
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, self.notice == text else { return }
            self.notice = nil
        }
    }

    private func handle(_ state: KiwiConnectionState, from source: KiwiSession) {
        switch state {
        case .idle:
            setStatus(.idle, text: "Not connected")
        case .connecting:
            limitState?.markDisconnected()
            setStatus(.connecting, text: "Connecting…")
        case .authenticating:
            setStatus(.connecting, text: "Logging in…")
        case .streaming:
            lastError = nil
            statusInfo = nil
            setStatus(.streaming, text: "Connected")
            limitState?.markConnected(at: Date())
            if !liveActivity.isActive {
                liveActivity.start(receiverName: receiverDisplayName, state: activityState())
            }
            if let server = currentServer {
                waterfall.attach(server: server, tunedKHz: settings.frequencyKHz, settings: settings.waterfall)
            }
            Task { [weak self] in
                let address = await source.remoteAddress
                guard let self, source === self.session else { return }
                self.remoteAddress = address
                // Locality from the connected peer, never from MSG is_local.
                self.limitState?.isLocalReceiver = SessionLimitPolicy.isLocalReceiver(remoteAddress: address)
                self.evaluateLimits()
            }
        case .reconnecting(let attempt, let after):
            limitState?.markDisconnected()
            // Don't let the waterfall retry on its own while audio does; it is
            // re-attached when audio is streaming again.
            waterfall.detach(keepView: true)
            reconnectDeadline = Date().addingTimeInterval(Self.seconds(after))
            let seconds = Int(Self.seconds(after).rounded(.up))
            setStatus(.reconnecting, text: "Reconnecting in \(seconds) s (attempt \(attempt))")
            sMeterDBm = nil
            adcOverflow = false
            lastOverflowAt = nil
        case .disconnected(let reason):
            limitState?.markDisconnected()
            switch reason {
            case .userRequested:
                setStatus(.idle, text: "Not connected")
            case .failed(let error):
                let message = error.description
                Task { [weak self] in
                    guard let self, source === self.session else { return }
                    await self.stopEverything()
                    self.fail(message)
                }
            }
        }
    }

    // MARK: - Session limits

    private func startLimitLoop() {
        limitTask?.cancel()
        limitTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: SessionLimitPolicy.evaluationInterval)
                } catch {
                    return
                }
                guard let self else { return }
                let action = self.evaluateLimits()
                switch action {
                case .keepGoing:
                    break
                case .endSession(let limit):
                    await self.endSessionForLimit(limit)
                    return
                case .periodicReset(let pause):
                    // Runs inside this task: cancelling the loop (user
                    // disconnect / new connect) cancels the pending reconnect.
                    await self.performPeriodicReset(pause: pause)
                    if !self.hasSession { return } // ended by the limit
                }
            }
        }
    }

    /// Updates the countdown and returns what the policy wants now.
    @discardableResult
    private func evaluateLimits() -> SessionLimitAction {
        let now = Date()
        if let resumesAt = resetResumesAt {
            let text = Countdown.text(remaining: resumesAt.timeIntervalSince(now))
            setStatus(.reconnecting, text: "Periodic reset: reconnecting in \(text)")
        }
        guard let state = limitState else {
            sessionEndsAt = nil
            nextResetAt = nil
            limitCountdownText = nil
            return .keepGoing
        }
        let endsAt = limitPolicy.limitDeadline(for: state)
        let resetAt = limitPolicy.nextResetAt(for: state)
        if sessionEndsAt != endsAt {
            sessionEndsAt = endsAt
            refreshSystemUI()
        }
        if nextResetAt != resetAt { nextResetAt = resetAt }
        let text: String?
        if let endsAt {
            text = "Session limit in \(Countdown.text(remaining: endsAt.timeIntervalSince(now)))"
        } else if let resetAt {
            text = "Periodic reset in \(Countdown.text(remaining: resetAt.timeIntervalSince(now)))"
        } else {
            text = nil
        }
        if limitCountdownText != text { limitCountdownText = text }
        return limitPolicy.action(at: now, state: state)
    }

    private func endSessionForLimit(_ limit: Duration) async {
        let minutes = Int((Self.seconds(limit) / 60).rounded())
        let reason = settingsHasPassword
            ? "Session limit reached (\(minutes) min)."
            : "Session limit reached (\(minutes) min without a password)."
        await stopEverything()
        statusInfo = reason
        setStatus(.idle, text: "Not connected")
    }

    private var settingsHasPassword: Bool {
        currentServer?.hasPassword ?? (
            hasSavedPassword || hasSavedExemptionPassword
            || !passwordDraft.isEmpty || !exemptionPasswordDraft.isEmpty
        )
    }

    /// Disconnect, wait `pause`, reconnect to the same server. The limit
    /// state (first-connected time) and the audio engine are kept.
    private func performPeriodicReset(pause: Duration) async {
        guard let server = currentServer, session != nil else { return }
        isResetting = true
        limitState?.markDisconnected()
        await tearDownSession(stopAudio: false)
        let resumesAt = Date().addingTimeInterval(Self.seconds(pause))
        resetResumesAt = resumesAt
        // Sleep in evaluation steps so the countdown updates and the session
        // limit can still end things during the pause.
        while Date() < resumesAt {
            let remaining = resumesAt.timeIntervalSinceNow
            let step = min(remaining, 0.5)
            do {
                try await Task.sleep(for: .milliseconds(max(1, Int(step * 1000))))
            } catch {
                return // cancelled by disconnect()/connect(), which cleaned up
            }
            if case .endSession(let limit) = evaluateLimits() {
                await endSessionForLimit(limit)
                return
            }
        }
        resetResumesAt = nil
        guard isResetting, currentServer == server else { return }
        isResetting = false
        await startSession(server: server)
    }

    // MARK: - Tuning

    func tune(kHz: Double) {
        guard kHz.isFinite else { return }
        let clamped = frequencyRange.clamp(kHz)
        let rounded = (clamped * 1000).rounded() / 1000
        guard rounded != settings.frequencyKHz else { return }
        settings.frequencyKHz = rounded
        saveSettings()
        refreshSystemUI()
        pushTuning()
        waterfall.followTuning(kHz: rounded)
    }

    func setMode(_ mode: KiwiMode) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        saveSettings()
        refreshSystemUI()
        pushTuning()
    }

    func setTuningStep(_ step: TuningStep) {
        guard step != settings.tuningStep else { return }
        settings.tuningStep = step
        saveSettings()
    }

    /// `direction`: +1 up, −1 down, by the current tuning step.
    func step(direction: Int) {
        tune(kHz: FrequencyMath.step(
            settings.frequencyKHz,
            by: settings.tuningStep,
            direction: direction,
            range: frequencyRange
        ))
    }

    /// Quick Tune: frequency only (the mode is kept), as on the desktop.
    func selectPreset(_ preset: QuickTunePreset) {
        tune(kHz: preset.frequencyKHz)
    }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        guard clamped != settings.volume else { return }
        settings.volume = clamped
        audio.setVolume(Float(clamped))
        saveSettings()
    }

    /// Sends the current frequency and mode to the session. Sends are
    /// serialized and coalesced: while one is in flight, further changes only
    /// mark the state dirty and the latest values are sent next.
    private func pushTuning() {
        guard session != nil else { return } // applied on connect
        tuneDirty = true
        guard !tuneSendInFlight else { return }
        tuneSendInFlight = true
        Task { [weak self] in
            guard let self else { return }
            while self.tuneDirty, let session = self.session {
                self.tuneDirty = false
                let kHz = self.settings.frequencyKHz
                let mode = self.settings.mode
                do {
                    try await session.tune(frequencyKHz: kHz, mode: mode)
                } catch let error as KiwiError {
                    self.lastError = error.description
                    if case .invalidParameter = error {
                        // Rejected (outside the receiver's known range while
                        // streaming): show what the receiver is really on.
                        let hz = await session.frequencyHz
                        if session === self.session {
                            self.settings.frequencyKHz = Double(hz) / 1000
                            self.saveSettings()
                            self.refreshSystemUI()
                            self.tuneDirty = false
                        }
                    }
                } catch {
                    self.lastError = Self.message(for: error)
                }
            }
            self.tuneSendInFlight = false
        }
    }

    // MARK: - Quick Tune

    func setPresets(_ presets: [QuickTunePreset]) {
        settings.presets = Array(presets.prefix(QuickTuneFile.maxPresets))
        saveSettings()
    }

    // MARK: - DSP

    /// Stores the DSP settings, applies the local filters at once and sends
    /// the Kiwi-side ones to the session (live while streaming; otherwise the
    /// session keeps them for its setup burst).
    func updateDSP(_ newValue: DSPSettings) {
        var dsp = newValue
        dsp.noiseBlankerGateMicroseconds = min(max(dsp.noiseBlankerGateMicroseconds, 100), 5000)
        dsp.noiseBlankerThreshold = min(max(dsp.noiseBlankerThreshold, 0), 100)
        let old = settings.dsp
        guard dsp != old else { return }
        settings.dsp = dsp
        saveSettings()
        audio.setFilters(dsp)
        let kiwiChanged = dsp.noiseBlanker != old.noiseBlanker
            || dsp.noiseBlankerGateMicroseconds != old.noiseBlankerGateMicroseconds
            || dsp.noiseBlankerThreshold != old.noiseBlankerThreshold
            || dsp.noiseReduction != old.noiseReduction
            || dsp.autoNotch != old.autoNotch
        if kiwiChanged {
            pushKiwiDSP()
        }
    }

    /// Serialized and coalesced like `pushTuning()`.
    private func pushKiwiDSP() {
        guard session != nil else { return } // applied on connect
        dspDirty = true
        guard !dspSendInFlight else { return }
        dspSendInFlight = true
        Task { [weak self] in
            guard let self else { return }
            while self.dspDirty, let session = self.session {
                self.dspDirty = false
                if let message = await Self.applyKiwiDSP(self.settings.dsp, to: session) {
                    self.lastError = message
                }
            }
            self.dspSendInFlight = false
        }
    }

    /// Sends the Kiwi-side DSP settings to `session`. Returns an error message
    /// if the noise blanker values were rejected.
    @discardableResult
    private static func applyKiwiDSP(_ dsp: DSPSettings, to session: KiwiSession) async -> String? {
        var message: String?
        do {
            try await session.setNoiseBlanker(
                enabled: dsp.noiseBlanker,
                gateMicroseconds: dsp.noiseBlankerGateMicroseconds,
                threshold: dsp.noiseBlankerThreshold
            )
        } catch {
            message = Self.message(for: error)
        }
        await session.setNoiseReduction(dsp.noiseReduction)
        await session.setAutoNotch(dsp.autoNotch)
        return message
    }

    // MARK: - Favorites

    func isFavorite(id: String) -> Bool {
        settings.favorites.contains { $0.id == id }
    }

    func addFavorite(_ favorite: FavoriteReceiver) {
        if let index = settings.favorites.firstIndex(where: { $0.id == favorite.id }) {
            settings.favorites[index] = favorite
        } else {
            settings.favorites.append(favorite)
        }
        saveSettings()
    }

    func removeFavorite(id: String) {
        settings.favorites.removeAll { $0.id == id }
        saveSettings()
    }

    func toggleFavorite(_ receiver: PublicReceiver) {
        if isFavorite(id: receiver.id) {
            removeFavorite(id: receiver.id)
        } else {
            addFavorite(FavoriteReceiver(receiver))
        }
    }

    /// Favorite id for the typed address: "manual:<address>".
    var currentAddressFavoriteID: String {
        "manual:" + settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Adds the typed address (with the current receiver name, if any).
    func addCurrentAddressToFavorites() {
        let trimmed = settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let name = settings.receiverName ?? trimmed
        addFavorite(FavoriteReceiver(id: "manual:" + trimmed, name: name, address: trimmed))
    }

    // MARK: - Recording

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    /// Starts a recording at the Kiwi's current rate. Needs `canRecord`.
    func startRecording() {
        guard !isRecording, let recorder, let rate = sampleRate, status == .streaming else { return }
        let format = settings.recordingFormat
        let now = Date()
        let name = RecordingName.make(
            date: now,
            frequencyKHz: settings.frequencyKHz,
            mode: settings.mode,
            receiverName: receiverDisplayName,
            format: format
        )
        do {
            recordingURL = try recorder.start(format: format, fileName: name, sampleRate: rate)
            recordingStartedAt = now
            lastError = nil
        } catch {
            lastError = "Couldn't start recording: \(error.localizedDescription)"
        }
        refreshSystemUI()
    }

    /// Finishes the file (synchronous; flushes the final fragment / header).
    func stopRecording() {
        guard isRecording else { return }
        recorder?.stop()
        recordingURL = nil
        recordingStartedAt = nil
        refreshSystemUI()
    }

    private func recordingDidFail(_ message: String) {
        // The recorder has already stopped itself and kept the partial file.
        recordingURL = nil
        recordingStartedAt = nil
        lastError = message
        refreshSystemUI()
    }

    // MARK: - Lock Screen / Live Activity

    /// Now Playing (title, receiver, playing state) and the Live Activity.
    /// Called on every visible change except the S-meter.
    private func refreshSystemUI() {
        let title = "\(FrequencyMath.display(kHz: settings.frequencyKHz)) kHz \(settings.mode.uiLabel)"
        nowPlaying.update(title: title, subtitle: receiverDisplayName, isPlaying: status == .streaming)
        liveActivity.update(activityState()) // no-op without an activity
    }

    private func activityState() -> KiwiActivityAttributes.ContentState {
        // Constant status text while waiting; the widget counts down to
        // `reconnectAt` itself, so no per-second updates reach ActivityKit.
        let activityStatus: String
        var reconnectAt: Date?
        if isResetting {
            activityStatus = "Periodic reset"
            reconnectAt = resetResumesAt
        } else if status == .reconnecting {
            activityStatus = "Reconnecting"
            reconnectAt = reconnectDeadline
        } else {
            activityStatus = statusText
        }
        return KiwiActivityAttributes.ContentState(
            frequencyText: FrequencyMath.display(kHz: settings.frequencyKHz),
            modeText: settings.mode.uiLabel,
            statusText: activityStatus,
            sMeterLabel: sMeterLabel,
            sMeterFraction: sMeterDBm.map { SMeter.fraction(dBm: $0) } ?? 0,
            isRecording: isRecording,
            recordingStartedAt: recordingStartedAt,
            sessionEndsAt: sessionEndsAt,
            reconnectAt: reconnectAt
        )
    }

    /// `direction` +1 / −1: the next or previous Quick Tune preset, wrapping.
    /// If the current frequency isn't a preset, the nearest one above / below.
    func selectAdjacentPreset(_ direction: Int) {
        let list = Array(settings.presets.prefix(QuickTuneFile.maxPresets))
        guard !list.isEmpty else { return }
        let current = settings.frequencyKHz
        let target: QuickTunePreset
        if let index = list.firstIndex(where: { abs($0.frequencyKHz - current) < 0.0005 }) {
            target = list[((index + direction) % list.count + list.count) % list.count]
        } else {
            let sorted = list.sorted { $0.frequencyKHz < $1.frequencyKHz }
            if direction > 0 {
                target = sorted.first { $0.frequencyKHz > current } ?? sorted[0]
            } else {
                target = sorted.last { $0.frequencyKHz < current } ?? sorted[sorted.count - 1]
            }
        }
        selectPreset(target)
    }

    // MARK: - Persistence

    private func saveSettings() {
        store.save(settings)
    }

    // MARK: - Helpers

    private static func message(for error: any Error) -> String {
        if let kiwiError = error as? KiwiError {
            return kiwiError.description
        }
        return error.localizedDescription
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// One throttled meter update sent from the audio task to the main actor.
private struct MeterReading: Sendable {
    var dBm: Double
    var overflow: Bool
    var sampleRate: Double
    var queuedSeconds: Double
}

/// Fan-out of decoded audio blocks to extra consumers (the recorder in
/// Phase 3). Thread-safe: `deliver(_:)` runs on the audio consumer task, off
/// the main actor, about 6–23 times per second; sinks must be quick and must
/// not block (hand off to their own queue). Sinks are called outside the lock.
final class AudioBlockTap: @unchecked Sendable {
    typealias Sink = @Sendable (KiwiAudioBlock) -> Void

    private let lock = NSLock()
    private var sinks: [UUID: Sink] = [:]

    /// Adds a sink; keep the token to remove it.
    @discardableResult
    func add(_ sink: @escaping Sink) -> UUID {
        let token = UUID()
        lock.lock()
        sinks[token] = sink
        lock.unlock()
        return token
    }

    func remove(_ token: UUID) {
        lock.lock()
        sinks[token] = nil
        lock.unlock()
    }

    func deliver(_ block: KiwiAudioBlock) {
        lock.lock()
        let current = Array(sinks.values)
        lock.unlock()
        for sink in current {
            sink(block)
        }
    }
}
