import Foundation

// MARK: Public receiver

/// One entry of the public receiver list (`kiwisdr_com.js`).
public struct PublicReceiver: Identifiable, Sendable, Equatable, Hashable, Codable {
    /// List "id".
    public var id: String
    public var name: String
    /// As listed.
    public var url: String
    /// From url; IPv6 without brackets.
    public var host: String
    /// From url; 80 (http) / 443 (https) if absent.
    public var port: Int
    /// url scheme https.
    public var useTLS: Bool
    /// From "gps"; nil if unparsable or (0, 0).
    public var location: GeoPoint?
    /// "grid", nil if empty.
    public var grid: String?
    /// "loc".
    public var locationText: String
    /// 0 if unparsable.
    public var users: Int
    /// 0 if unparsable.
    public var usersMax: Int
    /// First number of "snr".
    public var snr: Int?
    /// Second number of "snr", if present.
    public var snrHF: Int?
    public var antenna: String
    /// "bands" "low-high"; default 0.
    public var bandLowHz: Int
    /// Default 30_000_000.
    public var bandHighHz: Int
    /// "freq_offset" in kHz; default 0.
    public var frequencyOffsetKHz: Double
    /// "sw_version".
    public var softwareVersion: String
    /// "updated", raw.
    public var updated: String

    public init(id: String, name: String, url: String, host: String, port: Int, useTLS: Bool,
                location: GeoPoint?, grid: String?, locationText: String, users: Int, usersMax: Int,
                snr: Int?, snrHF: Int?, antenna: String, bandLowHz: Int, bandHighHz: Int,
                frequencyOffsetKHz: Double, softwareVersion: String, updated: String) {
        self.id = id
        self.name = name
        self.url = url
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.location = location
        self.grid = grid
        self.locationText = locationText
        self.users = users
        self.usersMax = usersMax
        self.snr = snr
        self.snrHF = snrHF
        self.antenna = antenna
        self.bandLowHz = bandLowHz
        self.bandHighHz = bandHighHz
        self.frequencyOffsetKHz = frequencyOffsetKHz
        self.softwareVersion = softwareVersion
        self.updated = updated
    }

    /// users >= usersMax && usersMax > 0. Full receivers may still accept a
    /// listener through the owner's busy-rollover redirect.
    public var isFull: Bool {
        usersMax > 0 && users >= usersMax
    }

    /// True if `kHz` (displayed frequency) lies within the receiver's bands.
    ///
    /// The list's "bands" are normally already in displayed frequencies:
    /// the real transverter entries list e.g. "110000000-142000000" with a
    /// 110 000 kHz offset. So the offset is only added when the bands lie
    /// below it (a list that gives the baseband range), which is the
    /// contract's "minus the offset" rule; with offset 0 both are the same.
    public func covers(frequencyKHz: Double) -> Bool {
        guard frequencyKHz.isFinite else {
            return false
        }
        let band = displayedBandHz
        let hz = frequencyKHz * 1000
        return hz >= band.low && hz <= band.high
    }

    /// Text for `KiwiServer(address:)` with an EXPLICIT port, so the desktop
    /// "no port means 8073" rule never applies: "http://host:80",
    /// "https://host:443", IPv6 hosts bracketed.
    public var addressText: String {
        let scheme = useTLS ? "https" : "http"
        let hostPart = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(hostPart):\(port)"
    }

    /// The receiver's tuning range, for transverter Kiwis: the displayed
    /// band range (see `covers(frequencyKHz:)`) in kHz, starting no lower
    /// than offset + 1 kHz. Offset 0 with bands 0-30000000 gives 1...30 000.
    public var frequencyRange: FrequencyRange {
        let offset = frequencyOffsetKHz.isFinite ? frequencyOffsetKHz : 0
        let band = displayedBandHz
        let low = max(band.low / 1000, offset + 1)
        let high = band.high / 1000
        guard high >= low else {
            return FrequencyRange.receiver(offsetKHz: offset, bandwidthHz: 30_000_000)
        }
        return FrequencyRange(lowKHz: low, highKHz: high)
    }

