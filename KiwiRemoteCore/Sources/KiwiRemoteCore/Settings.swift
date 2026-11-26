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

    /// All defaults, empty address.
    public init() {
        self.address = ""
        self.identityName = "kiwiremote-ios"
        self.compression = true
        self.frequencyKHz = 10000
        self.modeWireName = KiwiMode.am.wireName
        self.tuningStep = .khz1
        self.presets = QuickTuneFile.defaults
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
        self.presets = (try? container.decodeIfPresent([QuickTunePreset].self, forKey: .presets))
            ?? fallback.presets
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
