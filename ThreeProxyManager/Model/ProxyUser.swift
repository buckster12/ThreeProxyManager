import Foundation

/// One entry of the `users` directive.
struct ProxyUser: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var username: String = ""
    var kind: CredentialKind = .plain
    /// Plaintext password, crypt hash or NTLM hash depending on `kind`; unused for `.system`.
    var secret: String = ""
    var isEnabled: Bool = true
    var comment: String = ""

    /// The `user:TYPE:secret` token written into the config.
    var configToken: String {
        let name = username.trimmed
        switch kind {
        case .system:
            return name
        case .plain, .crypt, .ntlm:
            return "\(name):\(kind.rawValue):\(secret)"
        }
    }
}