    /// The bands in displayed Hz.
    private var displayedBandHz: (low: Double, high: Double) {
        let offsetHz = (frequencyOffsetKHz.isFinite ? frequencyOffsetKHz : 0) * 1000
        let low = Double(bandLowHz)
        let high = Double(bandHighHz)
        if offsetHz > 0 && low < offsetHz {
            // Baseband range: shift by the offset.
            return (low + offsetHz, high + offsetHz)
        }
        return (low, high)
    }
}

// MARK: Parser

public enum ReceiverListError: Error, Sendable, Equatable {
    /// No "[" ... "]" found.
    case noArray
    /// JSON decode failed after cleanup.
    case malformed(String)
}

public enum ReceiverListParser {
    /// Parses the kiwisdr_com.js file: the text between the first "[" and the
    /// last "]", with commas that directly precede "]" or "}" outside strings
    /// removed, decoded as an array of string-valued objects. Entries without
    /// an id or a parseable http(s) url are skipped. `generatedAt` is the text
    /// after "File generation timestamp:" in the header comment, if present.
    public static func parse(_ text: String) throws -> (receivers: [PublicReceiver], generatedAt: String?) {
        let bytes = Array(text.utf8)
        let openBracket = UInt8(ascii: "[")
        let closeBracket = UInt8(ascii: "]")
        guard let start = bytes.firstIndex(of: openBracket),
              let end = bytes.lastIndex(of: closeBracket),
              start < end else {
            throw ReceiverListError.noArray
        }

        let header = String(decoding: bytes[..<start], as: UTF8.self)
        let generatedAt = generationTimestamp(in: header)

        let cleaned = removingTrailingCommas(bytes[start...end])
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(cleaned), options: [])
        } catch {
            throw ReceiverListError.malformed(String(describing: error))
        }
        guard let array = object as? [Any] else {
            throw ReceiverListError.malformed("The list is not an array.")
        }

        var receivers: [PublicReceiver] = []
        receivers.reserveCapacity(array.count)
        for element in array {
            guard let dictionary = element as? [String: Any] else {
                continue
            }
            var fields: [String: String] = [:]
            for (key, value) in dictionary {
                if let string = stringValue(value) {
                    fields[key] = string
                }
            }
            if let entry = makeReceiver(from: fields) {
                receivers.append(entry)
            }
        }
        return (receivers, generatedAt)
    }

    // MARK: Helpers

    /// The text after "File generation timestamp:" to the end of its line.
    static func generationTimestamp(in header: String) -> String? {
        let marker = "File generation timestamp:"
        guard let range = header.range(of: marker) else {
            return nil
        }
        let rest = header[range.upperBound...]
        let line = rest.prefix(while: { !$0.isNewline })
        let value = line.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// Removes commas that are followed (after optional whitespace) by "]"
    /// or "}", outside JSON strings. A small state machine tracks whether the
    /// scanner is inside a string, honouring backslash escapes.
    static func removingTrailingCommas(_ input: ArraySlice<UInt8>) -> [UInt8] {
        let quote = UInt8(ascii: "\"")
        let backslash = UInt8(ascii: "\\")
        let comma = UInt8(ascii: ",")
        let closeBracket = UInt8(ascii: "]")
        let closeBrace = UInt8(ascii: "}")

        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var inString = false
        var escaped = false

        for byte in input {
            if inString {
                output.append(byte)
                if escaped {
                    escaped = false
                } else if byte == backslash {
                    escaped = true
                } else if byte == quote {
                    inString = false
                }
                continue
            }
            switch byte {
            case quote:
                inString = true
                output.append(byte)
            case closeBracket, closeBrace:
                // Look back over whitespace for a comma to drop.
                var index = output.count - 1
                while index >= 0 && isJSONWhitespace(output[index]) {
                    index -= 1
                }
                if index >= 0 && output[index] == comma {
                    output.remove(at: index)
                }
                output.append(byte)
            default:
                output.append(byte)
            }
        }
        return output
    }

    private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// Strings as they are; numbers (and booleans, which JSONSerialization
    /// also returns as NSNumber on Apple platforms) as their NSNumber text;
    /// null, arrays and objects nil.
    private static func stringValue(_ value: Any) -> String? {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        if let bool = value as? Bool {
            return bool ? "1" : "0"
        }
        return nil
    }

    /// Builds a receiver from string fields; nil without an id or a usable url.
    static func makeReceiver(from fields: [String: String]) -> PublicReceiver? {
        func field(_ key: String) -> String {
            (fields[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let id = field("id")
        guard !id.isEmpty else {
            return nil
        }
        let url = field("url")
        guard let endpoint = parseURL(url) else {
            return nil
        }

        var location = Geo.point(latLon: field("gps"))
        if let point = location, point.latitude == 0, point.longitude == 0 {
            location = nil
        }

        let grid = field("grid")

        let snrParts = field("snr")
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0) }
        let snr = snrParts.first.flatMap { parseInt($0) }
        let snrHF = snrParts.count >= 2 ? parseInt(snrParts[1]) : nil

        var bandLow = 0
        var bandHigh = 30_000_000
        if let bands = parseBands(field("bands")) {
            bandLow = bands.low
            bandHigh = bands.high
        }

        let offsetText = field("freq_offset")
        var offset: Double = 0
        if let value = Double(offsetText), value.isFinite {
            offset = value
        }

        var name = field("name")
        if name.isEmpty {
            name = endpoint.host
        }

        return PublicReceiver(
            id: id,
            name: name,
            url: url,
            host: endpoint.host,
            port: endpoint.port,
            useTLS: endpoint.useTLS,
            location: location,
            grid: grid.isEmpty ? nil : grid,
            locationText: field("loc"),
            users: parseInt(field("users")) ?? 0,
            usersMax: parseInt(field("users_max")) ?? 0,
            snr: snr,
            snrHF: snrHF,
            antenna: field("antenna"),
            bandLowHz: bandLow,
            bandHighHz: bandHigh,
            frequencyOffsetKHz: offset,
            softwareVersion: field("sw_version"),
            updated: field("updated")
        )
    }

    /// http(s) URL → host (no brackets), port (default 80 / 443), TLS.
    static func parseURL(_ text: String) -> (host: String, port: Int, useTLS: Bool)? {
        guard !text.isEmpty, let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        let useTLS: Bool
        switch scheme {
        case "http": useTLS = false
        case "https": useTLS = true
        default: return nil
        }
        guard var host = components.host?.trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty else {
            return nil
        }
        let port = components.port ?? (useTLS ? 443 : 80)
        guard (1...65_535).contains(port) else {
            return nil
        }
        return (host, port, useTLS)
    }

    /// "low-high" in Hz; nil if either side is unparsable or low > high.
    static func parseBands(_ text: String) -> (low: Int, high: Int)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Split at the first "-" after the first character (a leading "-"
        // would be a sign, which the list never uses but costs nothing).
        guard trimmed.count >= 3,
              let dash = trimmed.dropFirst().firstIndex(of: "-") else {
            return nil
        }
        guard let low = parseInt(String(trimmed[trimmed.startIndex..<dash])),
              let high = parseInt(String(trimmed[trimmed.index(after: dash)...])),
              low <= high else {
            return nil
        }
        return (low, high)
    }

    /// An integer, tolerating whitespace and a decimal value (rounded).
    static func parseInt(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed) {
            return value
        }
        guard let value = Double(trimmed), value.isFinite, abs(value) < 1e15 else {
            return nil
        }
        return Int(value.rounded())
    }
}

