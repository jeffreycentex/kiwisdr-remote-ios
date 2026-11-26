import Foundation
import XCTest
@testable import KiwiKit

// MARK: - Fake transport

/// An in-memory transport. Tests push server frames with `push(_:)` and read
/// what the client sent from `sent`.
final class FakeTransport: KiwiTransport, @unchecked Sendable {

    private enum ReceiveAction {
        case deliver(Data)
        case fail(any Error)
        case wait
    }

    let server: KiwiServer
    private let lock = NSLock()
    private var inbox: [Data] = []
    private var waiter: CheckedContinuation<Data, any Error>?
    private var sentCommands: [String] = []
    private var closed = false
    private var connectedURL: URL?
    private let connectFailure: (any Error)?
    private let address: String?
    private var holdFirstClose = false
    private var closeCalls = 0
    private var closeReleased = false
    private var closeGate: CheckedContinuation<Void, Never>?
    private var pendingError: (any Error)?

    init(server: KiwiServer, connectError: (any Error)? = nil, remoteAddress: String? = nil) {
        self.server = server
        self.connectFailure = connectError
        self.address = remoteAddress
    }

    var remoteAddress: String? {
        address
    }

    var closeCallCount: Int {
        lock.withLock { self.closeCalls }
    }

    /// The first `close()` will not return until `releaseClose()`.
    func holdFirstCloseCall() {
        lock.withLock { self.holdFirstClose = true }
    }

    func releaseClose() {
        let gate: CheckedContinuation<Void, Never>? = lock.withLock {
            self.closeReleased = true
            let gate = self.closeGate
            self.closeGate = nil
            return gate
        }
        gate?.resume()
    }

    /// Makes the pending (or next) `receive()` throw `error`.
    func fail(with error: any Error) {
        let pending: CheckedContinuation<Data, any Error>? = lock.withLock {
            let pending = self.waiter
            self.waiter = nil
            if pending == nil {
                self.pendingError = error
            } else {
                self.closed = true
            }
            return pending
        }
        pending?.resume(throwing: error)
    }

    var sent: [String] {
        lock.withLock { self.sentCommands }
    }

    var isClosed: Bool {
        lock.withLock { self.closed }
    }

    var url: URL? {
        lock.withLock { self.connectedURL }
    }

    func connect(url: URL) async throws {
        lock.withLock { self.connectedURL = url }
        if let failure = self.connectFailure {
            throw failure
        }
    }

    func send(text: String) async throws {
        let isClosed: Bool = lock.withLock {
            if self.closed { return true }
            self.sentCommands.append(text)
            return false
        }
        if isClosed {
            throw KiwiTransportError.notConnected
        }
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            let action: ReceiveAction = self.lock.withLock {
                if let error = self.pendingError {
                    self.pendingError = nil
                    self.closed = true
                    return .fail(error)
                }
                if self.closed { return .fail(KiwiTransportError.closed(code: nil, reason: nil)) }
                if !self.inbox.isEmpty { return .deliver(self.inbox.removeFirst()) }
                self.waiter = continuation
                return .wait
            }
            switch action {
            case .deliver(let data):
                continuation.resume(returning: data)
            case .fail(let error):
                continuation.resume(throwing: error)
            case .wait:
                break
            }
        }
    }

    func close() async {
        let result: (CheckedContinuation<Data, any Error>?, Bool) = lock.withLock {
            self.closed = true
            self.closeCalls += 1
            let pending = self.waiter
            self.waiter = nil
            return (pending, self.holdFirstClose && self.closeCalls == 1)
        }
        result.0?.resume(throwing: KiwiTransportError.closed(code: 1001, reason: nil))
        if result.1 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let released: Bool = self.lock.withLock {
                    if self.closeReleased { return true }
                    self.closeGate = continuation
                    return false
                }
                if released {
                    continuation.resume()
                }
            }
        }
    }

    /// Delivers one server frame.
    func push(_ data: Data) {
        let pending: CheckedContinuation<Data, any Error>? = lock.withLock {
            if let pending = self.waiter {
                self.waiter = nil
                return pending
            }
            self.inbox.append(data)
            return nil
        }
        pending?.resume(returning: data)
    }
}

