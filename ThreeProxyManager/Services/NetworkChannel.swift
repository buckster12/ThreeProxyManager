import Foundation
import Network

struct TimeoutError: Error {}

/// Runs `work`, giving up after `seconds`.
///
/// Every probe in the app is a short request/response exchange where the interesting
/// failure is silence, so a deadline belongs around each of them.
func withTimeout<T: Sendable>(_ seconds: TimeInterval,
                                      _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimeoutError() }
        return first
    }
}

/// Minimal async front for `NWConnection`.
///
/// Shared by the upstream probe and the diagnostics run: both speak short binary
/// conversations over TCP, and the callback form of `send`/`receive` adds a level of
/// nesting per step.
final class Channel: @unchecked Sendable {
    private let connection: NWConnection

    init(host: String, port: NWEndpoint.Port) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.succeed(())
                case .failed(let error):
                    once.fail(UpstreamProbeError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    once.fail(CancellationError())
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once(continuation)
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    once.fail(UpstreamProbeError.connectionFailed(error.localizedDescription))
                } else {
                    once.succeed(())
                }
            })
        }
    }

    func receive(exactly count: Int) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
            let once = Once(continuation)
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    once.fail(UpstreamProbeError.connectionFailed(error.localizedDescription))
                } else if let data, data.count == count {
                    once.succeed([UInt8](data))
                } else {
                    once.fail(UpstreamProbeError.notSocks5("оборванный ответ"))
                }
            }
        }
    }

    func receiveSome(max: Int) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
            let once = Once(continuation)
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, _, error in
                if let error {
                    once.fail(UpstreamProbeError.connectionFailed(error.localizedDescription))
                } else {
                    once.succeed(data.map { [UInt8]($0) } ?? [])
                }
            }
        }
    }

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// Resumes a continuation exactly once, from whichever network callback gets there first.
final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    /// Takes the continuation out under the lock, so only the first caller gets it.
    private func take() -> CheckedContinuation<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let pending = continuation
        continuation = nil
        return pending
    }

    func succeed(_ value: T) { take()?.resume(returning: value) }
    func fail(_ error: Error) { take()?.resume(throwing: error) }
}
