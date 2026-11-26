import Foundation

/// Where a connection goes: host, port and TLS.
public struct KiwiEndpoint: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var useTLS: Bool

    public init(host: String, port: Int, useTLS: Bool) {
        self.host = KiwiServer.stripBrackets(host)
        self.port = port
        self.useTLS = useTLS
    }

    public init(_ server: KiwiServer) {
        self.init(host: server.host, port: server.port, useTLS: server.useTLS)
    }

    /// Host lower-cased, brackets and any trailing `.` removed, for comparing.
    public var normalizedHost: String {
        var value = KiwiServer.stripBrackets(host).lowercased()
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }

    /// `[https://]host:port`, the key used for redirect-loop detection.
    public var hopKey: String {
        (useTLS ? "https://" : "") + "\(normalizedHost):\(port)"
    }
}

/// Redirect rules (spec §11.4). Pure functions, so both the transport and
/// the session can use them and they can be unit-tested.
public enum KiwiRedirect {

    /// What to do with a redirect.
    public enum Resolution: Sendable, Equatable {
        /// Connect to this endpoint (keeping password and user name).
        case follow(KiwiEndpoint)
        /// The redirect has no host: retry the current server after the
        /// normal 5 s delay.
        case retryCurrent
        /// Refused; fatal. The text explains why.
        case refuse(String)
    }

    /// Schemes allowed in a redirect.
    static let allowedSchemes: Set<String> = ["http", "https", "ws", "wss"]

    /// Resolves the (already percent-decoded) value of `MSG redirect=`.
    ///
    /// - No host: `.retryCurrent`.
    /// - TLS: from the scheme if present (`https`/`wss`), else unchanged.
    /// - Port: the URL's; else the current port if TLS is unchanged; else
    ///   443 (TLS) or 8073 (plain).
    /// - Security checks per `securityViolation(from:to:hasPassword:)`.
    ///
    /// The spec lists allowed schemes only for HTTP redirects; we apply the
    /// same list here and refuse anything else (defensive choice).
    public static func resolveMessageRedirect(
        _ value: String,
        from current: KiwiEndpoint,
        hasPassword: Bool
    ) -> Resolution {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .retryCurrent }
        // Without "://", URLComponents would read "host:port" as a scheme.
        let parsable = (text.contains("://") || text.hasPrefix("//")) ? text : "//" + text
        guard let components = URLComponents(string: parsable) else {
            return .retryCurrent
        }
        let host = KiwiServer.stripBrackets(components.host ?? "")
        guard !host.isEmpty else { return .retryCurrent }

        var useTLS = current.useTLS
        if let scheme = components.scheme?.lowercased() {
            guard allowedSchemes.contains(scheme) else {
                return .refuse("Redirect to unsupported scheme \"\(scheme)\" refused")
            }
            useTLS = (scheme == "https" || scheme == "wss")
        }
        let port: Int
        if let explicit = components.port {
            port = explicit
        } else if useTLS == current.useTLS {
            port = current.port
        } else {
            port = KiwiServer.defaultPort(useTLS: useTLS)
        }
        let target = KiwiEndpoint(host: host, port: port, useTLS: useTLS)
        if let violation = securityViolation(from: current, to: target, hasPassword: hasPassword) {
            return .refuse(violation)
        }
        return .follow(target)
    }

    /// Resolves an HTTP 301/307/308 `Location` during the upgrade.
    ///
    /// - Scheme must be http/https/ws/wss or absent.
    /// - With a scheme: TLS from the scheme; port = URL's, else 443/80.
    /// - Without: TLS kept; port = URL's, else current.
    /// - Host = URL's, else current.
    public static func resolveHTTPRedirect(
        _ location: URL,
        from current: KiwiEndpoint,
        hasPassword: Bool
    ) -> Resolution {
        let components = URLComponents(url: location, resolvingAgainstBaseURL: true)
        let scheme = components?.scheme?.lowercased()
        var useTLS = current.useTLS
        var port = components?.port ?? current.port
        if let scheme {
            guard allowedSchemes.contains(scheme) else {
                return .refuse("Redirect to unsupported scheme \"\(scheme)\" refused")
            }
            useTLS = (scheme == "https" || scheme == "wss")
            port = components?.port ?? (useTLS ? 443 : 80)
        }
        var host = KiwiServer.stripBrackets(components?.host ?? "")
        if host.isEmpty {
            host = current.host
        }
        let target = KiwiEndpoint(host: host, port: port, useTLS: useTLS)
        if let violation = securityViolation(from: current, to: target, hasPassword: hasPassword) {
            return .refuse(violation)
        }
        return .follow(target)
    }

    /// The two fatal checks: (a) no TLS → plaintext downgrade; (b) with a
    /// password, no change of host (case-insensitive, trailing `.` ignored).
    /// Returns nil when the redirect is allowed.
    ///
    /// Deliberate deviation from the desktop (spec §11.4 refuses a port
    /// change too): a port change on the same host is allowed with a
    /// password. Real servers need it: `*.proxy.kiwisdr.com` answers port 80
    /// with a 307 to the same host on 8073 (spec §13), and a Kiwi's "Next
    /// Kiwi URL redirect" rolls busy listeners to another port on the same
    /// address. The password still never leaves the host the user typed.
    public static func securityViolation(
        from current: KiwiEndpoint,
        to target: KiwiEndpoint,
        hasPassword: Bool
    ) -> String? {
        if current.useTLS && !target.useTLS {
            return "Redirect from TLS to plaintext refused"
        }
        if hasPassword && current.normalizedHost != target.normalizedHost {
            return "Redirect to \(target.normalizedHost):\(target.port) refused because a password is set; connect to it explicitly"
        }
        return nil
    }
}
