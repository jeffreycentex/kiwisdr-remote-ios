import Foundation

/// The WebSocket I/O a `KiwiSession` needs. Kept behind a protocol so the
/// session can be tested without a network.
///
/// One transport instance carries one connection attempt; the session asks
/// its factory for a new one for every attempt.
public protocol KiwiTransport: Sendable {
    /// Opens the WebSocket. Throws if the upgrade fails.
    func connect(url: URL) async throws
    /// Sends one text frame. The client never sends binary frames.
    func send(text: String) async throws
    /// Waits for the next server message. Binary frames are returned as is;
    /// text frames (if any) return their UTF-8 bytes. Throws when the
    /// connection ends, including after `close()`.
    func receive() async throws -> Data
    /// Closes the connection (WebSocket Close 1001). Safe to call more than
    /// once; a pending `receive()` must then throw.
    func close() async
    /// The numeric IP address of the receiver this transport connected to,
    /// once `connect(url:)` has returned; nil if unknown. Used for the
    /// local-receiver exemption (spec §10.2, §13).
    var remoteAddress: String? { get }
}

/// Errors a transport throws. The session maps them to `KiwiError`.
public enum KiwiTransportError: Error, Sendable, Equatable, CustomStringConvertible {
    /// `send`/`receive` before `connect`, or after `close`.
    case notConnected
    /// The HTTP upgrade did not return 101. Retryable.
    case handshakeFailed(statusCode: Int?, message: String)
    /// Untrusted certificate or failed TLS handshake (also App Transport
    /// Security refusing plaintext). Fatal.
    case tlsFailure(String)
    /// An HTTP redirect was refused (§11.4). Fatal.
    case redirectRefused(String)
    /// The connection closed (server Close frame, EOF, reset). Retryable.
    case closed(code: Int?, reason: String?)
    /// A message exceeded the size limit (§1.4). Retryable.
    case messageTooLarge
    /// The connection or an idle read timed out. Retryable.
    case timedOut
    /// The TCP connection was refused (nothing listening on that port).
    case connectionRefused
    /// Any other failure. Retryable.
    case failed(String)

    public var description: String {
        switch self {
        case .notConnected:
            return "Not connected"
        case .handshakeFailed(let status, let message):
            if let status {
                return "WebSocket handshake failed (HTTP \(status)): \(message)"
            }
            return "WebSocket handshake failed: \(message)"
        case .tlsFailure(let message):
            return "TLS failure: \(message)"
        case .redirectRefused(let message):
            return message
        case .closed(let code, let reason):
            var text = "Server closed the connection"
            if let code { text += " (code \(code))" }
            if let reason, !reason.isEmpty { text += ": \(reason)" }
            return text
        case .messageTooLarge:
            return "Message too large"
        case .timedOut:
            return "Timed out"
        case .connectionRefused:
            return "Connection refused"
        case .failed(let message):
            return message
        }
    }
}
