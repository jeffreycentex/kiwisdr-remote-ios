import Foundation

/// The client-side politeness limits of spec §10: a session limit without a
/// password (45 min) and a periodic reset (disconnect, wait 15 s, reconnect
/// every 120 min).
///
/// This is a pure value: it never acts by itself. The app keeps a
/// `SessionLimitState`, updates it when the session reports `.streaming`,
/// evaluates `action(at:state:)` every `evaluationInterval`, and calls
/// `disconnect()` / `connect()` itself.
///
/// The server's own daily IP limit is separate and only arrives as
/// `MSG ip_limit` (fatal `KiwiError.ipLimit`).
public struct SessionLimitPolicy: Sendable, Equatable {

    /// How often the desktop evaluates the timers.
    public static let evaluationInterval: Duration = .milliseconds(500)

    /// Session limit when no password is set. `.zero` disables. Default 45 min.
    public var limitWithoutPassword: Duration
    /// Session limit when a password is set. `.zero` (default) means none.
    public var limitWithPassword: Duration
    /// Periodic reset interval. `.zero` disables. Default 120 min.
    public var resetInterval: Duration
    /// Pause between the reset's disconnect and reconnect. Default 15 s.
    public var resetPause: Duration
    /// No limit and no reset for receivers on loopback, private or
    /// link-local addresses. Default true.
    public var exemptLocalReceivers: Bool
    /// Per-connection override of the limit; wins over everything, including
    /// the local exemption. `.zero` disables the limit. `nil`: no override.
    public var limitOverride: Duration?
    /// Per-connection override of the reset interval; same rules.
    public var resetIntervalOverride: Duration?

    public init(
        limitWithoutPassword: Duration = .seconds(45 * 60),
        limitWithPassword: Duration = .zero,
        resetInterval: Duration = .seconds(120 * 60),
        resetPause: Duration = .seconds(15),
        exemptLocalReceivers: Bool = true,
        limitOverride: Duration? = nil,
        resetIntervalOverride: Duration? = nil
    ) {
        self.limitWithoutPassword = limitWithoutPassword
        self.limitWithPassword = limitWithPassword
        self.resetInterval = resetInterval
        self.resetPause = resetPause
        self.exemptLocalReceivers = exemptLocalReceivers
        self.limitOverride = limitOverride
        self.resetIntervalOverride = resetIntervalOverride
    }

    /// The limit that applies, or nil for none.
    public func effectiveLimit(hasPassword: Bool, isLocalReceiver: Bool) -> Duration? {
        if let override = limitOverride {
            return override > .zero ? override : nil
        }
        if exemptLocalReceivers && isLocalReceiver {
            return nil
        }
        let limit = hasPassword ? limitWithPassword : limitWithoutPassword
        return limit > .zero ? limit : nil
    }

    /// The reset interval that applies, or nil for none.
    public func effectiveResetInterval(isLocalReceiver: Bool) -> Duration? {
        if let override = resetIntervalOverride {
            return override > .zero ? override : nil
        }
        if exemptLocalReceivers && isLocalReceiver {
            return nil
        }
        return resetInterval > .zero ? resetInterval : nil
    }

    /// When the session limit will fire, or nil if none applies or the
    /// session has not connected yet. Counts wall-clock time since the
    /// first connection, through reconnects and reset pauses (spec §10.2,
    /// §12 item 15).
    public func limitDeadline(for state: SessionLimitState) -> Date? {
        guard let first = state.firstConnectedAt,
              let limit = effectiveLimit(hasPassword: state.hasPassword, isLocalReceiver: state.isLocalReceiver) else {
            return nil
        }
        return first.addingTimeInterval(limit.timeInterval)
    }

    /// When the next periodic reset will fire, or nil if none applies or
    /// the session is not currently connected.
    public func nextResetAt(for state: SessionLimitState) -> Date? {
        guard state.isConnected,
              let latest = state.latestConnectedAt,
              let interval = effectiveResetInterval(isLocalReceiver: state.isLocalReceiver) else {
            return nil
        }
        return latest.addingTimeInterval(interval.timeInterval)
    }

    /// What to do at `now`. The limit takes priority over the reset.
    public func action(at now: Date, state: SessionLimitState) -> SessionLimitAction {
        if let deadline = limitDeadline(for: state), now >= deadline,
           let limit = effectiveLimit(hasPassword: state.hasPassword, isLocalReceiver: state.isLocalReceiver) {
            return .endSession(limit: limit)
        }
        if let resetAt = nextResetAt(for: state), now >= resetAt {
            return .periodicReset(pause: resetPause)
        }
        return .keepGoing
    }

    /// True when `action(at:state:)` is not `.keepGoing`.
    public func shouldDisconnect(at now: Date, state: SessionLimitState) -> Bool {
        action(at: now, state: state) != .keepGoing
    }

    // MARK: - Locality

    /// Locality from the connected peer address (`KiwiSession.remoteAddress`).
    /// An unknown address counts as not local, so the limits apply. Never
    /// derive locality from `MSG is_local`: behind a reverse proxy the Kiwi
    /// reports every client as local (spec §13).
    public static func isLocalReceiver(remoteAddress: String?) -> Bool {
        guard let remoteAddress else { return false }
        return isLocalAddress(remoteAddress)
    }

