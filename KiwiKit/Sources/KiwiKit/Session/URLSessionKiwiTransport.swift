import Foundation

/// `KiwiTransport` on `URLSessionWebSocketTask`.
///
/// - TLS is verified by the system against its trust store with SNI (the
///   URLSession default). Any TLS failure maps to `.tlsFailure` (fatal).
/// - Client text frames are masked by URLSession, as RFC 6455 requires.
/// - `maximumMessageSize` is 1 MiB (spec §1.4). Real servers send config
///   blobs of ~20-47 KB in single frames, well inside this. The desktop's
///   additional "1024 or more fragments" limit cannot be set on URLSession;
///   the size limit is the effective guard.
/// - `close()` sends Close 1001 (Going Away) and lets URLSession finish the
///   closing handshake in the background instead of waiting up to 0.5 s.
///
/// Spec §12 item 13 (uncertain): URLSession adds its own handshake headers
/// (`User-Agent`, possibly `Origin` or `Sec-WebSocket-Extensions:
/// permessage-deflate`, `Host` without `:443` for TLS on 443), which the
/// desktop never sends. Expected to be harmless but unverified; if a Kiwi
/// rejects the upgrade, `handshakeFailed` carries the HTTP status so it can be
/// diagnosed. URLSession does not let us remove the deflate offer.
///
/// `remoteAddress`: URLSession does not expose the peer address of an open
/// WebSocket (task metrics arrive only when the task ends). After the
/// upgrade, the final host is resolved again with `getaddrinfo` (see
/// `KiwiHostResolver`); once metrics arrive, their address is preferred.
///
/// Errors: `URLError.timedOut` (also the idle timeout from
/// `timeoutIntervalForRequest`) maps to `.timedOut`; `cannotConnectToHost`
/// or POSIX `ECONNREFUSED` maps to `.connectionRefused`.
///
/// HTTP redirects during the upgrade (§11.4): if URLSession reports them
/// through `willPerformHTTPRedirection`, the delegate applies the spec's
/// checks (scheme, TLS downgrade, password + host change, loop, more
/// than 5 hops) and refuses with `.redirectRefused`. Whether
/// `URLSessionWebSocketTask` calls that delegate method for the upgrade
/// request is not verified.
public final class URLSessionKiwiTransport: KiwiTransport, @unchecked Sendable {

    /// 1 MiB (spec §1.4).
    public static let maximumMessageSize = 1_048_576

    private let server: KiwiServer
    private let connectTimeout: TimeInterval
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var delegate: SocketDelegate?
    private var resolvedAddress: String?

    /// - Parameters:
    ///   - server: Used for the redirect security checks (host, port, TLS,
    ///     whether a password is set).
    ///   - connectTimeout: Handshake timeout, seconds (spec: 10 s).
    public init(server: KiwiServer, connectTimeout: TimeInterval = 10) {
        self.server = server
        self.connectTimeout = connectTimeout
    }

    deinit {
        session?.invalidateAndCancel()
    }

    public func connect(url: URL) async throws {
        let delegate = SocketDelegate(start: KiwiEndpoint(server), hasPassword: server.hasPassword)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = connectTimeout
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.timeoutInterval = connectTimeout
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = Self.maximumMessageSize

        lock.withLock {
            self.session = session
            self.task = task
            self.delegate = delegate
        }

        let box = TaskBox(task)
        try await withTaskCancellationHandler {
            try await delegate.waitForOpen(resuming: task)
        } onCancel: {
            box.task.cancel(with: .goingAway, reason: nil)
        }

        let host = delegate.finalHost
        let address = await Task.detached(priority: .utility) {
            KiwiHostResolver.firstNumericAddress(for: host)
        }.value
        lock.withLock {
            self.resolvedAddress = address
        }
    }

    public var remoteAddress: String? {
        let delegate: SocketDelegate? = lock.withLock { self.delegate }
        if let measured = delegate?.measuredRemoteAddress {
            return measured
        }
        return lock.withLock { self.resolvedAddress }
    }

