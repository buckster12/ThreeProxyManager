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
    /// Upstreams known for this service. Only one of them ends up in the config.
    var parents: [ParentProxy] = []
    /// Which upstream the traffic actually goes through; the rest stay as candidates.
    ///
    /// `nil` — or an id whose upstream has been deleted — falls back to the first usable one,
    /// so profiles saved before this field existed still render a `parent`.
    var activeParentID: UUID?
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

    /// Upstreams complete enough to be written out at all.
    var usableParents: [ParentProxy] { parents.filter { !$0.host.trimmed.isEmpty } }

    /// The single upstream `ConfigRenderer` chains through.
    var activeParent: ParentProxy? {
        let usable = usableParents
        if let id = activeParentID, let chosen = usable.first(where: { $0.id == id }) { return chosen }
        return usable.first
    }

    func isActiveParent(_ parent: ParentProxy) -> Bool { activeParent?.id == parent.id }

    /// Меняет тип уже добавленных апстримов. Адрес, логин и выбор активного не трогает.
    /// Возвращает id тех, у кого тип действительно сменился, — их прежняя проверка больше
    /// ничего не говорит.
    @discardableResult
    mutating func setParentKind(_ kind: ParentProxy.Kind, for ids: Set<UUID>) -> [UUID] {
        var changed: [UUID] = []
        for index in parents.indices where ids.contains(parents[index].id) && parents[index].kind != kind {
            parents[index].kind = kind
            changed.append(parents[index].id)
        }
        return changed
    }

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
