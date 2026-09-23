import Foundation

/// A single proxy service (one `proxy`/`socks`/`tcppm`/… block in the config).
struct ProxyService: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String = ""
    var isEnabled: Bool = true
    var kind: ServiceKind = .proxy

    var port: Int = ServiceKind.proxy.defaultPort
    /// `-i` — interface the service listens on. Empty means all interfaces.
    var bindAddress: String = "127.0.0.1"
    /// `-e` — source address for outgoing connections. Empty means default route.
    var externalAddress: String = ""

    /// `-a` — hide the client's address from upstream (HTTP proxy only).
    var isAnonymous: Bool = false
    /// `-n` — disable NTLM authentication (HTTP proxy only).
    var disableNTLM: Bool = false

    /// Destination for `tcppm`/`udppm`.
    var targetHost: String = ""
    var targetPort: Int = 0

    var authMethods: [AuthMethod] = [.none]
    /// `maxconn` written right before the service line. 0 keeps the global value.
    var maxConnections: Int = 0
    /// ACL lines that apply to this service only.
    var rules: [AccessRule] = []
    /// `parent` chain applied to this service.
    var parents: [ParentProxy] = []
    /// Extra directives copied verbatim into the service block.
    var extraDirectives: String = ""
    /// Raw flags appended to the service line, e.g. `-ol`.
    var extraOptions: String = ""

    var displayName: String {
        let trimmed = name.trimmed
        return trimmed.isEmpty ? "\(kind.displayName) :\(port)" : trimmed
    }

    var listenDescription: String {
        let host = bindAddress.trimmed.isEmpty ? "*" : bindAddress.trimmed
        return "\(host):\(port)"
    }

    var requiresCredentials: Bool { authMethods.contains(.strong) }

    static func makeDefault(kind: ServiceKind = .proxy) -> ProxyService {
        var service = ProxyService()
        service.kind = kind
        service.port = kind.defaultPort
        service.name = kind.displayName
        if kind.needsTarget {
            service.targetHost = "127.0.0.1"
            service.targetPort = kind.defaultPort
        }
        return service
    }
}