/// Makes and remembers one `FakeTransport` per connection attempt.
final class TransportRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeTransport] = []
    private let connectError: (any Error)?
    private let remoteAddress: String?

    init(connectError: (any Error)? = nil, remoteAddress: String? = "192.0.2.10") {
        self.connectError = connectError
        self.remoteAddress = remoteAddress
    }

    func make(_ server: KiwiServer) -> FakeTransport {
        let transport = FakeTransport(server: server, connectError: connectError, remoteAddress: remoteAddress)
        lock.withLock { self.made.append(transport) }
        return transport
    }

    var transports: [FakeTransport] {
        lock.withLock { self.made }
    }
}

// MARK: - Manual clock

/// A clock that only moves when `advance(by:)` is called. Sleepers wake
/// when the clock passes their deadline.
final class ManualClock: KiwiClock, @unchecked Sendable {

    private struct Sleeper {
        let id: UUID
        let deadline: Date
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var sleepers: [Sleeper] = []
    private var cancelled: Set<UUID> = []

    init(start: Date) {
        current = start
    }

    func now() -> Date {
        lock.withLock { self.current }
    }

    /// Durations of the sleeps currently waiting.
    var pendingSleeps: [Duration] {
        lock.withLock { self.sleepers.map(\.duration) }
    }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let alreadyCancelled: Bool = self.lock.withLock {
                    if self.cancelled.contains(id) { return true }
                    let deadline = self.current.addingTimeInterval(duration.timeInterval)
                    self.sleepers.append(Sleeper(id: id, deadline: deadline, duration: duration, continuation: continuation))
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let sleeper: Sleeper? = self.lock.withLock {
                self.cancelled.insert(id)
                guard let index = self.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return self.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due: [Sleeper] = lock.withLock {
            self.current = self.current.addingTimeInterval(duration.timeInterval)
            let now = self.current
            let due = self.sleepers.filter { $0.deadline <= now }
            self.sleepers.removeAll { $0.deadline <= now }
            return due
        }
        for sleeper in due {
            sleeper.continuation.resume()
        }
    }
}

// MARK: - Stream recorder

/// Collects everything an `AsyncStream` yields.
final class StreamRecorder<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Element] = []
    private var ended = false

    func append(_ element: Element) {
        lock.withLock { self.recorded.append(element) }
    }

    var items: [Element] {
        lock.withLock { self.recorded }
    }

    /// True once the stream has finished.
    var finished: Bool {
        lock.withLock { self.ended }
    }

    /// Starts collecting from `stream`. Cancel the returned task when done.
    func collect(_ stream: AsyncStream<Element>) -> Task<Void, Never> {
        Task {
            for await element in stream {
                self.append(element)
            }
            self.lock.withLock { self.ended = true }
        }
    }
}

// MARK: - Helpers

/// Polls `condition` (real time) until it is true or `timeout` passes.
@discardableResult
func waitUntil(
    _ description: String,
    timeout: TimeInterval = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            XCTFail("Timed out waiting for \(description)", file: file, line: line)
            return false
        }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
}

/// Lets other tasks run for a short real-time moment, for "nothing else
/// happened" checks.
func settle() async {
    try? await Task.sleep(nanoseconds: 50_000_000)
}

/// `MSG` + space + body.
func msg(_ body: String) -> Data {
    Data([0x4D, 0x53, 0x47, 0x20] + Array(body.utf8))
}

/// An SND frame.
func snd(flags: UInt8, sequence: UInt32, rawSMeter: UInt16, payload: [UInt8]) -> Data {
    var bytes: [UInt8] = [0x53, 0x4E, 0x44, flags]
    bytes.append(UInt8(truncatingIfNeeded: sequence))
    bytes.append(UInt8(truncatingIfNeeded: sequence >> 8))
    bytes.append(UInt8(truncatingIfNeeded: sequence >> 16))
    bytes.append(UInt8(truncatingIfNeeded: sequence >> 24))
    bytes.append(UInt8(truncatingIfNeeded: rawSMeter >> 8))
    bytes.append(UInt8(truncatingIfNeeded: rawSMeter))
    bytes.append(contentsOf: payload)
    return Data(bytes)
}
