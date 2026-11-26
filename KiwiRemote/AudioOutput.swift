import AVFAudio
import Foundation
import KiwiKit
import KiwiRemoteCore

/// Plays the Kiwi's mono Float32 audio through `AVAudioEngine`.
///
/// Graph: `AVAudioPlayerNode` → `mainMixerNode` → output. The player is
/// connected with a mono format at the Kiwi's *actual* sample rate (for
/// example 11998.987 Hz); the mixer converts to the hardware rate.
///
/// ## Thread safety
///
/// `AudioOutput` is `@unchecked Sendable`. All of its mutable state, and every
/// call into `AVAudioEngine`, `AVAudioPlayerNode` and `AVAudioSession`, is
/// confined to one private serial `DispatchQueue` (`queue`):
///
/// - `enqueue(_:)` may be called from any thread or task. It only hops onto
///   the queue with `async`, so the caller (the audio consumer task) never
///   blocks and never touches the main actor.
/// - `start()`, `stop()` run synchronously on the queue (`sync`); call them
///   from the main actor, never from the queue itself.
/// - Notification handlers (interruption, media-services reset, engine
///   configuration change) copy the values they need out of the
///   `Notification` and hop onto the queue with `async`.
/// - Buffer completion handlers run on an internal AVFoundation thread. They
///   touch nothing but `QueuedFrames`, which has its own lock. They never touch
///   main-actor state.
/// - `queuedSeconds` reads `QueuedFrames` under its lock, from any thread.
final class AudioOutput: @unchecked Sendable {

    // MARK: Any-thread state

    private let queue = DispatchQueue(label: "org.jeffreyrandow.KiwiRemote.audio", qos: .userInitiated)
    private let queued = QueuedFrames()
    private let policy: PlaybackBufferPolicy
    private var observers: [any NSObjectProtocol] = []

    // MARK: Queue-confined state (only touched on `queue`)

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    /// Rate of the last stream, used to build the next graph before the first block.
    private var lastSampleRate: Double = 12_000
    /// Between `start()` and `stop()`.
    private var isRunning = false
    /// An audio-session interruption (call, Siri, alarm) is in progress.
    private var isInterrupted = false
    /// The player node has been told to play (primed).
    private var isPlaying = false
    /// Over the maximum: dropping incoming blocks until back under target.
    private var isDropping = false
    private var volume: Float = 1

    init(policy: PlaybackBufferPolicy = PlaybackBufferPolicy()) {
        self.policy = policy
        registerObservers()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Public API

    /// Seconds of audio scheduled on the player but not yet consumed. Any thread.
    var queuedSeconds: Double { queued.seconds }

    /// Activates the audio session and starts the engine. Call from the main
    /// actor. Does nothing if already started.
    func start() throws {
        try queue.sync {
            guard !isRunning else { return }
            try configureAndActivateSession()
            isRunning = true
            isInterrupted = false
            buildEngine(sampleRate: lastSampleRate)
            try startEngineIfNeeded()
        }
    }

    /// Stops playback, tears the engine down and deactivates the session
    /// (letting other apps' audio resume). Call from the main actor.
    func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            isInterrupted = false
            teardownEngine(stopNodes: true)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Queues one block for playback. Any thread; never blocks.
    func enqueue(_ block: KiwiAudioBlock) {
        queue.async { [self] in
            schedule(block)
        }
    }

    /// Output gain, 0...1 (mixer output volume).
    func setVolume(_ value: Float) {
        let clamped = min(max(value, 0), 1)
        queue.async { [self] in
            volume = clamped
            engine?.mainMixerNode.outputVolume = clamped
        }
    }

    /// Restarts the engine if an interruption ended without `.shouldResume`
    /// (or the engine stopped for another reason). Call when the app becomes
    /// active again.
    func resumeIfNeeded() {
        queue.async { [self] in
            guard isRunning else { return }
            let engineStopped = !(engine?.isRunning ?? false)
            guard isInterrupted || engineStopped else { return }
            do {
                try configureAndActivateSession()
                if engine == nil { buildEngine(sampleRate: lastSampleRate) }
                try startEngineIfNeeded()
                isInterrupted = false
            } catch {
                // Still interrupted (e.g. a call is active); try again later.
            }
        }
    }

    // MARK: - Scheduling (queue)

    private func schedule(_ block: KiwiAudioBlock) {
        guard isRunning, !isInterrupted, !block.samples.isEmpty,
              block.sampleRate.isFinite, block.sampleRate > 0,
              let engine, engine.isRunning else { return }

        if let format, abs(format.sampleRate - block.sampleRate) > 1 {
            reconnectPlayer(sampleRate: block.sampleRate)
        }
        guard let player, let format else { return }

        let queuedBefore = queued.seconds
        switch policy.action(queuedSeconds: queuedBefore, isPlaying: isPlaying) {
        case .keepBuffering:
            if isPlaying {
                // Underrun: stop the clock and re-prime up to the target.
                player.pause()
                isPlaying = false
            }
        case .drop:
            // Too much queued (clock drift or a burst after a stall). Rather
            // than unscheduling queued buffers, skip new blocks until the
            // queue drains back under the target.
            isDropping = true
        case .play:
            break
        }
        if isDropping {
            if queuedBefore > policy.targetSeconds { return }
            isDropping = false
        }

        guard let buffer = Self.makeBuffer(block.samples, format: format) else { return }
        let frames = Int(buffer.frameLength)
        let generation = queued.add(frames)
        let counter = queued
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { _ in
            // Internal AVFoundation thread: only the locked counter.
            counter.complete(frames, generation: generation)
        }

        // play() raises an ObjC exception if the engine has stopped (e.g. a
        // configuration change that hasn't been handled yet).
        if !isPlaying, engine.isRunning,
           policy.action(queuedSeconds: queued.seconds, isPlaying: false) == .play {
            player.play()
            isPlaying = true
        }
    }

    private static func makeBuffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let count = samples.count
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channels = buffer.floatChannelData else { return nil }
        let destination = channels[0]
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                destination.update(from: base, count: count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        return buffer
    }

    // MARK: - Engine (queue)

    private func configureAndActivateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Receive-only: .playback never asks for the microphone, so Bluetooth
        // stays in A2DP and route changes keep playing.
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setActive(true)
    }

