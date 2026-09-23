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

    /// A ready-to-run profile: one local HTTP proxy, one SOCKS5, no authentication.
    static func starter() -> ProxyProfile {
        var profile = ProxyProfile()
        profile.name = "Локальный прокси"
        profile.notes = "HTTP на 3128 и SOCKS5 на 1080, доступ только с этой машины."

        var http = ProxyService.makeDefault(kind: .proxy)
        http.name = "HTTP 3128"
        http.authMethods = [.iponly]
        http.rules = [AccessRule(action: .allow, sources: "127.0.0.1")]

        var socks = ProxyService.makeDefault(kind: .socks)
        socks.name = "SOCKS5 1080"
        socks.authMethods = [.iponly]
        socks.rules = [AccessRule(action: .allow, sources: "127.0.0.1")]

        profile.services = [http, socks]
        return profile
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
