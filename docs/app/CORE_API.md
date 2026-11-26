# KiwiRemoteCore API contract (Phase 1)

Shared contract between the `KiwiRemoteCore` package and the `KiwiRemote` iOS
app. Both sides must match these signatures exactly. Everything is Swift 6
language mode with strict concurrency; every public type is `Sendable`.

Package: `/KiwiRemoteCore` (repo root), product `KiwiRemoteCore`, depends on
the local package `../KiwiKit` (product `KiwiKit`) for `KiwiMode`.
Platforms: `.iOS("27.1")`, `.macOS(.v15)`. Tests: XCTest, target
`KiwiRemoteCoreTests`.

```swift
import Foundation
import KiwiKit

// MARK: Quick Tune

public struct QuickTunePreset: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String          // 1...10 characters after trimming
    public var frequencyKHz: Double  // > 0
    public init(id: UUID = UUID(), name: String, frequencyKHz: Double)
}

public enum QuickTuneFile {
    public static let maxPresets = 15
    public static let maxLabelLength = 10
    /// Desktop-compatible defaults (WWV 2500/5000/10000/15000/20000, CHU 7850,
    /// 80m/40m/30m/20m/17m/15m FT8 3573/7074/10136/14074/18100/21074, etc., ≤ 15).
    public static let defaults: [QuickTunePreset]
    /// Desktop `quicktune.txt` format: one `name, frequency in kHz` per line;
    /// lines starting with `#` (after leading whitespace) and blank lines are
    /// ignored; the name is trimmed and truncated to 10 characters; the
    /// frequency is the text after the LAST comma, trimmed, must be a positive
    /// number; at most 15 presets are kept (extra lines produce one warning).
    /// Invalid lines are skipped with a warning naming the line number.
    public static func parse(_ text: String) -> (presets: [QuickTunePreset], warnings: [String])
    /// Inverse of `parse`: a `# Name, frequency in kHz` header line, then one
    /// `name, kHz` line each, kHz printed without trailing zeros (7074, 7074.5).
    public static func format(_ presets: [QuickTunePreset]) -> String
}

// MARK: S-meter (spec §6.4 presentation)

public enum SMeter {
    public static let minimumDBm: Double = -127
    public static let maximumDBm: Double = -13
    /// 0...1 position on a bar spanning −127…−13 dBm (clamped).
    public static func fraction(dBm: Double) -> Double
    /// "S0"…"S9", or "S9+N" (N = round(dBm + 73)) at or above −73 dBm; plain
    /// "S9" when N rounds to 0. Below S9: S = max(0, 9 + round((dBm + 73) / 6)).
    public static func label(dBm: Double) -> String
}

/// Publishes at most one value per interval (default 100 ms).
public struct MeterThrottle: Sendable {
    public init(interval: Duration = .milliseconds(100))
    /// True if a value seen at `now` should be published (and records it).
    public mutating func shouldPublish(at now: ContinuousClock.Instant) -> Bool
}

// MARK: Frequency

public enum TuningStep: Int, CaseIterable, Sendable, Identifiable, Codable {
    case hz10 = 10, hz100 = 100, khz1 = 1000, khz5 = 5000, khz10 = 10000
    public var id: Int { rawValue }
    public var hz: Int { rawValue }
    public var label: String          // "10 Hz", "100 Hz", "1 kHz", "5 kHz", "10 kHz"
}

public enum FrequencyMath {
    public static let minimumKHz: Double = 1
    public static let maximumKHz: Double = 32_000
    /// Moves to the next grid point of `step` in `direction` (+1 / −1):
    /// 7074.03 kHz up by 100 Hz → 7074.1; down → 7074.0. Result clamped to
    /// minimumKHz...maximumKHz and rounded to whole Hz.
    public static func step(_ kHz: Double, by step: TuningStep, direction: Int) -> Double
    /// Parses user input: "7074", "7074.5", "7,074.5" (thousands commas),
    /// "7.074 MHz", "7.074mhz", "7074 kHz", "7074000 Hz". Returns kHz, or nil
    /// if not a positive finite number or outside minimumKHz...maximumKHz.
    public static func parse(_ text: String) -> Double?
    /// Display text in kHz with 3 decimals and thousands grouping, fixed
    /// (not locale-dependent): 10000 → "10,000.000"; 7074.5 → "7,074.500".
    public static func display(kHz: Double) -> String
}

// MARK: Playback buffer policy

public enum PlaybackAction: Sendable, Equatable {
    /// Not playing yet: keep queuing until `targetSeconds` is buffered.
    case keepBuffering
    /// Enough queued: start (or keep) playing.
    case play
    /// Too much queued (clock drift or a burst): drop this many seconds of
    /// the oldest queued audio, then keep playing.
    case drop(seconds: Double)
}

public struct PlaybackBufferPolicy: Sendable, Equatable {
    public var targetSeconds: Double   // default 0.5
    public var maximumSeconds: Double  // default 1.5
    public init(targetSeconds: Double = 0.5, maximumSeconds: Double = 1.5)
    /// `queuedSeconds`: audio scheduled but not yet played. `isPlaying`:
    /// whether playback is running. An underrun (queuedSeconds == 0 while
    /// playing) returns `.keepBuffering` so playback re-primes.
    /// Over `maximumSeconds` returns `.drop(seconds: queuedSeconds - targetSeconds)`.
    public func action(queuedSeconds: Double, isPlaying: Bool) -> PlaybackAction
}

// MARK: Settings

public struct ReceiverSettings: Codable, Sendable, Equatable {
    public var address: String           // as typed, e.g. "10.0.99.161:8073"
    public var identityName: String      // default "kiwiremote-ios"
    public var compression: Bool         // default true
    public var frequencyKHz: Double      // default 10000
    public var modeWireName: String      // KiwiMode.wireName, default "am"
    public var tuningStep: TuningStep    // default .khz1
    public var presets: [QuickTunePreset]// default QuickTuneFile.defaults
    public init()                        // all defaults, address ""
    public var mode: KiwiMode { get set } // via KiwiMode(wireName:), falls back to .am
}

/// UserDefaults-backed store (JSON under one key). Passwords are NOT stored
/// here; the app keeps them in the Keychain.
public final class SettingsStore: @unchecked Sendable {
    public init(defaults: UserDefaults = .standard, key: String = "receiverSettings")
    public func load() -> ReceiverSettings      // defaults if missing or corrupt
    public func save(_ settings: ReceiverSettings)
}
```
