import Foundation
import KiwiKit
import KiwiRemoteCore
import Observation

/// Coarse connection status for the UI.
enum RadioStatus: Equatable {
    case idle
    case connecting
    case streaming
    case reconnecting
    case failed(String)
}

/// The app's single radio model: settings, credentials, the current
/// `KiwiSession` and audio output.
///
/// Threading: everything here is main-actor state. Two consumer tasks run per
/// session:
/// - `eventsTask` (main actor): `session.events` → status, errors.
/// - `audioTask` (detached, off the main actor): `session.audio` → directly
///   into `AudioOutput.enqueue(_:)` (which never blocks), and only throttled
///   meter values (≤ 10/s, via `MeterThrottle`) hop to the main actor.
@MainActor
@Observable
final class RadioController {

    // MARK: Settings (persisted)

    private(set) var settings: ReceiverSettings
    private let store: SettingsStore

    /// Receiver address as typed, e.g. "10.0.99.161:8073".
    var address: String {
        get { settings.address }
        set { settings.address = newValue; saveSettings() }
    }

    /// ADPCM compression for the next connection.
    var compression: Bool {
        get { settings.compression }
        set { settings.compression = newValue; saveSettings() }
    }

    var frequencyKHz: Double { settings.frequencyKHz }
    var mode: KiwiMode { settings.mode }
    var tuningStep: TuningStep { settings.tuningStep }
    var presets: [QuickTunePreset] { settings.presets }

    // MARK: Credentials (Keychain, saved on every change; empty deletes)

    var password: String {
        didSet { Keychain.set(password, for: Keychain.Account.password) }
    }
    var exemptionPassword: String {
        didSet { Keychain.set(exemptionPassword, for: Keychain.Account.exemptionPassword) }
    }

    // MARK: Volume (UserDefaults; not a secret)

    /// Output volume, 0...1.
    var volume: Double {
        get { volumeValue }
        set { setVolume(newValue) }
    }
    private var volumeValue: Double

    // MARK: Published state

    private(set) var status: RadioStatus = .idle
    private(set) var statusText = "Not connected"
    private(set) var lastError: String?
    /// True while connect()/disconnect() is running (debounces the button).
    private(set) var isBusy = false
    private(set) var remoteAddress: String?
    private(set) var sampleRate: Double?
    private(set) var sMeterDBm: Double?
    private(set) var adcOverflow = false
    private(set) var queuedAudioSeconds: Double = 0

    var sMeterLabel: String {
        guard let dBm = sMeterDBm else { return "—" }
        return SMeter.label(dBm: dBm)
    }

    /// A session exists (connecting, streaming or reconnecting).
    var hasSession: Bool { session != nil }

    // MARK: Session plumbing

    /// Observed so `hasSession` updates the UI.
    private var session: KiwiSession?
    private let audio = AudioOutput()
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var lastOverflowAt: ContinuousClock.Instant?
    @ObservationIgnored private var tuneSendInFlight = false
    @ObservationIgnored private var tuneDirty = false

    private static let volumeKey = "outputVolume"
    private static let overflowHold: Duration = .seconds(1)

    init(store: SettingsStore = SettingsStore()) {
        self.store = store
        self.settings = store.load()
        self.password = Keychain.get(Keychain.Account.password) ?? ""
        self.exemptionPassword = Keychain.get(Keychain.Account.exemptionPassword) ?? ""
        let savedVolume = UserDefaults.standard.object(forKey: Self.volumeKey) as? Double
        self.volumeValue = min(max(savedVolume ?? 1, 0), 1)
        audio.setVolume(Float(volumeValue))
    }

    // MARK: - Connection

    func toggleConnection() async {
        if hasSession {
            await disconnect()
        } else {
            await connect()
        }
    }

    /// Connects with the stored address, passwords, frequency and mode.
    /// Disconnects first if a session exists.
    func connect() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        if session != nil {
            await tearDownSession(sendDisconnect: true)
        }
        lastError = nil

        let trimmedAddress = settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let server = KiwiServer(
            address: trimmedAddress,
            password: password.isEmpty ? nil : password,
            exemptionPassword: exemptionPassword.isEmpty ? nil : exemptionPassword,
            identityName: settings.identityName
        ) else {
            fail(trimmedAddress.isEmpty
                 ? "Enter the receiver's address, e.g. kiwi.example.net:8073."
                 : "“\(trimmedAddress)” is not a valid receiver address.")
            return
        }

        var configuration = KiwiSessionConfiguration()
        configuration.compression = settings.compression
        let session = KiwiSession(server: server, configuration: configuration)

        do {
            try audio.start()
        } catch {
            fail("Couldn't start audio: \(error.localizedDescription)")
            return
        }