// MARK: Directory (filter and sort)

public struct ReceiverQuery: Sendable, Equatable {
    /// Sort by distance from here if set.
    public var origin: GeoPoint?
    /// Case-insensitive match on name, locationText, antenna, grid, host.
    public var text: String
    /// Default false (busy rollover).
    public var freeChannelsOnly: Bool
    /// Default 0; receivers with nil snr pass only when 0.
    public var minimumSNR: Int
    /// Must be covered if set.
    public var frequencyKHz: Double?

    public init(origin: GeoPoint? = nil, text: String = "", freeChannelsOnly: Bool = false,
                minimumSNR: Int = 0, frequencyKHz: Double? = nil) {
        self.origin = origin
        self.text = text
        self.freeChannelsOnly = freeChannelsOnly
        self.minimumSNR = minimumSNR
        self.frequencyKHz = frequencyKHz
    }
}

public struct RankedReceiver: Identifiable, Sendable, Equatable {
    public var receiver: PublicReceiver
    public var distanceKm: Double?

    public init(receiver: PublicReceiver, distanceKm: Double?) {
        self.receiver = receiver
        self.distanceKm = distanceKm
    }

    /// `receiver.id`.
    public var id: String {
        receiver.id
    }
}

public enum ReceiverDirectory {
    /// Filters by the query, then sorts:
    /// - with an origin: distance ascending (receivers without a location
    ///   last), ties broken by free before full, then name;
    /// - without an origin: free before full, then snr descending (nil last),
    ///   then name.
    /// Remaining ties are broken by id so the order is deterministic.
    public static func rank(_ receivers: [PublicReceiver], query: ReceiverQuery) -> [RankedReceiver] {
        let needle = query.text.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = receivers.filter { receiver in
            if query.freeChannelsOnly && receiver.isFull {
                return false
            }
            if query.minimumSNR > 0 {
                guard let snr = receiver.snr, snr >= query.minimumSNR else {
                    return false
                }
            }
            if let frequency = query.frequencyKHz, !receiver.covers(frequencyKHz: frequency) {
                return false
            }
            if !needle.isEmpty && !matches(receiver, needle) {
                return false
            }
            return true
        }

        let ranked = filtered.map { receiver -> RankedReceiver in
            var distance: Double?
            if let origin = query.origin, let location = receiver.location {
                distance = Geo.distanceKm(origin, location)
            }
            return RankedReceiver(receiver: receiver, distanceKm: distance)
        }

        if query.origin != nil {
            return ranked.sorted { a, b in
                switch (a.distanceKm, b.distanceKm) {
                case let (da?, db?) where da != db:
                    return da < db
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    return tieBreak(a.receiver, b.receiver, bySNR: false)
                }
            }
        }
        return ranked.sorted { tieBreak($0.receiver, $1.receiver, bySNR: true) }
    }