    public func send(text: String) async throws {
        guard let pair = currentTask() else {
            throw KiwiTransportError.notConnected
        }
        let (task, delegate) = pair
        do {
            try await task.send(.string(text))
        } catch {
            throw delegate.transportError(for: error, task: task)
        }
    }

    public func receive() async throws -> Data {
        guard let pair = currentTask() else {
            throw KiwiTransportError.notConnected
        }
        let (task, delegate) = pair
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await task.receive()
        } catch {
            throw delegate.transportError(for: error, task: task)
        }
        switch message {
        case .data(let data):
            return data
        case .string(let text):
            // Spec §12 item 10: accept text frames too.
            return Data(text.utf8)
        @unknown default:
            throw KiwiTransportError.failed("Unsupported WebSocket message")
        }
    }

    public func close() async {
        let (task, session): (URLSessionWebSocketTask?, URLSession?) = lock.withLock {
            let pair = (self.task, self.session)
            self.task = nil
            self.session = nil
            return pair
        }
        task?.cancel(with: .goingAway, reason: nil)
        // Lets the close handshake finish, then releases the delegate.
        session?.finishTasksAndInvalidate()
    }

    private func currentTask() -> (URLSessionWebSocketTask, SocketDelegate)? {
        lock.withLock {
            guard let task = self.task, let delegate = self.delegate else { return nil }
            return (task, delegate)
        }
    }
}

/// Lets a `URLSessionWebSocketTask` be captured in a `@Sendable` closure
/// without relying on the SDK's Sendable annotation of `URLSessionTask`.
private final class TaskBox: @unchecked Sendable {
    let task: URLSessionWebSocketTask

    init(_ task: URLSessionWebSocketTask) {
        self.task = task
    }
}

