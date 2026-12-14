import Foundation
import KiwiKit

/// Persisted receiver settings. Passwords are not part of this; the app keeps
/// them in the Keychain.
public struct ReceiverSettings: Codable, Sendable, Equatable {
    /// As typed, e.g. "10.0.99.161:8073".
    public var address: String
    public var identityName: String
    public var compression: Bool
    public var frequencyKHz: Double
    /// `KiwiMode.wireName`.
    public var modeWireName: String
    public var tuningStep: TuningStep
    public var presets: [QuickTunePreset]
    public var favorites: [FavoriteReceiver]
    /// Name shown for the current address (from list/favorite).
    public var receiverName: String?
    public var dsp: DSPSettings
    public var recordingFormat: RecordingFormat
    /// 0...1.
    public var volume: Double
    public var waterfall: WaterfallSettings

    /// All defaults, empty address.
    public init() {
        self.address = ""
        self.identityName = "kiwiremote-ios"
        self.compression = true
        self.frequencyKHz = 10000
        self.modeWireName = KiwiMode.am.wireName
        self.tuningStep = .khz1
        self.presets = QuickTuneFile.defaults
        self.favorites = []
        self.receiverName = nil
        self.dsp = DSPSettings()
        self.recordingFormat = .wav
        self.volume = 0.8
        self.waterfall = WaterfallSettings()
    }

    /// The mode for `modeWireName`, falling back to AM for unknown names.
    public var mode: KiwiMode {
        get { KiwiMode(wireName: modeWireName) ?? .am }
        set { modeWireName = newValue.wireName }
    }

    private enum CodingKeys: String, CodingKey {
        case address
        case identityName
        case compression
        case frequencyKHz
        case modeWireName
        case tuningStep
        case presets
        case favorites
        case receiverName
        case dsp
        case recordingFormat
        case volume
        case waterfall
    }

    /// Tolerant decoding: a missing or unreadable field takes its default, so
    /// adding or changing a field never wipes the rest of the settings.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ReceiverSettings()
        self.address = (try? container.decodeIfPresent(String.self, forKey: .address))
            ?? fallback.address
        self.identityName = (try? container.decodeIfPresent(String.self, forKey: .identityName))
            ?? fallback.identityName
        self.compression = (try? container.decodeIfPresent(Bool.self, forKey: .compression))
            ?? fallback.compression
        self.frequencyKHz = (try? container.decodeIfPresent(Double.self, forKey: .frequencyKHz))
            ?? fallback.frequencyKHz
        self.modeWireName = (try? container.decodeIfPresent(String.self, forKey: .modeWireName))
            ?? fallback.modeWireName
        self.tuningStep = (try? container.decodeIfPresent(TuningStep.self, forKey: .tuningStep))
            ?? fallback.tuningStep
        // Element by element: bad presets are skipped; if none of a
        // non-empty list survive, the defaults are used.
        if let decoded = try? container.decodeIfPresent([Lossy<QuickTunePreset>].self, forKey: .presets) {
            let presets = decoded.compactMap(\.value)
            self.presets = (presets.isEmpty && !decoded.isEmpty) ? fallback.presets : presets
        } else {
            self.presets = fallback.presets
        }
        if let decoded = try? container.decodeIfPresent([Lossy<FavoriteReceiver>].self, forKey: .favorites) {
            self.favorites = decoded.compactMap(\.value)
        } else {
            self.favorites = fallback.favorites
        }
        self.receiverName = (try? container.decodeIfPresent(String.self, forKey: .receiverName))
            ?? fallback.receiverName
        self.dsp = (try? container.decodeIfPresent(DSPSettings.self, forKey: .dsp))
            ?? fallback.dsp
        self.recordingFormat = (try? container.decodeIfPresent(RecordingFormat.self, forKey: .recordingFormat))
            ?? fallback.recordingFormat
        if let volume = try? container.decodeIfPresent(Double.self, forKey: .volume),
           volume >= 0, volume <= 1 {
            self.volume = volume
        } else {
            self.volume = fallback.volume
        }
        self.waterfall = (try? container.decodeIfPresent(WaterfallSettings.self, forKey: .waterfall))
            ?? fallback.waterfall
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(address, forKey: .address)
        try container.encode(identityName, forKey: .identityName)
        try container.encode(compression, forKey: .compression)
        try container.encode(frequencyKHz, forKey: .frequencyKHz)
        try container.encode(modeWireName, forKey: .modeWireName)
        try container.encode(tuningStep, forKey: .tuningStep)
        try container.encode(presets, forKey: .presets)
        try container.encode(favorites, forKey: .favorites)
        try container.encodeIfPresent(receiverName, forKey: .receiverName)
        try container.encode(dsp, forKey: .dsp)
        try container.encode(recordingFormat, forKey: .recordingFormat)
        try container.encode(volume, forKey: .volume)
        try container.encode(waterfall, forKey: .waterfall)
    }
}

/// Decodes one array element, or nil if it is invalid, so one bad element
/// does not fail the whole array.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// UserDefaults-backed store (JSON under one key). Passwords are NOT stored
/// here; the app keeps them in the Keychain.
///
/// `@unchecked Sendable`: the only state is two immutable `let`s, and
/// `UserDefaults` is documented as thread-safe, so sharing the store across
/// concurrency domains is safe.
public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "receiverSettings") {
        self.defaults = defaults
        self.key = key
    }

    /// The stored settings, or defaults if missing or corrupt.
    public func load() -> ReceiverSettings {
        guard let data = defaults.data(forKey: key) else {
            return ReceiverSettings()
        }
        do {
            return try JSONDecoder().decode(ReceiverSettings.self, from: data)
        } catch {
            return ReceiverSettings()
        }
    }

    /// Stores `settings`. Values JSON cannot represent (a non-finite
    /// frequency) leave the stored settings unchanged.
    public func save(_ settings: ReceiverSettings) {
        guard let data = try? JSONEncoder().encode(settings) else {
            return
        }
        defaults.set(data, forKey: key)
    }
}
