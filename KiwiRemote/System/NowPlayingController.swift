import Foundation
import MediaPlayer

/// Lock Screen / Control Center "Now Playing" info and remote commands
/// (headphone buttons, CarPlay, Bluetooth controls).
///
/// - `configure(...)` registers play, pause, toggle play/pause, next track
///   and previous track. Seeking and skip-interval commands are disabled
///   (the stream is live).
/// - `update(...)` publishes the title (frequency and mode), artist
///   (receiver name), playback rate 1 or 0, and marks the item as a live
///   audio stream.
/// - `clear()` removes the info and the command handlers.
///
/// iOS only shows the info while the app owns the `.playback` audio session
/// (i.e. `AudioOutput` has started at least once); after a disconnect it
/// usually stays visible, paused, until another app plays audio.
///
/// Threading: main actor. MediaPlayer calls command handlers on a thread of
/// its choosing (in practice the main thread, but that isn't documented), so
/// each handler hops to the main actor with a `Task` and returns `.success`
/// immediately.
@MainActor
final class NowPlayingController {
    private var targets: [(command: MPRemoteCommand, token: Any)] = []

    init() {}

    /// Registers the remote command handlers, replacing earlier ones.
    /// `isActive` tells toggle play/pause whether to pause (a session exists)
    /// or play.
    func configure(
        isActive: @escaping @MainActor @Sendable () -> Bool,
        onPlay: @escaping @MainActor @Sendable () -> Void,
        onPause: @escaping @MainActor @Sendable () -> Void,
        onNext: @escaping @MainActor @Sendable () -> Void,
        onPrevious: @escaping @MainActor @Sendable () -> Void
    ) {
        removeTargets()
        let center = MPRemoteCommandCenter.shared()

        add(center.playCommand, onPlay)
        add(center.pauseCommand, onPause)
        add(center.nextTrackCommand, onNext)
        add(center.previousTrackCommand, onPrevious)

        // Toggle decides on the main actor from the controller's state (a
        // session exists, including a periodic-reset pause), not from the
        // published playback rate.
        let toggleToken = center.togglePlayPauseCommand.addTarget { @Sendable (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            Task { @MainActor in
                if isActive() {
                    onPause()
                } else {
                    onPlay()
                }
            }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        targets.append((center.togglePlayPauseCommand, toggleToken))

        // Live stream: no seeking or skipping by time.
        center.changePlaybackPositionCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
    }

    /// `title`: e.g. "10,000.000 kHz AM". `subtitle`: the receiver's name.
    func update(title: String, subtitle: String, isPlaying: Bool) {
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = title
        info[MPMediaItemPropertyArtist] = subtitle
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyIsLiveStream] = true
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Removes the Now Playing info and all command handlers.
    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        removeTargets()
    }

    // MARK: - Helpers

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable () -> Void) {
        // MediaPlayer may call this on any thread: hop, return at once.
        let token = command.addTarget { @Sendable (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            Task { @MainActor in
                action()
            }
            return .success
        }
        command.isEnabled = true
        targets.append((command, token))
    }

    private func removeTargets() {
        for target in targets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = false
        }
        targets.removeAll()
    }
}