/// URLSession delegate: reports the upgrade result, records close codes and
/// applies the redirect rules.
final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {

    private let lock = NSLock()
    private let hasPassword: Bool
    private var openContinuation: CheckedContinuation<Void, any Error>?
    private var opened = false
    private var failure: KiwiTransportError?
    private var closeCode: Int?
    private var closeReason: String?
    private var redirectRefusal: String?
    private var currentEndpoint: KiwiEndpoint
    private var visitedHops: Set<String>
    private var hopCount = 0
    private var metricsAddress: String?

    static let maximumRedirects = 5

    private enum EarlyOpenResult {
        case opened
        case failed(KiwiTransportError)
        case pending
    }

    init(start: KiwiEndpoint, hasPassword: Bool) {
        self.currentEndpoint = start
        self.visitedHops = [start.hopKey]
        self.hasPassword = hasPassword
        super.init()
    }

    /// The host finally connected to (after any followed HTTP redirect).
    var finalHost: String {
        lock.withLock { self.currentEndpoint.host }
    }

    /// The peer address from task metrics, once URLSession delivers them.
    var measuredRemoteAddress: String? {
        lock.withLock { self.metricsAddress }
    }

    /// Resumes `task` and waits until the upgrade succeeds or fails.
    func waitForOpen(resuming task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let early: EarlyOpenResult = self.lock.withLock {
                if self.opened { return .opened }
                if let failure = self.failure { return .failed(failure) }
                self.openContinuation = continuation
                return .pending
            }
            switch early {
            case .failed(let error):
                continuation.resume(throwing: error)
            case .opened:
                continuation.resume()
            case .pending:
                task.resume()
            }
        }
    }

    /// Maps an error from `send`/`receive` to a `KiwiTransportError`.
    func transportError(for error: any Error, task: URLSessionTask) -> KiwiTransportError {
        if let known = error as? KiwiTransportError {
            return known
        }
        let recorded: (KiwiTransportError?, Int?, String?) = lock.withLock {
            (self.failure, self.closeCode, self.closeReason)
        }
        if let code = recorded.1 {
            return .closed(code: code, reason: recorded.2)
        }
        if let failure = recorded.0 {
            return failure
        }
        return Self.map(error, statusCode: nil, refusal: nil)
    }

    static func map(_ error: any Error, statusCode: Int?, refusal: String?) -> KiwiTransportError {
        if let refusal {
            return .redirectRefused(refusal)
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .secureConnectionFailed,
                 .serverCertificateHasBadDate,
                 .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid,
                 .clientCertificateRejected,
                 .clientCertificateRequired:
                return .tlsFailure(urlError.localizedDescription)
            case .appTransportSecurityRequiresSecureConnection:
                return .tlsFailure("App Transport Security blocked a plaintext connection")
            case .timedOut:
                return .timedOut
            case .cannotConnectToHost:
                return .connectionRefused
            default:
                break
            }
        }
        if let statusCode, statusCode != 101 {
            return .handshakeFailed(statusCode: statusCode, message: HTTPURLResponse.localizedString(forStatusCode: statusCode))
        }
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [nsError, underlying].compactMap({ $0 }) where candidate.domain == NSPOSIXErrorDomain {
            if candidate.code == Int(POSIXError.Code.ECONNREFUSED.rawValue) {
                return .connectionRefused
            }
            if candidate.code == Int(POSIXError.Code.ETIMEDOUT.rawValue) {
                return .timedOut
            }
        }
        // EMSGSIZE (40): message exceeded maximumMessageSize.
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == 40 {
            return .messageTooLarge
        }
        return .failed(error.localizedDescription)
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol negotiatedProtocol: String?
    ) {
        let continuation: CheckedContinuation<Void, any Error>? = lock.withLock {
            self.opened = true
            let pending = self.openContinuation
            self.openContinuation = nil
            return pending
        }
        continuation?.resume()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) }
        lock.withLock {
            self.closeCode = closeCode.rawValue
            self.closeReason = text
        }
    }

    // MARK: URLSessionTaskDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let address = metrics.transactionMetrics.last(where: { $0.remoteAddress != nil })?.remoteAddress else {
            return
        }
        lock.withLock {
            self.metricsAddress = address
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        let host = task.originalRequest?.url?.host?.lowercased() ?? ""
        let outcome: (CheckedContinuation<Void, any Error>?, KiwiTransportError) = lock.withLock {
            let mapped: KiwiTransportError
            if let error {
                if !self.opened, statusCode == 404, host.contains("proxy"), host.contains("kiwisdr.com") {
                    mapped = .handshakeFailed(statusCode: 404, message: "Proxied Kiwi is not online")
                } else {
                    mapped = SocketDelegate.map(
                        error,
                        statusCode: self.opened ? nil : statusCode,
                        refusal: self.redirectRefusal
                    )
                }
            } else {
                mapped = .closed(code: self.closeCode, reason: self.closeReason)
            }
            if self.failure == nil {
                self.failure = mapped
            }
            let pending = self.openContinuation
            self.openContinuation = nil
            return (pending, mapped)
        }
        outcome.0?.resume(throwing: outcome.1)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        // Spec §1.3: other statuses (including 302) are handshake errors, so
        // the redirect is not followed and the 3xx becomes the final response.
        guard response.statusCode == 301 || response.statusCode == 307 || response.statusCode == 308 else {
            return nil
        }
        guard let url = request.url else {
            lock.withLock { self.redirectRefusal = "Redirect without a location refused" }
            return nil
        }
        let allowed: Bool = lock.withLock {
            let resolution = KiwiRedirect.resolveHTTPRedirect(
                url,
                from: self.currentEndpoint,
                hasPassword: self.hasPassword
            )
            switch resolution {
            case .refuse(let reason):
                self.redirectRefusal = reason
                return false
            case .retryCurrent:
                return true
            case .follow(let endpoint):
                let key = endpoint.hopKey
                if self.visitedHops.contains(key) {
                    self.redirectRefusal = "Receiver appears to be offline (redirect loop at \(key))"
                    return false
                }
                self.hopCount += 1
                if self.hopCount > SocketDelegate.maximumRedirects {
                    self.redirectRefusal = "Too many redirects"
                    return false
                }
                self.visitedHops.insert(key)
                self.currentEndpoint = endpoint
                return true
            }
        }
        return allowed ? request : nil
    }
}
