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

    /// Whether a browser can actually use this upstream.
    ///
    /// Separate from ``State`` because the two answers differ: a proxy can complete the
    /// SOCKS5 handshake in 40 ms, report itself perfectly alive, and still make every HTTPS
    /// page hang forever. See ``UpstreamProbe/browserReach(_:timeout:)``.
    enum BrowserReach: Equatable, Sendable {
        case notChecked
        case ok
        /// The upstream swallows a browser-sized TLS handshake without answering.
        case dropsLargeHandshake
        /// Even a small handshake did not get through — the test host was unreachable,
        /// so nothing can be said about the large one.
        case testHostUnreachable(String)
    }

    var state: State = .unknown
    /// Address a site actually sees when the request goes through this upstream — not the
    /// same thing as the proxy's own address, and for chained proxies routinely different.
    var exitAddress: String?
    /// Everything the location lookup returned, when one was made: city, region, country
    /// and the ASN record the provider guess comes from.
    var place: GeoLookup.Place?
    /// Address the host resolved to, shown next to the location.
    var address: String?
    var browserReach: BrowserReach = .notChecked
    var checkedAt: Date?

    var isBusy: Bool { state == .checking }

    /// "Франкфурт, DE" for the narrow column.
    var location: String? { place?.summary }

    /// True when the proxy answers but a browser still cannot use it — the state that
    /// otherwise looks healthy and costs an hour of debugging.
    var isBrowserBroken: Bool { browserReach == .dropsLargeHandshake }

    var summary: String {
        switch state {
        case .unknown: "не проверялся"
        case .checking: "проверяется…"
        case .alive(let ms): isBrowserBroken ? "\(ms) мс — но не для браузера" : "\(ms) мс"
        case .failed(let reason): reason
        }
    }

    /// Longer explanation for the row, when there is something to warn about.
    var warning: String? {
        switch browserReach {
        case .notChecked, .ok:
            nil
        case .dropsLargeHandshake:
            "Роняет TLS-рукопожатие браузерного размера: SOCKS отвечает, а HTTPS-страницы "
                + "висят вечно. Chrome и Brave шлют ~1800 байт (постквантовый ключ), этот "
                + "прокси молча глотает всё крупнее ~1 КБ."
        case .testHostUnreachable(let reason):
            "Проверить пригодность для браузера не вышло: \(reason)."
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

/// Checks that an upstream is a live SOCKS5 proxy, how long it takes to answer, and whether
/// a browser can actually get through it.
///
/// A plain TCP connect only proves something is listening. The SOCKS5 greeting is the first
/// point where the proxy has to identify itself, and with credentials it is also where wrong
/// ones are rejected — which is the failure a user actually wants to see.
///
/// The credentials go over the wire on every check, exactly as they would in normal use.
enum UpstreamProbe {
    /// Host the browser check opens a connection to. `example.com` exists for exactly this
    /// (RFC 2606) and its operators expect automated traffic.
    static let testHost = "example.com"
    static let testPort: UInt16 = 443

    /// Plain-HTTP echo used to learn the exit address. HTTP and not HTTPS because the probe
    /// has no TLS stack of its own; the request carries nothing but the question.
    static let echoHost = "api.ipify.org"

    /// Size the browser check pads its ClientHello to.
    ///
    /// Chrome and Brave have offered a post-quantum key share (X25519MLKEM768) since v124,
    /// which pushes their ClientHello to roughly this size — past one TCP segment. Proxies
    /// that mishandle a split handshake fail here and nowhere else.
    static let browserHelloSize = 1800

    static func check(_ parent: ParentProxy, timeout: TimeInterval = 6,
                      checksBrowser: Bool = false) async -> UpstreamHealth {
        let started = Date()
        do {
            let channel = try await withTimeout(timeout) { try await openSocksSession(parent) }
            channel.close()
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            var health = UpstreamHealth(state: .alive(milliseconds: elapsed), checkedAt: Date())
            if checksBrowser {
                health.browserReach = await browserReach(parent)
                health.exitAddress = await exitAddress(parent)
            }
            return health
        } catch {
            return UpstreamHealth(state: .failed(error.localizedDescription), checkedAt: Date())
        }
    }

    /// The address the outside world sees behind this upstream, or nil when it cannot be
    /// learned. A missing answer is a cosmetic gap, never a failed check.
    static func exitAddress(_ parent: ParentProxy, timeout: TimeInterval = 10) async -> String? {
        do {
            return try await withTimeout(timeout) {
                let channel = try await openSocksSession(parent)
                defer { channel.close() }
                try await connect(channel, to: echoHost, port: 80)
                let request = "GET / HTTP/1.1\r\nHost: \(echoHost)\r\n"
                    + "User-Agent: ThreeProxyManager\r\nConnection: close\r\n\r\n"
                try await channel.send(Array(request.utf8))

                var received = [UInt8]()
                while received.count < 4096 {
                    let chunk = try await channel.receiveSome(max: 2048)
                    if chunk.isEmpty { break }
                    received += chunk
                }
                return parseEchoedAddress(received)
            }
        } catch {
            return nil
        }
    }

    /// Pulls the address out of the echo response body, ignoring the headers.
    static func parseEchoedAddress(_ bytes: [UInt8]) -> String? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        guard let separator = text.range(of: "\r\n\r\n") else { return nil }
        let body = String(text[separator.upperBound...])
        // A chunked reply puts the size on its own line before the value, so take the first
        // line that is an address rather than assuming the body is one.
        //
        // Split by predicate, not by "\n": Swift counts CR LF as a single Character, so a
        // separator of "\n" matches nothing at all in a reply with normal HTTP line ends.
        for line in body.split(whereSeparator: { $0.isNewline }) {
            let candidate = String(line).trimmed
            if GeoLookup.isNumericAddress(candidate) { return candidate }
        }
        return nil
    }

    /// Does a browser-sized TLS handshake survive this upstream?
    ///
    /// The large handshake is tried first; only when it fails is a small one sent, and only
    /// to tell "this proxy breaks big handshakes" apart from "the test host was unreachable
    /// anyway". Each attempt gets its own connection: a proxy that dropped the first one is
    /// in no state to answer a second question on it.
    static func browserReach(_ parent: ParentProxy,
                             timeout: TimeInterval = 12) async -> UpstreamHealth.BrowserReach {
        do {
            if try await handshakeGetsThrough(parent, padding: browserHelloSize, timeout: timeout) {
                return .ok
            }
        } catch {
            return .testHostUnreachable(error.localizedDescription)
        }
        // The big one went unanswered. A small one tells us whose fault that was.
        do {
            if try await handshakeGetsThrough(parent, padding: 0, timeout: timeout) {
                return .dropsLargeHandshake
            }
            return .testHostUnreachable("тестовый хост не отвечает и на короткое рукопожатие")
        } catch {
            return .testHostUnreachable(error.localizedDescription)
        }
    }

    /// Sends one ClientHello through the upstream. True when a TLS handshake record comes
    /// back; false when the upstream simply never answers. Throws only when the upstream
    /// itself refused — that is a different verdict.
    private static func handshakeGetsThrough(_ parent: ParentProxy, padding: Int,
                                             timeout: TimeInterval) async throws -> Bool {
        let channel = try await withTimeout(timeout) { () -> Channel in
            let channel = try await openSocksSession(parent)
            do {
                try await connect(channel, to: testHost, port: testPort)
            } catch {
                channel.close()
                throw error
            }
            return channel
        }
        defer { channel.close() }

        do {
            return try await withTimeout(timeout) {
                try await channel.send(clientHello(host: testHost, paddedTo: padding))
                let reply = try await channel.receiveSome(max: 8192)
                // 0x16 — handshake record. Anything else (an alert, a stray byte) still
                // proves the handshake reached a TLS speaker and came back.
                return !reply.isEmpty
            }
        } catch is TimeoutError {
            return false
        } catch let error as UpstreamProbeError {
            // A closed connection with nothing on it is the same silence as a timeout.
            if case .connectionFailed = error { return false }
            throw error
        }
    }

    /// A ClientHello for `host`, padded with RFC 7685 to `paddedTo` bytes.
    ///
    /// Hand-built rather than taken from a TLS library: the whole point is to control the
    /// size on the wire, which no library exposes.
    static func clientHello(host: String, paddedTo size: Int) -> [UInt8] {
        func ext(_ type: UInt16, _ body: [UInt8]) -> [UInt8] {
            [UInt8(type >> 8), UInt8(type & 0xFF), UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        }

        let name = Array(host.utf8)
        var extensions: [UInt8] = []
        // server_name
        extensions += ext(0x0000, [UInt8((name.count + 3) >> 8), UInt8((name.count + 3) & 0xFF), 0x00,
                                   UInt8(name.count >> 8), UInt8(name.count & 0xFF)] + name)
        // supported_groups: x25519, secp256r1
        extensions += ext(0x000A, [0x00, 0x04, 0x00, 0x1D, 0x00, 0x17])
        // ec_point_formats: uncompressed
        extensions += ext(0x000B, [0x01, 0x00])
        // signature_algorithms
        extensions += ext(0x000D, [0x00, 0x08, 0x04, 0x03, 0x08, 0x04, 0x04, 0x01, 0x02, 0x01])

        let suites: [UInt8] = [0xC0, 0x2F, 0xC0, 0x30, 0xC0, 0x2B, 0xC0, 0x2C]
        var random = [UInt8](repeating: 0, count: 32)
        for index in random.indices { random[index] = UInt8.random(in: 0...255) }

        func assemble(_ extensions: [UInt8]) -> [UInt8] {
            var body: [UInt8] = [0x03, 0x03] + random + [0x00]
            body += [UInt8(suites.count >> 8), UInt8(suites.count & 0xFF)] + suites
            body += [0x01, 0x00]
            body += [UInt8(extensions.count >> 8), UInt8(extensions.count & 0xFF)] + extensions
            let handshake: [UInt8] = [0x01, UInt8((body.count >> 16) & 0xFF),
                                      UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)] + body
            return [0x16, 0x03, 0x01, UInt8(handshake.count >> 8), UInt8(handshake.count & 0xFF)] + handshake
        }

        let bare = assemble(extensions)
        // 4 bytes of extension header sit in front of the padding itself.
        guard size > bare.count + 4 else { return bare }
        return assemble(extensions + ext(0x0015, [UInt8](repeating: 0, count: size - bare.count - 4)))
    }

    // MARK: - SOCKS5

    /// Opens a connection and takes it through greeting and, when there are credentials,
    /// authentication. The returned channel is ready for a CONNECT.
    private static func openSocksSession(_ parent: ParentProxy) async throws -> Channel {
        let host = parent.host.trimmed
        guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: UInt16(parent.port)) else {
            throw UpstreamProbeError.connectionFailed("некорректный адрес")
        }
        let channel = Channel(host: host, port: port)
        do {
            try await channel.open()
            try await greet(channel, parent: parent)
            return channel
        } catch {
            channel.close()
            throw error
        }
    }

    /// `05 <n> <methods…>` — offer "no auth", plus username/password when the upstream has some.
    private static func greet(_ channel: Channel, parent: ParentProxy) async throws {
        let wantsAuth = !parent.username.trimmed.isEmpty
        try await channel.send(wantsAuth ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00])
        let reply = try await channel.receive(exactly: 2)
        guard reply[0] == 0x05 else {
            throw UpstreamProbeError.notSocks5("версия \(reply[0])")
        }
        switch reply[1] {
        case 0x00:
            return
        case 0x02 where wantsAuth:
            try await authenticate(channel, parent: parent)
        case 0xFF:
            throw UpstreamProbeError.rejected("прокси не принял ни один метод авторизации")
        default:
            throw UpstreamProbeError.rejected("запрошен неподдерживаемый метод \(reply[1])")
        }
    }

    /// RFC 1929: `01 <ulen> <user> <plen> <pass>`, answered with `01 <status>`.
    private static func authenticate(_ channel: Channel, parent: ParentProxy) async throws {
        let user = Array(parent.username.utf8)
        let password = Array(parent.password.utf8)
        guard user.count < 256, password.count < 256 else {
            throw UpstreamProbeError.rejected("слишком длинный логин или пароль")
        }
        var packet: [UInt8] = [0x01, UInt8(user.count)]
        packet += user
        packet.append(UInt8(password.count))
        packet += password

        try await channel.send(packet)
        let reply = try await channel.receive(exactly: 2)
        guard reply[1] == 0x00 else {
            throw UpstreamProbeError.rejected("логин или пароль не приняты")
        }
    }

    /// `05 01 00 03 <len> <host> <port>` — CONNECT by name, so the upstream resolves it.
    private static func connect(_ channel: Channel, to host: String, port: UInt16) async throws {
        let name = Array(host.utf8)
        var request: [UInt8] = [0x05, 0x01, 0x00, 0x03, UInt8(name.count)]
        request += name
        request += [UInt8(port >> 8), UInt8(port & 0xFF)]
        try await channel.send(request)

        let head = try await channel.receive(exactly: 4)
        guard head[1] == 0x00 else {
            throw UpstreamProbeError.rejected("CONNECT отклонён, код \(head[1])")
        }
        // Skip the bound address the reply carries: length depends on its type.
        let addressLength: Int
        switch head[3] {
        case 0x01: addressLength = 4
        case 0x04: addressLength = 16
        case 0x03: addressLength = Int(try await channel.receive(exactly: 1)[0])
        default: throw UpstreamProbeError.rejected("непонятный адрес в ответе CONNECT")
        }
        _ = try await channel.receive(exactly: addressLength + 2)
    }
}

private struct TimeoutError: Error {}

/// Runs `work`, giving up after `seconds`.
private func withTimeout<T: Sendable>(_ seconds: TimeInterval,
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
/// The probe is a request/response conversation; the callback form of `send`/`receive` adds
/// a level of nesting per step, which is how the SOCKS5 logic ended up duplicated once
/// before.
private final class Channel: @unchecked Sendable {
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
private final class Once<T: Sendable>: @unchecked Sendable {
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
