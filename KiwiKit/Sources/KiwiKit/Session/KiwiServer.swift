import Foundation

/// A receiver to connect to, with the user's credentials and name.
///
/// `description` redacts the passwords so the struct can be logged safely
/// (spec §3.4: credentials must not be logged).
public struct KiwiServer: Sendable, Equatable, Hashable {

    /// Default port without TLS.
    public static let defaultPlainPort = 8073
    /// Default port with TLS.
    public static let defaultTLSPort = 443

    /// Host name or IP address, without IPv6 brackets.
    public var host: String
    /// TCP port, 1...65535.
    public var port: Int
    /// `wss://` when true, `ws://` otherwise.
    public var useTLS: Bool
    /// The receiver access password (`p=`).
    public var password: String?
    /// The time-limit exemption password (`ipl=`).
    public var exemptionPassword: String?
    /// The name shown in the Kiwi user list (`ident_user`).
    public var identityName: String

    /// Creates a server. `port` defaults to 443 with TLS and 8073 without.
    /// Brackets around an IPv6 literal are removed.
    public init(
        host: String,
        port: Int? = nil,
        useTLS: Bool = false,
        password: String? = nil,
        exemptionPassword: String? = nil,
        identityName: String = KiwiCommand.defaultIdentity
    ) {
        self.host = KiwiServer.stripBrackets(host.trimmingCharacters(in: .whitespacesAndNewlines))
        self.port = port ?? KiwiServer.defaultPort(useTLS: useTLS)
        self.useTLS = useTLS
        self.password = password
        self.exemptionPassword = exemptionPassword
        self.identityName = identityName
    }

    /// Creates a server from text the user typed (see `KiwiAddress.parse`).
    public init?(
        address: String,
        password: String? = nil,
        exemptionPassword: String? = nil,
        identityName: String = KiwiCommand.defaultIdentity
    ) {
        guard let parsed = KiwiAddress.parse(address) else { return nil }
        self.init(
            host: parsed.host,
            port: parsed.port,
            useTLS: parsed.useTLS,
            password: password,
            exemptionPassword: exemptionPassword,
            identityName: identityName
        )
    }

    /// 443 with TLS, 8073 without.
    public static func defaultPort(useTLS: Bool) -> Int {
        useTLS ? defaultTLSPort : defaultPlainPort
    }

    /// True if either password is non-empty (spec §10.3).
    public var hasPassword: Bool {
        !(password ?? "").isEmpty || !(exemptionPassword ?? "").isEmpty
    }

    /// The `<timestamp>` path component for `date`: whole Unix seconds,
    /// modulo 2^32 (spec §1.2).
    public static func urlTimestamp(for date: Date) -> UInt32 {
        let seconds = date.timeIntervalSince1970.rounded(.down)
        guard seconds.isFinite else { return 0 }
        let limited = min(max(seconds, -9e18), 9e18)
        return UInt32(truncatingIfNeeded: Int64(limited))
    }

    /// The SND URL for a connection attempt made at `timestamp`, e.g.
    /// `ws://kiwi.example.net:8073/1795700000/SND`. Generate a new one for
    /// every attempt. The port is omitted when it is the scheme's default
    /// (443 for `wss`, 80 for `ws`). Returns nil if the host makes an invalid
    /// URL.
    public func url(timestamp: Date) -> URL? {
        url(pathTimestamp: Self.urlTimestamp(for: timestamp))
    }

    /// The SND URL with an explicit path timestamp.
    public func url(pathTimestamp: UInt32) -> URL? {
        url(pathTimestamp: pathTimestamp, stream: .sound)
    }

    /// The URL of `stream` for a connection attempt made at `timestamp`,
    /// e.g. `ws://kiwi.example.net:8073/1795700000/W/F` for the waterfall.
    public func url(timestamp: Date, stream: KiwiStreamKind) -> URL? {
        url(pathTimestamp: Self.urlTimestamp(for: timestamp), stream: stream)
    }

    /// The URL of `stream` with an explicit path timestamp (spec §1.2,
    /// §14.1). Use the same timestamp for the SND and W/F sockets of one
    /// session if convenient; the server does not require it (§14.8).
    public func url(pathTimestamp: UInt32, stream: KiwiStreamKind) -> URL? {
        guard !host.isEmpty, (1...65_535).contains(port) else { return nil }
        let scheme = useTLS ? "wss" : "ws"
        let hostPart = host.contains(":") ? "[\(host)]" : host
        let isDefaultPort = (useTLS && port == 443) || (!useTLS && port == 80)
        let portPart = isDefaultPort ? "" : ":\(port)"
        return URL(string: "\(scheme)://\(hostPart)\(portPart)/\(pathTimestamp)/\(stream.rawValue)")
    }

    static func stripBrackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }
}

/// The stream a WebSocket carries; selects the last URL path component.
public enum KiwiStreamKind: String, Sendable, Equatable, Hashable {
    /// Audio (`SND`).
    case sound = "SND"
    /// Waterfall (`W/F`, slash included; spec §14.1).
    case waterfall = "W/F"
}

extension KiwiServer: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        let scheme = useTLS ? "wss" : "ws"
        let hostPart = host.contains(":") ? "[\(host)]" : host
        let credentials = hasPassword ? " (credentials redacted)" : ""
        return "\(scheme)://\(hostPart):\(port)\(credentials)"
    }

    public var debugDescription: String {
        description
    }
}

/// Host, port and TLS parsed from what the user typed (spec §1.1).
public struct KiwiAddress: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var useTLS: Bool

    public init(host: String, port: Int, useTLS: Bool) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
    }

    /// Parses `host`, `host:port`, `[v6]:port`, optionally prefixed with
    /// `http://`, `https://`, `ws://` or `wss://` (case-insensitive;
    /// `https`/`wss` turn TLS on). Everything from the first `/` after the
    /// prefix is dropped. Without a port: 443 with TLS, 8073 without.
    /// Returns nil for an empty host or a port outside 1...65535.
    public static func parse(_ text: String) -> KiwiAddress? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var useTLS = false
        let lower = rest.lowercased()
        for (prefix, tls) in [("http://", false), ("https://", true), ("ws://", false), ("wss://", true)] {
            if lower.hasPrefix(prefix) {
                rest = String(rest.dropFirst(prefix.count))
                useTLS = tls
                break
            }
        }
        if let slash = rest.firstIndex(of: "/") {
            rest = String(rest[rest.startIndex..<slash])
        }

        var host: String
        var portText: String?
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":") else { return nil }
                portText = String(after.dropFirst())
            }
        } else {
            let colons = rest.filter { $0 == ":" }.count
            if colons == 1, let colon = rest.firstIndex(of: ":") {
                host = String(rest[rest.startIndex..<colon])
                portText = String(rest[rest.index(after: colon)...])
            } else {
                // No colon, or a bare IPv6 literal without brackets: no port.
                host = rest
            }
        }
        host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return nil }

        let port: Int
        if let portText {
            guard let value = Int(portText), (1...65_535).contains(value) else { return nil }
            port = value
        } else {
            port = KiwiServer.defaultPort(useTLS: useTLS)
        }
        return KiwiAddress(host: host, port: port, useTLS: useTLS)
    }
}
