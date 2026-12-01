import Foundation

/// One `allow`/`deny` ACL line.
///
/// 3proxy syntax: `allow <userlist> <sourcelist> <targetlist> <targetportlist> <operationlist>`.
/// Any field may be `*` (or omitted when all the trailing fields are `*`).
struct AccessRule: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var action: RuleAction = .allow
    /// Comma-separated user names, or empty for "any".
    var users: String = ""
    /// Comma-separated source addresses/CIDRs, e.g. `192.168.0.0/24`.
    var sources: String = ""
    /// Comma-separated destination hosts/CIDRs, e.g. `*.example.com`.
    var targets: String = ""
    /// Comma-separated ports or ranges, e.g. `80,443,1024-65535`.
    var ports: String = ""
    /// Comma-separated operations, e.g. `CONNECT,HTTP_GET,HTTPS`.
    var operations: String = ""
    var comment: String = ""

    static let knownOperations = [
        "CONNECT", "BIND", "UDPASSOC", "ICMPASSOC", "HTTP_GET", "HTTP_PUT",
        "HTTP_POST", "HTTP_HEAD", "HTTP_CONNECT", "HTTP_OTHER", "HTTP",
        "HTTPS", "FTP_GET", "FTP_PUT", "FTP_LIST", "FTP_DATA", "FTP", "ADMIN",
    ]

    /// Fields in config order, so the renderer can drop trailing `*`s.
    var orderedFields: [String] { [users, sources, targets, ports, operations] }

    var isEmpty: Bool { orderedFields.allSatisfy { $0.trimmed.isEmpty } }

    /// Short human-readable form for list rows.
    var summary: String {
        let parts = [
            users.trimmed.isEmpty ? "любой юзер" : "users: \(users.trimmed)",
            sources.trimmed.isEmpty ? "любой источник" : "from: \(sources.trimmed)",
            targets.trimmed.isEmpty ? "любая цель" : "to: \(targets.trimmed)",
            ports.trimmed.isEmpty ? nil : "ports: \(ports.trimmed)",
            operations.trimmed.isEmpty ? nil : operations.trimmed,
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }
}

/// An upstream proxy for the `parent` directive.
///
/// 3proxy syntax: `parent <weight> <type> <ip> <port> <user> <password>`.
struct ParentProxy: Codable, Identifiable, Hashable, Sendable {
    /// Chain type accepted by the `parent` directive.
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case http
        case connect
        case connectPlus = "connect+"
        case socks4
        case socks4Plus = "socks4+"
        case socks5
        case socks5Plus = "socks5+"
        case tls
        case extip

        var id: String { rawValue }
        var displayName: String { rawValue }

        /// The `+` forms hand the host name to the upstream instead of resolving it here —
        /// 3proxy's spelling of what SOCKS clients call `socks5h`.
        var resolvesRemotely: Bool { rawValue.hasSuffix("+") }

        /// Проверка апстрима говорит только на SOCKS5. Апстрим другого типа она признала бы
        /// мёртвым — «это не SOCKS5», — и «Удалить мёртвые» снесла бы рабочий прокси.
        var isCheckable: Bool { self == .socks5 || self == .socks5Plus }
    }

    var id: UUID = UUID()
    /// 1000 means "always use"; smaller values spread load across several parents.
    var weight: Int = 1000
    var kind: Kind = .http
    var host: String = ""
    var port: Int = 3128
    var username: String = ""
    var password: String = ""
}
