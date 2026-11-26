import Foundation

/// A control event, delivered through `KiwiSession.events` (never dropped).
/// Audio travels separately on `KiwiSession.audio`.
public enum KiwiEvent: Sendable, Equatable {
    /// The connection state changed.
    case stateChanged(KiwiConnectionState)
    /// An informational server key: `version_maj`, `version_min`,
    /// `bandwidth`, `freq_offset`, `is_local` (raw value, e.g. `4,1,0`; a
    /// server-side hint only, see spec §13), a later `sample_rate` change,
    /// and `redirect` (the new address being followed).
    case serverMessage(key: String, value: String)
    /// The requested frequency is outside the receiver's real range (known
    /// from its `freq_offset` / `bandwidth` messages), so the clamped value
    /// was tuned instead (spec §4.4). The requested frequency is kept; see
    /// `KiwiSession.frequencyHz` and `KiwiSession.tunedFrequencyHz`.
    case frequencyClamped(requestedHz: Int, tunedHz: Int)
    /// An error. If retryable, a `.reconnecting` state follows; if fatal, a
    /// `.disconnected(.failed)` state follows.
    case error(KiwiError)
}

/// Audio from one mono SND frame, delivered through `KiwiSession.audio`.
/// It also carries the frame's S-meter value (`rssiDBm`): there is no
/// separate RSSI event. Frames arrive about 6/s (compressed) or 23/s
/// (uncompressed); throttle the meter display (the desktop shows at most one
/// value per 100 ms).
public struct KiwiAudioBlock: Sendable, Equatable {
    /// Mono samples in -1...1 (Int16 / 32768).
    public var samples: [Float]
    /// The actual input rate from `MSG sample_rate` (spec §8), e.g.
    /// 12001.135. Before `sample_rate` has arrived, the nominal
    /// `audio_rate` is used.
    public var sampleRate: Double
    /// The frame's sequence number.
    public var sequence: UInt32
    /// The frame's S-meter value, dBm.
    public var rssiDBm: Double
    /// The receiver's ADC clipped (flag 0x02).
    public var adcOverflow: Bool

    public init(samples: [Float], sampleRate: Double, sequence: UInt32, rssiDBm: Double, adcOverflow: Bool = false) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.sequence = sequence
        self.rssiDBm = rssiDBm
        self.adcOverflow = adcOverflow
    }
}

/// Connection states (spec §11.3).
public enum KiwiConnectionState: Sendable, Equatable {
    /// Not trying to connect (never connected yet).
    case idle
    /// A connection attempt is opening the WebSocket.
    case connecting
    /// The WebSocket is open and `SET auth` was sent; waiting for
    /// `sample_rate`.
    case authenticating
    /// The setup burst has been sent; audio flows (spec §2.2 "connected").
    case streaming
    /// The link was lost, the server is busy, or a redirect is being followed;
    /// the next attempt starts after `after`. `attempt` counts automatic
    /// reconnects since `connect()`.
    case reconnecting(attempt: Int, after: Duration)
    /// Stopped: by the user, or after a fatal error.
    case disconnected(reason: KiwiDisconnectReason)
}

/// Why the session stopped.
public enum KiwiDisconnectReason: Sendable, Equatable {
    /// `disconnect()` was called.
    case userRequested
    /// A fatal error; no automatic retry.
    case failed(KiwiError)
}

/// Errors reported by the session.
public enum KiwiError: Error, Sendable, Equatable, CustomStringConvertible {
    /// `MSG badp=<code>` with a non-zero code (spec §5.3). Codes 1, 3, 4 are
    /// fatal; 2, 5, 6, 7 and unknown codes are retried after 5 s (§11.3).
    case badPassword(code: Int)
    /// `MSG too_busy`: all channels taken; retried after 15 s.
    case tooBusy
    /// `MSG down`. Fatal.
    case serverDown
    /// `MSG ip_limit=<value>`: daily IP time limit. Fatal. The value is not
    /// interpreted.
    case ipLimit(String)
    /// A redirect was refused (security check, bad scheme, loop, too many).
    /// Fatal.
    case redirected(String)
    /// Network or WebSocket failure. Retried after 5 s.
    case transport(String)
    /// The TCP connection was refused. With TLS requested this is fatal and
    /// usually means the receiver does not offer TLS (https) on that port
    /// (spec §13); without TLS it is retried after 5 s.
    case connectionRefused(tlsRequested: Bool)
    /// TLS certificate or handshake failure. Fatal.
    case tlsFailure(String)
    /// The server sent something unusable. Retried after 5 s.
    case protocolViolation(String)
    /// Nothing received for 10 s (spec §9.3), or the network layer timed
    /// out. Retried after 5 s.
    case timeout
    /// An argument was out of range (frequency, blanker settings). Thrown
    /// by the setters; never ends a connection.
    case invalidParameter(String)

    public var description: String {
        switch self {
        case .badPassword(let code):
            switch code {
            case 1: return "Bad password, or all channels that don't require a password are busy."
            case 2: return "The receiver is still determining its local interface address; try again in a few moments."
            case 3: return "Admin connection not allowed from this IP."
            case 4: return "No admin password set; can only connect from the receiver's local network."
            case 5: return "No multiple connections from the same IP address."
            case 6: return "Database update in progress; try again after one minute."
            case 7: return "Another admin connection is already open."
            default: return "Authentication rejected (badp=\(code))."
            }
        case .tooBusy:
            return "All of the receiver's channels are busy."
        case .serverDown:
            return "The receiver is down."
        case .ipLimit:
            return "Receiver's daily IP time limit exceeded; enter its time-limit exemption password."
        case .redirected(let message):
            return message
        case .transport(let message):
            return message
        case .connectionRefused(let tlsRequested):
            return tlsRequested
                ? "Connection refused. This receiver may not support TLS (https); try without it."
                : "Connection refused by the receiver."

        case .tlsFailure(let message):
            return message
        case .protocolViolation(let message):
            return "Protocol error: \(message)"
        case .timeout:
            return "The receiver stopped responding (timed out)."
        case .invalidParameter(let message):
            return message
        }
    }
}
