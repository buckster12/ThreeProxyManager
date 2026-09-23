import Foundation
import Network

/// A DNS server that answers everything from nothing and never touches the network.
///
/// It exists because of how 3proxy treats names. Before handing a request to a `parent` it
/// resolves the destination locally, and it **fails the request when that lookup fails** —
/// even with a `socks5+` parent, where the address is then thrown away and the name is what
/// goes upstream. So every hostname the user visits is published to whatever resolver is
/// configured, from the real address, in exchange for an answer nobody reads. Removing
/// `nserver` does not help: 3proxy falls back to the system resolver and the query merely
/// changes recipient.
///
/// Pointing `nserver` here ends that: the lookup succeeds instantly, offline, and the real
/// resolution happens at the upstream where it belongs.
///
/// Safe **only** with a parent that resolves remotely — see
/// ``ProxyProfile/upstreamsResolveRemotely``. Without the `+`, 3proxy connects to the address
/// it was given, and a placeholder would send traffic nowhere.
@MainActor
@Observable
final class StubResolver {
    /// Port the listener ended up on, once it is running.
    private(set) var port: UInt16?
    private(set) var lastError: String?

    /// `nserver` value for the config, or nil while the listener is not up.
    var nameserver: String? { port.map { "127.0.0.1:\($0)" } }

    private var listener: NWListener?

    /// Address handed out for every A query: TEST-NET-1 (RFC 5737), which is guaranteed not
    /// to route anywhere. If a misconfiguration ever did make 3proxy use the answer, the
    /// connection fails instead of quietly going to a real host.
    nonisolated static let placeholderIPv4: [UInt8] = [192, 0, 2, 1]
    /// The same idea for AAAA: 2001:db8::1, the documentation prefix (RFC 3849).
    nonisolated static let placeholderIPv6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [0x01]

    func start() {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.serve(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.port = listener.port?.rawValue
                        self?.lastError = nil
                    case .failed(let error):
                        self?.lastError = error.localizedDescription
                        self?.port = nil
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = nil
    }

    /// Each query arrives as its own "connection" in the UDP listener: read one datagram,
    /// answer it, done.
    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receiveMessage { data, _, _, _ in
            guard let data, let reply = Self.answer(to: [UInt8](data)) else {
                connection.cancel()
                return
            }
            connection.send(content: Data(reply), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    /// Builds a reply for one query, or nil when the datagram is not a question we can parse.
    ///
    /// Anything other than A and AAAA gets an empty NOERROR: 3proxy needs an answer, not
    /// necessarily records, and inventing records for query types we do not understand would
    /// be worse than saying "nothing here".
    nonisolated static func answer(to query: [UInt8]) -> [UInt8]? {
        // Header is 12 bytes, and a query has to carry exactly one question for us to echo.
        guard query.count > 12 else { return nil }
        let questionCount = Int(query[4]) << 8 | Int(query[5])
        guard questionCount == 1 else { return nil }

        // Walk the labels of QNAME to find where the question ends.
        var index = 12
        while index < query.count, query[index] != 0 {
            let length = Int(query[index])
            // A pointer (top two bits set) has no place in a question section.
            guard length < 64 else { return nil }
            index += length + 1
        }
        guard index < query.count else { return nil }
        index += 1
        guard index + 4 <= query.count else { return nil }
        let type = Int(query[index]) << 8 | Int(query[index + 1])
        let questionEnd = index + 4

        let record: [UInt8]?
        switch type {
        case 1: record = placeholderIPv4
        case 28: record = placeholderIPv6
        default: record = nil
        }

        var reply = [UInt8]()
        reply += [query[0], query[1]]
        // QR=1, RD copied from the request, RA=1, RCODE=0.
        reply += [0x81 | (query[2] & 0x01), 0x80]
        reply += [0x00, 0x01]                                   // QDCOUNT
        reply += record == nil ? [0x00, 0x00] : [0x00, 0x01]    // ANCOUNT
        reply += [0x00, 0x00, 0x00, 0x00]                       // NSCOUNT, ARCOUNT
        reply += query[12..<questionEnd]

        if let record {
            reply += [0xC0, 0x0C]                               // name: pointer back to QNAME
            reply += [UInt8(type >> 8), UInt8(type & 0xFF)]
            reply += [0x00, 0x01]                               // class IN
            reply += [0x00, 0x00, 0x00, 0x3C]                   // TTL 60
            reply += [UInt8(record.count >> 8), UInt8(record.count & 0xFF)]
            reply += record
        }
        return reply
    }
}