    /// True for loopback (127/8, ::1), private (10/8, 172.16/12,
    /// 192.168/16, fc00::/7) and link-local (169.254/16, fe80::/10)
    /// addresses. IPv4-mapped IPv6 is unwrapped; brackets and an IPv6 zone
    /// suffix (`%en0`) are removed. Host names (not IP literals) return
    /// false: locality is decided from the IP actually connected to.
    public static func isLocalAddress(_ address: String) -> Bool {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        text = KiwiServer.stripBrackets(text)
        if let percent = text.firstIndex(of: "%") {
            text = String(text[text.startIndex..<percent])
        }
        if let v4 = parseIPv4(text) {
            return isLocalIPv4(v4)
        }
        guard let groups = parseIPv6(text) else { return false }
        if groups[0..<5].allSatisfy({ $0 == 0 }) && groups[5] == 0xFFFF {
            let mapped: [UInt8] = [
                UInt8(groups[6] >> 8), UInt8(groups[6] & 0xFF),
                UInt8(groups[7] >> 8), UInt8(groups[7] & 0xFF),
            ]
            return isLocalIPv4(mapped)
        }
        if groups[0..<7].allSatisfy({ $0 == 0 }) && groups[7] == 1 {
            return true
        }
        if groups[0] & 0xFE00 == 0xFC00 {
            return true
        }
        if groups[0] & 0xFFC0 == 0xFE80 {
            return true
        }
        return false
    }

    static func isLocalIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _):
            return true
        case (172, let second) where second & 0xF0 == 16:
            return true
        case (192, 168), (169, 254):
            return true
        default:
            return false
        }
    }

    static func parseIPv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard (1...3).contains(part.count),
                  part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let value = UInt8(part) else {
                return nil
            }
            bytes.append(value)
        }
        return bytes
    }

    static func parseIPv6(_ text: String) -> [UInt16]? {
        guard text.contains(":") else { return nil }
        var head = text
        var tail: [UInt16] = []
        if let lastColon = head.lastIndex(of: ":") {
            let last = head[head.index(after: lastColon)...]
            if last.contains(".") {
                guard let v4 = parseIPv4(String(last)) else { return nil }
                tail = [UInt16(v4[0]) << 8 | UInt16(v4[1]), UInt16(v4[2]) << 8 | UInt16(v4[3])]
                head = String(head[head.startIndex...lastColon])
                if head.hasSuffix(":") && !head.hasSuffix("::") {
                    head.removeLast()
                }
            }
        }
        let halves = head.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }

        func groups(_ part: String) -> [UInt16]? {
            if part.isEmpty { return [] }
            var result: [UInt16] = []
            for group in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(group.count),
                      group.allSatisfy({ $0.isHexDigit }),
                      let value = UInt16(group, radix: 16) else {
                    return nil
                }
                result.append(value)
            }
            return result
        }

        let needed = 8 - tail.count
        guard let first = groups(halves[0]) else { return nil }
        if halves.count == 2 {
            guard let second = groups(halves[1]) else { return nil }
            let fill = needed - first.count - second.count
            guard fill >= 1 else { return nil }
            return first + [UInt16](repeating: 0, count: fill) + second + tail
        }
        guard first.count == needed else { return nil }
        return first + tail
    }
}

/// What the app should do now.
public enum SessionLimitAction: Sendable, Equatable {
    /// Nothing to do; keep going.
    case keepGoing
    /// The session limit was reached: stop any recording, disconnect, do
    /// not reconnect.
    case endSession(limit: Duration)
    /// Periodic reset: disconnect cleanly, wait `pause`, then connect again
    /// (new connection; recording continues).
    case periodicReset(pause: Duration)
}

/// The facts `SessionLimitPolicy` needs. Owned and updated by the app.
public struct SessionLimitState: Sendable, Equatable {
    /// Either password non-empty when connecting (spec §10.3).
    public var hasPassword: Bool
    /// Decided once per session from the connected peer address:
    /// `SessionLimitPolicy.isLocalReceiver(remoteAddress:
    /// session.remoteAddress)`. Not from `MSG is_local`, which only says
    /// what the server believes (a reverse proxy makes every client look
    /// local, spec §13).
    public var isLocalReceiver: Bool
    /// The first time the session reached streaming.
    public var firstConnectedAt: Date?
    /// The latest time the session reached streaming.
    public var latestConnectedAt: Date?
    /// Currently streaming.
    public var isConnected: Bool

    public init(
        hasPassword: Bool,
        isLocalReceiver: Bool = false,
        firstConnectedAt: Date? = nil,
        latestConnectedAt: Date? = nil,
        isConnected: Bool = false
    ) {
        self.hasPassword = hasPassword
        self.isLocalReceiver = isLocalReceiver
        self.firstConnectedAt = firstConnectedAt
        self.latestConnectedAt = latestConnectedAt
        self.isConnected = isConnected
    }

    /// Call when the session reports `.streaming`.
    public mutating func markConnected(at date: Date) {
        if firstConnectedAt == nil {
            firstConnectedAt = date
        }
        latestConnectedAt = date
        isConnected = true
    }

    /// Call when the connection drops or is closed (the session continues).
    public mutating func markDisconnected() {
        isConnected = false
    }
}