    private func buildEngine(sampleRate: Double) {
        teardownEngine(stopNodes: true)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
        engine.prepare()
        self.engine = engine
        self.player = player
        self.format = format
        lastSampleRate = sampleRate
        isPlaying = false
        isDropping = false
        queued.reset(sampleRate: sampleRate)
    }

    /// Drops the engine. With `stopNodes == false` (after a media-services
    /// reset) the old objects are released without being called.
    private func teardownEngine(stopNodes: Bool) {
        if stopNodes {
            player?.stop()
            engine?.stop()
            if let engine, let player {
                engine.detach(player)
            }
        }
        engine = nil
        player = nil
        format = nil
        isPlaying = false
        isDropping = false
        queued.reset(sampleRate: lastSampleRate)
    }

    private func startEngineIfNeeded() throws {
        guard let engine, !engine.isRunning else { return }
        try engine.start()
    }

    /// The Kiwi's rate changed by more than 1 Hz: reconnect the player with
    /// the new format and re-prime.
    private func reconnectPlayer(sampleRate: Double) {
        guard let engine, let player,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        player.stop()
        queued.reset(sampleRate: sampleRate)
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        self.format = format
        lastSampleRate = sampleRate
        isPlaying = false
        isDropping = false
    }

    // MARK: - Notifications

    private func registerObservers() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            // Copy plain values out; the Notification is not Sendable.
            let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            guard let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0).contains(.shouldResume)
            let began = type == .began
            self?.queue.async { [weak self] in
                self?.handleInterruption(began: began, shouldResume: shouldResume)
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.handleMediaServicesReset()
            }
        })

        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let source = (note.object as AnyObject?).map { ObjectIdentifier($0) }
            self?.queue.async { [weak self] in
                self?.handleConfigurationChange(engineID: source)
            }
        })
    }

    private func handleInterruption(began: Bool, shouldResume: Bool) {
        guard isRunning else { return }
        if began {
            // The system has already stopped the engine.
            isInterrupted = true
            player?.stop()
            isPlaying = false
            isDropping = false
            queued.reset(sampleRate: lastSampleRate)
        } else if shouldResume {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try startEngineIfNeeded()
                isInterrupted = false
            } catch {
                // Stay interrupted; resumeIfNeeded() retries when the app is active.
            }
        }
        // Ended without .shouldResume: stay silent until resumeIfNeeded().
    }

    private func handleMediaServicesReset() {
        guard isRunning else { return }
        // All AVFoundation audio objects are invalid now: rebuild everything.
        teardownEngine(stopNodes: false)
        do {
            try configureAndActivateSession()
            buildEngine(sampleRate: lastSampleRate)
            try startEngineIfNeeded()
            isInterrupted = false
        } catch {
            isInterrupted = true // retried by resumeIfNeeded()
        }
    }

    private func handleConfigurationChange(engineID: ObjectIdentifier?) {
        guard isRunning, let engine else { return }
        if let engineID, engineID != ObjectIdentifier(engine) { return }
        // The engine stopped itself (output hardware changed, e.g. a
        // different sample rate). Connections are kept; restart and re-prime.
        player?.stop()
        isPlaying = false
        isDropping = false
        queued.reset(sampleRate: lastSampleRate)
        guard !isInterrupted else { return }
        try? startEngineIfNeeded()
    }
}

/// Frames scheduled on the player but not yet consumed. Thread-safe (own
/// lock): written on the audio queue and from AVFoundation's completion
/// thread, read from anywhere. A generation number makes completions of
/// buffers flushed by `stop()` / a reset harmless.
final class QueuedFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var sampleRate: Double = 12_000
    private var generation = 0

    var seconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return sampleRate > 0 ? Double(frames) / sampleRate : 0
    }

    /// Clears the count and starts a new generation.
    func reset(sampleRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        frames = 0
        if sampleRate > 0 { self.sampleRate = sampleRate }
        generation &+= 1
    }

    /// Adds scheduled frames; returns the generation to pass to `complete`.
    func add(_ count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        frames += count
        return generation
    }

    func complete(_ count: Int, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == self.generation else { return }
        frames = max(0, frames - count)
    }
}
