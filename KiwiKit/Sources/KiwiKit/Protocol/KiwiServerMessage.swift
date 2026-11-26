/// A server `MSG` message (spec §5.1): a list of `name=value` items.
public struct KiwiServerMessage: Sendable, Equatable {

    /// Keys whose values are percent-encoded on the wire (spec §5.1). Only
    /// these are decoded, and only on demand through `Item.value`.
    public static let percentEncodedKeys: Set<String> = ["redirect", "load_cfg", "extint_list_json"]

    /// One item of the message.
    public struct Item: Sendable, Equatable {
        /// The item name (text before the first `=`).
        public let name: String
        /// The value exactly as received. An item without `=` (a flag such
        /// as `cfg_loaded`) has an empty value.
        public let rawValue: String
        /// True when the item had an `=`.
        public let hasValue: Bool

        public init(name: String, rawValue: String, hasValue: Bool = true) {
            self.name = name
            self.rawValue = rawValue
            self.hasValue = hasValue
        }

        /// The value to use: percent-decoded for `redirect`, `load_cfg` and
        /// `extint_list_json`, raw for every other key. Decoding happens here,
        /// lazily, so large blobs nobody reads are never decoded.
        public var value: String {
            KiwiServerMessage.percentEncodedKeys.contains(name)
                ? KiwiEncoding.percentDecode(rawValue)
                : rawValue
        }

        /// The typed interpretation of this item.
        public var key: KiwiServerKey {
            KiwiServerKey(name: name, rawValue: rawValue)
        }
    }

    /// The items, in wire order. Process them left to right.
    public let items: [Item]

    public init(items: [Item]) {
        self.items = items
    }

    /// Parses a message body (the text after `MSG` and its separator byte).
    /// Items are separated by spaces; empty items are skipped.
    public init(body: String) {
        var items: [Item] = []
        for token in body.split(separator: " ", omittingEmptySubsequences: true) {
            if let equals = token.firstIndex(of: "=") {
                let name = String(token[token.startIndex..<equals])
                let value = String(token[token.index(after: equals)...])
                items.append(Item(name: name, rawValue: value, hasValue: true))
            } else {
                items.append(Item(name: String(token), rawValue: "", hasValue: false))
            }
        }
        self.items = items
    }

    /// Parses a whole WebSocket message starting with `MSG`. Byte 3 is a
    /// separator that is skipped without being checked (spec §12 item 9;
    /// real servers send a space). Returns nil if the tag is not `MSG`.
    public init?(frame bytes: [UInt8]) {
        guard bytes.count >= 3, bytes[0] == 0x4D, bytes[1] == 0x53, bytes[2] == 0x47 else {
            return nil
        }
        if bytes.count > 4 {
            self.init(body: String(decoding: bytes[4...], as: UTF8.self))
        } else {
            self.init(items: [])
        }
    }

    /// The first item named `name`, if any.
    public func item(named name: String) -> Item? {
        items.first { $0.name == name }
    }
}

/// The typed meaning of a `MSG` item (spec §5.2, §5.3).
public enum KiwiServerKey: Sendable, Equatable {
    /// `audio_rate=<int>`: nominal rate; reply `SET AR OK`.
    case audioRate(Int)
    /// `sample_rate=<decimal>`: actual rate; triggers the setup burst.
    case sampleRate(Double)
    /// `bandwidth=<Hz>`: receiver span.
    case bandwidth(Double)
    /// `freq_offset=<kHz>`.
    case frequencyOffset(Double)
    /// `version_maj=<int>`.
    case versionMajor(Int)
    /// `version_min=<int>`.
    case versionMinor(Int)
    /// `badp=<code>`; 0 means OK.
    case badp(Int)
    /// `too_busy=<slots>`; the value may be missing.
    case tooBusy(Int?)
    /// `down`: server not accepting connections.
    case down
    /// `ip_limit=<text>`; the value is not interpreted (§12 item 3).
    case ipLimit(String)
    /// `redirect=<url>`, already percent-decoded.
    case redirect(String)
    /// A key above whose value could not be parsed.
    case malformed(name: String, value: String)
    /// Any other key. Its raw value is kept; nothing is decoded.
    case other(name: String, value: String)

    public init(name: String, rawValue: String) {
        switch name {
        case "audio_rate":
            if let value = Self.parseInt(rawValue), value > 0 {
                self = .audioRate(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "sample_rate":
            if let value = Self.parseDouble(rawValue), value > 0 {
                self = .sampleRate(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "bandwidth":
            if let value = Self.parseDouble(rawValue), value > 0 {
                self = .bandwidth(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "freq_offset":
            if let value = Self.parseDouble(rawValue) {
                self = .frequencyOffset(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "version_maj":
            if let value = Self.parseInt(rawValue) {
                self = .versionMajor(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "version_min":
            if let value = Self.parseInt(rawValue) {
                self = .versionMinor(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "badp":
            if let value = Self.parseInt(rawValue) {
                self = .badp(value)
            } else {
                self = .malformed(name: name, value: rawValue)
            }
        case "too_busy":
            self = .tooBusy(Self.parseInt(rawValue))
        case "down":
            self = .down
        case "ip_limit":
            self = .ipLimit(rawValue)
        case "redirect":
            self = .redirect(KiwiEncoding.percentDecode(rawValue))
        default:
            self = .other(name: name, value: rawValue)
        }
    }

    /// Parses a decimal integer; also accepts a whole-number decimal such as
    /// `12000.0`.
    static func parseInt(_ text: String) -> Int? {
        if let value = Int(text) {
            return value
        }
        if let value = Double(text), value.isFinite, value == value.rounded(),
           abs(value) < 1e15 {
            return Int(value)
        }
        return nil
    }

    /// Parses a finite decimal number (rejects `nan`, `inf`).
    static func parseDouble(_ text: String) -> Double? {
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }
}
