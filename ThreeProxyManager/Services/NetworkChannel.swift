import Foundation
import Network

struct TimeoutError: Error {}

/// Runs `work`, giving up after `seconds`.
///
/// Every probe in the app is a short request/response exchange where the interesting
/// failure is silence, so a deadline belongs around each of them.
///
/// Not a task group on purpose: a group returns only after *every* child has finished, so
/// a child stuck in a network callback that ignores cancellation kept the "timed out" call
/// waiting forever — exactly the hang this function exists to prevent. Here the deadline
/// answers on its own, and the work is cancelled and left to wind down in the background.
func withTimeout<T: Sendable>(_ seconds: TimeInterval,
                              _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = Race<T>()
    let worker = Task {
        do {
            race.finish(.success(try await work()))
        } catch {
            race.finish(.failure(error))
        }
    }
    let timer = Task {
        try? await Task.sleep(for: .seconds(max(seconds, 0)))
        race.finish(.failure(TimeoutError()))
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            race.wait(continuation, cancelling: [worker, timer])
        }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// The first of work, deadline and cancellation to finish wins; the rest are cancelled.
private final class Race<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var outcome: Result<T, Error>?
    private var losers: [Task<Void, Never>] = []

    /// The outcome may already be in — the work can beat the continuation into existence.
    func wait(_ continuation: CheckedContinuation<T, Error>, cancelling tasks: [Task<Void, Never>]) {
        lock.lock()
        guard let outcome else {
            self.continuation = continuation
            losers = tasks
            lock.unlock()
            return
        }
        lock.unlock()
        tasks.forEach { $0.cancel() }
        continuation.resume(with: outcome)
    }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = result
        let pending = continuation
        let tasks = losers
        continuation = nil
        losers = []
        lock.unlock()
        tasks.forEach { $0.cancel() }
        pending?.resume(with: result)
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

    deinit {
        connection.cancel()
    }

    /// Cancelling the task cancels the connection, which fails whatever callback is pending.
    /// Without this a timed-out probe would leave its socket open until the far side gave up.
    private func cancellable<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler(operation: body) { [connection] in
            connection.cancel()
        }
    }

    func open() async throws {
        try await cancellable {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        once.succeed(())
                    case .failed(let error):
                        once.fail(UpstreamProbeError.connectionFailed(error.localizedDescription))
                    case .waiting(let error):
                        // Refused, no route, unresolvable name: NWConnection waits for the
                        // network to change and retries — indefinitely. A probe wants the
                        // answer now.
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
    }

    func send(_ bytes: [UInt8]) async throws {
        try await cancellable {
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
    }

    func receive(exactly count: Int) async throws -> [UInt8] {
        try await cancellable {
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
    }

    func receiveSome(max: Int) async throws -> [UInt8] {
        try await cancellable {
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
