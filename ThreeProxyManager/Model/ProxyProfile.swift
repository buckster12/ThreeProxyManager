import Foundation

/// A complete, named 3proxy configuration.
struct ProxyProfile: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String = "Новый профиль"
    var notes: String = ""
    var global: GlobalSettings = .default
    var users: [ProxyUser] = []
    /// ACL lines emitted before the service blocks.
    var globalRules: [AccessRule] = []
    var services: [ProxyService] = []
    var updatedAt: Date = Date()

    /// Filesystem-safe stem used for the generated config, log and launchd label.
    var slug: String {
        let allowed = CharacterSet.alphanumerics
        let scalars = name.lowercased().unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(scalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "profile-\(id.uuidString.prefix(8).lowercased())" : collapsed
    }

    var enabledServices: [ProxyService] { services.filter(\.isEnabled) }

    var enabledUsers: [ProxyUser] {
        users.filter { $0.isEnabled && !$0.username.trimmed.isEmpty }
    }

    /// Turns password authentication on or off for one service, rewriting its ACL to match.
    ///
    /// The method and the rule have to move together: `strong` matches user names while
    /// `iponly` matches addresses, so a rule written for one never matches the other.
    /// Flipping only the method would leave a service that authenticates nobody — or one
    /// whose every request is denied.
    mutating func setRequiresCredentials(_ required: Bool, forServiceAt index: Int,
                                         defaultUsername: String = "proxy") {
        guard services.indices.contains(index) else { return }
        if required {
            // Never discard what an imported profile brought along: the first user is
            // reused and only made usable, not replaced.
            if users.isEmpty {
                users = [ProxyUser(username: defaultUsername, kind: .plain, secret: "")]
            }
            if users[0].username.trimmed.isEmpty { users[0].username = defaultUsername }
            users[0].isEnabled = true
            services[index].authMethods = [.strong]
            services[index].rules = [AccessRule(action: .allow, users: users[0].username)]
        } else {
            services[index].authMethods = [.iponly]
            services[index].rules = [AccessRule(action: .allow, sources: "127.0.0.1")]
        }
    }

    /// Renames the single basic-mode user and follows the rename into the ACLs that name it.
    mutating func renameBasicUser(to newName: String) {
        guard !users.isEmpty else { return }
        let old = users[0].username.trimmed
        users[0].username = newName
        guard !old.isEmpty else { return }
        for serviceIndex in services.indices {
            for ruleIndex in services[serviceIndex].rules.indices
            where services[serviceIndex].rules[ruleIndex].users.trimmed == old {
                services[serviceIndex].rules[ruleIndex].users = newName
            }
        }
    }

    /// True when every upstream actually in use resolves names on its own side.
    ///
    /// The gate for ``StubResolver``: 3proxy throws the resolved address away only for a
    /// `+` parent. For a plain `socks5` it connects to that address, so a placeholder answer
    /// would send traffic nowhere. A service with no upstream at all renders as `deny *` and
    /// has no say either way.
    var upstreamsResolveRemotely: Bool {
        let inUse = enabledServices.compactMap(\.activeParent)
        return !inUse.isEmpty && inUse.allSatisfy { $0.kind.resolvesRemotely }
    }

    /// Keeps one service and drops the rest — the way out of a profile that carries more
    /// proxies than the single supported scenario needs.
    mutating func keepOnlyService(at index: Int) {
        guard services.indices.contains(index) else { return }
        services = [services[index]]
    }

    /// A ready-to-run profile: one local HTTP proxy, no authentication.
    ///
    /// HTTP rather than SOCKS, because the browser is the only client this app aims at and
    /// Chromium handles an HTTP proxy better on both counts that matter: it can prompt for
    /// a password (it cannot for SOCKS5 at all), and it hands the host name to the proxy in
    /// `CONNECT` instead of resolving it locally, so no `--host-resolver-rules` workaround
    /// stands between the user and a page that loads. What goes out is a SOCKS5 `parent`
    /// either way.
    ///
    /// Exactly one service, because a second one never receives the upstream and therefore
    /// renders as `deny *` — a proxy that looks configured and refuses everything.
    static func starter() -> ProxyProfile {
        var profile = ProxyProfile()
        profile.name = "Локальный прокси"
        profile.notes = "HTTP на 3128, доступ только с этой машины, наружу — через апстрим."

        var http = ProxyService.makeDefault(kind: .proxy)
        http.name = "HTTP 3128"
        http.authMethods = [.iponly]
        http.rules = [AccessRule(action: .allow, sources: "127.0.0.1")]

        profile.services = [http]
        return profile
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
