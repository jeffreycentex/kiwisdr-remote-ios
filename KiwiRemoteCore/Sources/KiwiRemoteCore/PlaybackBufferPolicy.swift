import Foundation

/// What the audio player should do with its queue.
public enum PlaybackAction: Sendable, Equatable {
    /// Not playing yet: keep queuing until `targetSeconds` is buffered.
    case keepBuffering
    /// Enough queued: start (or keep) playing.
    case play
    /// Too much queued (clock drift or a burst): drop this many seconds of
    /// the oldest queued audio, then keep playing.
    case drop(seconds: Double)
}

/// Jitter-buffer policy for the receiver audio.
public struct PlaybackBufferPolicy: Sendable, Equatable {
    public var targetSeconds: Double
    public var maximumSeconds: Double

    public init(targetSeconds: Double = 0.5, maximumSeconds: Double = 1.5) {
        self.targetSeconds = targetSeconds
        self.maximumSeconds = maximumSeconds
    }

    /// `queuedSeconds`: audio scheduled but not yet played. `isPlaying`:
    /// whether playback is running. An underrun (queuedSeconds == 0 while
    /// playing) returns `.keepBuffering` so playback re-primes.
    /// Over `maximumSeconds` returns `.drop(seconds: queuedSeconds - targetSeconds)`.
    public func action(queuedSeconds: Double, isPlaying: Bool) -> PlaybackAction {
        guard isPlaying else {
            return queuedSeconds >= targetSeconds ? .play : .keepBuffering
        }
        if queuedSeconds <= 0 {
            return .keepBuffering
        }
        if queuedSeconds > maximumSeconds {
            return .drop(seconds: queuedSeconds - targetSeconds)
        }
        return .play
    }
}