    /// Free before full, then (optionally) snr descending with nil last,
    /// then name (case-insensitive), then id.
    private static func tieBreak(_ a: PublicReceiver, _ b: PublicReceiver, bySNR: Bool) -> Bool {
        if a.isFull != b.isFull {
            return !a.isFull
        }
        if bySNR {
            switch (a.snr, b.snr) {
            case let (sa?, sb?) where sa != sb:
                return sa > sb
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                break
            }
        }
        let order = a.name.caseInsensitiveCompare(b.name)
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return a.id < b.id
    }

    private static func matches(_ receiver: PublicReceiver, _ needle: String) -> Bool {
        let haystacks = [receiver.name, receiver.locationText, receiver.antenna,
                         receiver.grid ?? "", receiver.host]
        return haystacks.contains { $0.range(of: needle, options: .caseInsensitive) != nil }
    }
}

// MARK: Cache policy

public struct ReceiverListCachePolicy: Sendable, Equatable {
    /// Default 1 hour.
    public var minimumInterval: Duration
    /// Default 5 minutes (pull to refresh).
    public var minimumForcedInterval: Duration

    public init(minimumInterval: Duration = .seconds(3600), minimumForcedInterval: Duration = .seconds(300)) {
        self.minimumInterval = minimumInterval
        self.minimumForcedInterval = minimumForcedInterval
    }

    /// True if a download should happen now. nil lastFetched → true. A
    /// `lastFetched` in the future (the clock moved back) also gives true,
    /// so a wrong timestamp cannot block refreshing forever.
    public func shouldRefresh(lastFetched: Date?, now: Date, force: Bool) -> Bool {
        guard let lastFetched else {
            return true
        }
        let elapsed = now.timeIntervalSince(lastFetched)
        if elapsed < 0 {
            return true
        }
        let interval = force ? minimumForcedInterval : minimumInterval
        return elapsed >= Self.seconds(interval)
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

// MARK: Favorites

public struct FavoriteReceiver: Identifiable, Sendable, Equatable, Hashable, Codable {
    /// PublicReceiver.id, or "manual:<address>" for typed addresses.
    public var id: String
    public var name: String
    /// Explicit-port address text (PublicReceiver.addressText).
    public var address: String

    public init(id: String, name: String, address: String) {
        self.id = id
        self.name = name
        self.address = address
    }

    public init(_ receiver: PublicReceiver) {
        self.init(id: receiver.id, name: receiver.name, address: receiver.addressText)
    }
}
