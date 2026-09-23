import Foundation
import Network

/// Result of one upstream check.
struct UpstreamHealth: Sendable, Equatable {
    enum State: Equatable, Sendable {
        case unknown
        case checking
        case alive(milliseconds: Int)
        case failed(String)
    }

    var state: State = .unknown
    /// City/country, when a lookup was made.
    var location: String?
    /// Address the host resolved to, shown next to the location.
    var address: String?
    var checkedAt: Date?

    var isBusy: Bool { state == .checking }

    var summary: String {
        switch state {
        case .unknown: "не проверялся"
        case .checking: "проверяется…"
        case .alive(let ms): "\(ms) мс"
        case .failed(let reason): reason
        }
    }
}

enum UpstreamProbeError: LocalizedError {
    case timedOut
    case connectionFailed(String)
    case notSocks5(String)
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .timedOut: "нет ответа"
        case .connectionFailed(let details): details
        case .notSocks5(let details): "это не SOCKS5 — \(details)"
        case .rejected(let details): "отказ — \(details)"
        }
    }
}

/// Checks that an upstream is a live SOCKS5 proxy and how long it takes to answer.
///
/// A plain TCP connect only proves something is listening. The SOCKS5 greeting is the first
/// point where the proxy has to identify itself, and with credentials it is also where wrong
/// ones are rejected — which is the failure a user actually wants to see.
///
/// The credentials go over the wire on every check, exactly as they would in normal use.
enum UpstreamProbe {
    static func check(_ parent: ParentProxy, timeout: TimeInterval = 6) async -> UpstreamHealth {
        let started = Date()
        do {
            try await handshake(parent, timeout: timeout)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            return UpstreamHealth(state: .alive(milliseconds: elapsed), checkedAt: Date())
        } catch {
            return UpstreamHealth(state: .failed(error.localizedDescription), checkedAt: Date())
        }
    }

    private static func handshake(_ parent: ParentProxy, timeout: TimeInterval) async throws {
        let host = parent.host.trimmed
        guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: UInt16(parent.port)) else {
            throw UpstreamProbeError.connectionFailed("некорректный адрес")
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        defer { connection.cancel() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Self.run(connection, parent: parent)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw UpstreamProbeError.timedOut
            }
            try await group.next()
            group.cancelAll()
        }
    }

    private static func run(_ connection: NWConnection, parent: ParentProxy) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = ContinuationBox(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    greet(connection, parent: parent, box: box)
                case .failed(let error):
                    box.finish(throwing: UpstreamProbeError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    box.finish(throwing: CancellationError())
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    /// `05 <n> <methods…>` — offer "no auth", plus username/password when the upstream has some.
    private static func greet(_ connection: NWConnection, parent: ParentProxy, box: ContinuationBox) {
        let wantsAuth = !parent.username.trimmed.isEmpty
        let greeting: [UInt8] = wantsAuth ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]
        connection.send(content: Data(greeting), completion: .contentProcessed { error in
            if let error {
                box.finish(throwing: UpstreamProbeError.connectionFailed(error.localizedDescription))
                return
            }
            connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { data, _, _, error in
                if let error {
                    box.finish(throwing: UpstreamProbeError.connectionFailed(error.localizedDescription))
                    return
                }
                guard let data, data.count == 2 else {
                    box.finish(throwing: UpstreamProbeError.notSocks5("пустой ответ"))
                    return
                }
                guard data[0] == 0x05 else {
                    box.finish(throwing: UpstreamProbeError.notSocks5("версия \(data[0])"))
                    return
                }
                switch data[1] {
                case 0x00:
                    box.finish(throwing: nil)
                case 0x02 where wantsAuth:
                    authenticate(connection, parent: parent, box: box)
                case 0xFF:
                    box.finish(throwing: UpstreamProbeError.rejected("прокси не принял ни один метод авторизации"))
                default:
                    box.finish(throwing: UpstreamProbeError.rejected("запрошен неподдерживаемый метод \(data[1])"))
                }
            }
        })
    }

    /// RFC 1929: `01 <ulen> <user> <plen> <pass>`, answered with `01 <status>`.
    private static func authenticate(_ connection: NWConnection, parent: ParentProxy, box: ContinuationBox) {
        let user = Array(parent.username.utf8)
        let password = Array(parent.password.utf8)
        guard user.count < 256, password.count < 256 else {
            box.finish(throwing: UpstreamProbeError.rejected("слишком длинный логин или пароль"))
            return
        }
        var packet: [UInt8] = [0x01, UInt8(user.count)]
        packet += user
        packet.append(UInt8(password.count))
        packet += password

        connection.send(content: Data(packet), completion: .contentProcessed { error in
            if let error {
                box.finish(throwing: UpstreamProbeError.connectionFailed(error.localizedDescription))
                return
            }
            connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { data, _, _, error in
                if let error {
                    box.finish(throwing: UpstreamProbeError.connectionFailed(error.localizedDescription))
                    return
                }
                guard let data, data.count == 2 else {
                    box.finish(throwing: UpstreamProbeError.rejected("нет ответа на авторизацию"))
                    return
                }
                box.finish(throwing: data[1] == 0x00 ? nil : UpstreamProbeError.rejected("логин или пароль не приняты"))
            }
        })
    }
}

/// Resumes a continuation exactly once, from whichever network callback gets there first.
private final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func finish(throwing error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return }
        if let error {
            pending.resume(throwing: error)
        } else {
            pending.resume()
        }
    }
}
