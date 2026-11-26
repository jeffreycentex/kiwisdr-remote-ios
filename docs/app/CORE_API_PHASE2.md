# KiwiRemoteCore API additions (Phases 2 and 3)

Additions to the existing contract in `CORE_API.md`, which stays valid and
unchanged except where noted ("CHANGED"). Same rules: Swift 6, strict
concurrency, every public type `Sendable`, platforms iOS 27.1 / macOS 15,
XCTest. Signatures must match exactly; the app is written against this file
in parallel.

```swift
import Foundation
import KiwiKit

// MARK: Frequency range (transverter support)

/// An inclusive tuning range in kHz.
public struct FrequencyRange: Sendable, Equatable, Codable {
    public var lowKHz: Double
    public var highKHz: Double
    public init(lowKHz: Double, highKHz: Double)
    /// 1 kHz ... 32 000 kHz (the previous fixed limits).
    public static let standard: FrequencyRange
    /// A receiver's range from its `freq_offset` (kHz) and `bandwidth`
    /// (Hz): offset + max(1 kHz, 0) ... offset + bandwidth / 1000.
    /// E.g. offset 0, bandwidth 30 000 000 → 1...30 000; offset 110 000,
    /// bandwidth 30 000 000 → 110 001...140 000.
    public static func receiver(offsetKHz: Double, bandwidthHz: Double) -> FrequencyRange
    public func contains(_ kHz: Double) -> Bool
    public func clamp(_ kHz: Double) -> Double
}

extension FrequencyMath {
    /// As `step(_:by:direction:)` but clamped to `range`.
    /// The existing three-argument function behaves as `range: .standard`.
    public static func step(_ kHz: Double, by step: TuningStep, direction: Int, range: FrequencyRange) -> Double
    /// As `parse(_:)` but range-checked against `range`.
    /// The existing one-argument function behaves as `range: .standard`.
    public static func parse(_ text: String, range: FrequencyRange) -> Double?
}

// MARK: Public receiver list (docs/app/RECEIVER_LIST.md)

public struct PublicReceiver: Identifiable, Sendable, Equatable, Hashable, Codable {
    public var id: String               // list "id"
    public var name: String
    public var url: String              // as listed
    public var host: String             // from url
    public var port: Int                // from url; 80 (http) / 443 (https) if absent
    public var useTLS: Bool             // url scheme https
    public var location: GeoPoint?      // from "gps"; nil if unparsable or (0, 0)
    public var grid: String?            // "grid", nil if empty
    public var locationText: String     // "loc"
    public var users: Int               // 0 if unparsable
    public var usersMax: Int            // 0 if unparsable
    public var snr: Int?                // first number of "snr"
    public var snrHF: Int?              // second number of "snr", if present
    public var antenna: String
    public var bandLowHz: Int           // "bands" "low-high"; default 0
    public var bandHighHz: Int          // default 30_000_000
    public var frequencyOffsetKHz: Double // "freq_offset"; default 0
    public var softwareVersion: String  // "sw_version"
    public var updated: String          // "updated", raw
    public init(id: String, name: String, url: String, host: String, port: Int, useTLS: Bool,
                location: GeoPoint?, grid: String?, locationText: String, users: Int, usersMax: Int,
                snr: Int?, snrHF: Int?, antenna: String, bandLowHz: Int, bandHighHz: Int,
                frequencyOffsetKHz: Double, softwareVersion: String, updated: String)
    /// users >= usersMax && usersMax > 0. Full receivers may still accept a
    /// listener through the owner's busy-rollover redirect.
    public var isFull: Bool { get }
    /// True if `kHz` (displayed frequency) lies within the bands. The real list
    /// gives transverter bands in DISPLAYED frequencies (e.g. airband Kiwi:
    /// bands 110–142 MHz, offset 110 000 kHz), so the offset is added only
    /// when it is positive and the bands start below it.
    public func covers(frequencyKHz: Double) -> Bool
    /// Text for `KiwiServer(address:)` with an EXPLICIT port, so the desktop
    /// "no port means 8073" rule never applies: "http://host:80",
    /// "https://host:443", IPv6 hosts bracketed.
    public var addressText: String { get }
    /// The receiver's tuning range, for transverter Kiwis.
    public var frequencyRange: FrequencyRange { get }
}

public enum ReceiverListError: Error, Sendable, Equatable {
    case noArray                 // no "[" ... "]" found
    case malformed(String)       // JSON decode failed after cleanup
}

public enum ReceiverListParser {
    /// Parses the kiwisdr_com.js file: the text between the first "[" and the
    /// last "]", with commas that directly precede "]" or "}" outside strings
    /// removed, decoded as an array of string-valued objects. Entries without
    /// an id or a parseable http(s) url are skipped. `generatedAt` is the text
    /// after "File generation timestamp:" in the header comment, if present.
    public static func parse(_ text: String) throws -> (receivers: [PublicReceiver], generatedAt: String?)
}

public struct GeoPoint: Sendable, Equatable, Hashable, Codable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double)
}

public enum Geo {
    /// Great-circle distance in km (haversine, radius 6371.0088 km).
    public static func distanceKm(_ a: GeoPoint, _ b: GeoPoint) -> Double
    /// Center of a Maidenhead square: 2, 4, 6 or 8 characters
    /// (e.g. "EL09", "EL09rq", "EL09rq45"), case-insensitive; nil if invalid.
    public static func point(maidenhead: String) -> GeoPoint?
    /// "29.67, -98.12" or "(29.67, -98.12)" → GeoPoint, range-checked.
    public static func point(latLon text: String) -> GeoPoint?
}

public struct ReceiverQuery: Sendable, Equatable {
    public var origin: GeoPoint?        // sort by distance from here if set
    public var text: String             // case-insensitive match on name, locationText, antenna, grid, host
    public var freeChannelsOnly: Bool   // default false (busy rollover)
    public var minimumSNR: Int          // default 0; receivers with nil snr pass only when 0
    public var frequencyKHz: Double?    // must be covered if set
    public init(origin: GeoPoint? = nil, text: String = "", freeChannelsOnly: Bool = false,
                minimumSNR: Int = 0, frequencyKHz: Double? = nil)
}

public struct RankedReceiver: Identifiable, Sendable, Equatable {
    public var receiver: PublicReceiver
    public var distanceKm: Double?
    public var id: String { get }       // receiver.id
}

public enum ReceiverDirectory {
    /// Filters by the query, then sorts:
    /// - with an origin: distance ascending (receivers without a location
    ///   last), ties broken by free before full, then name;
    /// - without an origin: free before full, then snr descending (nil last),
    ///   then name.
    public static func rank(_ receivers: [PublicReceiver], query: ReceiverQuery) -> [RankedReceiver]
}

public struct ReceiverListCachePolicy: Sendable, Equatable {
    public var minimumInterval: Duration          // default 1 hour
    public var minimumForcedInterval: Duration    // default 5 minutes (pull to refresh)
    public init(minimumInterval: Duration = .seconds(3600), minimumForcedInterval: Duration = .seconds(300))
    /// True if a download should happen now. nil lastFetched → true.
    public func shouldRefresh(lastFetched: Date?, now: Date, force: Bool) -> Bool
}

public struct FavoriteReceiver: Identifiable, Sendable, Equatable, Hashable, Codable {
    public var id: String          // PublicReceiver.id, or "manual:<address>" for typed addresses
    public var name: String
    public var address: String     // explicit-port address text (PublicReceiver.addressText)
    public init(id: String, name: String, address: String)
    public init(_ receiver: PublicReceiver)
}

// MARK: DSP settings

public struct DSPSettings: Sendable, Equatable, Codable {
    // Kiwi-side (sent to the receiver through KiwiSession)
    public var noiseBlanker: Bool               // default false
    public var noiseBlankerGateMicroseconds: Int // default 100
    public var noiseBlankerThreshold: Int       // default 50
    public var noiseReduction: Bool             // default false
    public var autoNotch: Bool                  // default false
    // Local (applied in the app's audio chain)
    public var bandpassEnabled: Bool            // default false
    public var bandpassLowHz: Double            // default 300
    public var bandpassHighHz: Double           // default 2700
    public var notchEnabled: Bool               // default false
    public var notchHz: Double                  // default 1000
    public var notchWidthHz: Double             // default 100
    public init()
    /// Tolerant decoding: any missing/invalid field takes its default.
    public init(from decoder: any Decoder) throws
}

public enum EQMath {
    /// Bandwidth in octaves for a band of `widthHz` centred on `centerHz`:
    /// log2((c + w/2) / (c − w/2)), with w clamped so c − w/2 ≥ 1 Hz;
    /// result clamped to 0.05 ... 5.0 (AVAudioUnitEQ's limits).
    public static func octaves(centerHz: Double, widthHz: Double) -> Double
    /// Clamps the local bandpass to 50 ... (sampleRate / 2 − 50) Hz with
    /// low < high − 100; returns (low, high).
    public static func clampedBandpass(lowHz: Double, highHz: Double, sampleRate: Double) -> (low: Double, high: Double)
}

// MARK: ReceiverSettings additions (CHANGED: new fields, tolerant decoding)

extension ReceiverSettings {
    // Stored properties added to the struct (defaults in init()):
    //   public var favorites: [FavoriteReceiver]      // default []
    //   public var receiverName: String?              // name shown for the current address (from list/favorite), default nil
    //   public var dsp: DSPSettings                    // default DSPSettings()
    //   public var recordingFormat: RecordingFormat    // default .wav
    //   public var volume: Double                      // 0...1, default 0.8
    // Each decodes with its default when missing or invalid; the presets
    // array now decodes element by element (bad elements skipped; empty
    // result after a non-empty input falls back to defaults).
}

// MARK: Recording (Phase 3)

public enum RecordingFormat: String, Sendable, Codable, CaseIterable, Identifiable {
    case wav, m4a
    public var id: String { rawValue }
    public var fileExtension: String { get }   // "wav" / "m4a"
    public var label: String { get }           // "WAV (lossless)" / "M4A (AAC)"
}

public enum RecordingName {
    /// "2026-11-26_143012Z_10000.000kHz_AM_<receiver>.wav": UTC timestamp,
    /// frequency with 3 decimals (no grouping), mode label uppercased
    /// (KiwiMode case name, FMN not nnfm), receiver name sanitized to
    /// [A-Za-z0-9-] with runs of other characters collapsed to "-", trimmed
    /// of "-", at most 32 characters, omitted (with its "_") when empty.
    public static func make(date: Date, frequencyKHz: Double, mode: KiwiMode,
                            receiverName: String?, format: RecordingFormat) -> String
}

// MARK: Session limit countdown

public enum Countdown {
    /// "M:SS" under an hour, "H:MM:SS" from one hour; negative → "0:00".
    /// Rounds remaining time UP to the next second (so 0.2 s shows "0:01").
    public static func text(remaining: TimeInterval) -> String
}
```