        self.session = session
        remoteAddress = nil
        sampleRate = nil
        sMeterDBm = nil
        adcOverflow = false
        lastOverflowAt = nil
        setStatus(.connecting, text: "Connecting to \(server.host)…")
        startConsumers(for: session)

        // Stored tuning first, so the setup burst uses it.
        do {
            try await session.tune(frequencyKHz: settings.frequencyKHz, mode: settings.mode)
        } catch {
            lastError = Self.message(for: error)
        }
        // The user may have disconnected while we were suspended.
        guard self.session === session else { return }
        await session.connect()
    }

    /// Stops the session and audio.
    func disconnect() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await tearDownSession(sendDisconnect: true)
        lastError = nil
        setStatus(.idle, text: "Not connected")
    }

    /// Call when the scene becomes active: restarts audio after an
    /// interruption that ended without `.shouldResume`.
    func sceneDidBecomeActive() {
        if session != nil {
            audio.resumeIfNeeded()
        }
    }

    private func tearDownSession(sendDisconnect: Bool) async {
        let old = session
        session = nil
        eventsTask?.cancel()
        audioTask?.cancel()
        eventsTask = nil
        audioTask = nil
        tuneDirty = false
        if sendDisconnect, let old {
            await old.disconnect()
        }
        audio.stop()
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
        self.status = status
        self.statusText = text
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
        audioTask = Task.detached(priority: .userInitiated) { [weak self] in
            var throttle = MeterThrottle(interval: .milliseconds(100))
            var overflowSinceLastPublish = false
            for await block in audioStream {
                if Task.isCancelled { return }
                // Straight to the audio queue; no main-actor hop per block.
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
        if sampleRate != reading.sampleRate { sampleRate = reading.sampleRate }
        queuedAudioSeconds = reading.queuedSeconds
    }

    private func handle(_ event: KiwiEvent, from source: KiwiSession) {
        guard source === session else { return }
        switch event {
        case .stateChanged(let state):
            handle(state, from: source)
        case .error(let error):
            lastError = error.description
        case .frequencyClamped(_, let tunedHz):
            let tuned = FrequencyMath.display(kHz: Double(tunedHz) / 1000)
            lastError = "Outside this receiver's range; tuned to \(tuned) kHz."
        case .serverMessage:
            break
        }
    }

    private func handle(_ state: KiwiConnectionState, from source: KiwiSession) {
        switch state {
        case .idle:
            setStatus(.idle, text: "Not connected")
        case .connecting:
            setStatus(.connecting, text: "Connecting…")
        case .authenticating:
            setStatus(.connecting, text: "Logging in…")
        case .streaming:
            lastError = nil
            setStatus(.streaming, text: "Connected")
            Task { [weak self] in
                let address = await source.remoteAddress
                guard let self, source === self.session else { return }
                self.remoteAddress = address
            }
        case .reconnecting(let attempt, let after):
            let seconds = Int(Self.seconds(after).rounded(.up))
            setStatus(.reconnecting, text: "Reconnecting in \(seconds) s (attempt \(attempt))")
            sMeterDBm = nil
            adcOverflow = false
            lastOverflowAt = nil
        case .disconnected(let reason):
            switch reason {
            case .userRequested:
                setStatus(.idle, text: "Not connected")
            case .failed(let error):
                let message = error.description
                Task { [weak self] in
                    guard let self, source === self.session else { return }
                    await self.tearDownSession(sendDisconnect: false)
                    self.fail(message)
                }
            }
        }
    }

    // MARK: - Tuning

    func tune(kHz: Double) {
        guard kHz.isFinite else { return }
        let clamped = min(max(kHz, FrequencyMath.minimumKHz), FrequencyMath.maximumKHz)
        let rounded = (clamped * 1000).rounded() / 1000
        guard rounded != settings.frequencyKHz else { return }
        settings.frequencyKHz = rounded
        saveSettings()
        pushTuning()
    }

    func setMode(_ mode: KiwiMode) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        saveSettings()
        pushTuning()
    }

    func setTuningStep(_ step: TuningStep) {
        guard step != settings.tuningStep else { return }
        settings.tuningStep = step
        saveSettings()
    }

    /// `direction`: +1 up, −1 down, by the current tuning step.
    func step(direction: Int) {
        tune(kHz: FrequencyMath.step(settings.frequencyKHz, by: settings.tuningStep, direction: direction))
    }

    /// Quick Tune: frequency only (the mode is kept), as on the desktop.
    func selectPreset(_ preset: QuickTunePreset) {
        tune(kHz: preset.frequencyKHz)
    }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        volumeValue = clamped
        audio.setVolume(Float(clamped))
        UserDefaults.standard.set(clamped, forKey: Self.volumeKey)
    }

    /// Sends the current frequency and mode to the session. Sends are
    /// serialized and coalesced: while one is in flight, further changes only
    /// mark the state dirty and the latest values are sent next, so the
    /// receiver always ends on the last value the user chose.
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
