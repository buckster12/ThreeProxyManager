import Foundation

/// A 3proxy service type — the directive that starts a service block in `3proxy.cfg`.
enum ServiceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case proxy
    case socks
    case pop3p
    case ftppr
    case tcppm
    case udppm
    case dnspr
    case admin

    var id: String { rawValue }

    /// Directive name written into the config file.
    var directive: String { rawValue }

    var displayName: String {
        switch self {
        case .proxy: "HTTP/HTTPS proxy"
        case .socks: "SOCKS 4/5"
        case .pop3p: "POP3 proxy"
        case .ftppr: "FTP proxy"
        case .tcppm: "TCP port mapper"
        case .udppm: "UDP port mapper"
        case .dnspr: "DNS proxy"
        case .admin: "Web admin"
        }
    }

    var summary: String {
        switch self {
        case .proxy: "HTTP CONNECT/GET proxy, самый частый режим."
        case .socks: "SOCKS4/4a/5 с поддержкой TCP и UDP-ассоциации."
        case .pop3p: "Прокси для POP3-клиентов."
        case .ftppr: "Прокси для FTP."
        case .tcppm: "Пробрасывает локальный TCP-порт на удалённый хост."
        case .udppm: "Пробрасывает локальный UDP-порт на удалённый хост."
        case .dnspr: "Кэширующий DNS-релей (использует nserver)."
        case .admin: "Встроенная веб-страница со статистикой 3proxy."
        }
    }

    var defaultPort: Int {
        switch self {
        case .proxy: 3128
        case .socks: 1080
        case .pop3p: 110
        case .ftppr: 21
        case .tcppm: 8080
        case .udppm: 5353
        case .dnspr: 53
        case .admin: 8081
        }
    }

    /// Port mappers need an explicit destination; the others do not.
    var needsTarget: Bool { self == .tcppm || self == .udppm }

    /// `-a` (anonymous) and `-n` (no NTLM) only mean something for the HTTP proxy.
    var supportsAnonymity: Bool { self == .proxy }

    var symbolName: String {
        switch self {
        case .proxy: "globe"
        case .socks: "point.3.connected.trianglepath.dotted"
        case .pop3p: "envelope"
        case .ftppr: "folder"
        case .tcppm: "arrow.left.arrow.right"
        case .udppm: "arrow.left.arrow.right.circle"
        case .dnspr: "text.magnifyingglass"
        case .admin: "gauge.with.dots.needle.33percent"
        }
    }
}

/// 3proxy authentication back-ends. Several may be combined, e.g. `auth iponly strong`.
enum AuthMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case iponly
    case strong
    case nbname
    case cache

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "none — без ACL и логина"
        case .iponly: "iponly — только по IP (ACL)"
        case .strong: "strong — логин и пароль"
        case .nbname: "nbname — по NetBIOS-имени"
        case .cache: "cache — кэш предыдущей авторизации"
        }
    }
}

enum RuleAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case allow
    case deny

    var id: String { rawValue }
    var displayName: String { self == .allow ? "allow" : "deny" }
}

/// How a user's password is stored in `users` lines.
enum CredentialKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// `user:CL:password` — plaintext.
    case plain = "CL"
    /// `user:CR:$1$...` — crypt(3) hash.
    case crypt = "CR"
    /// `user:NT:<hash>` — NTLM hash.
    case ntlm = "NT"
    /// `user` — validated against the system password database.
    case system = "SYS"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .plain: "Открытый текст (CL)"
        case .crypt: "crypt-хеш (CR)"
        case .ntlm: "NTLM-хеш (NT)"
        case .system: "Системный пароль"
        }
    }
}

/// Where 3proxy writes its log.
enum LogDestination: String, Codable, CaseIterable, Identifiable, Sendable {
    case file
    case syslog
    case stdout
    case disabled

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .file: "В файл"
        case .syslog: "syslog"
        case .stdout: "stdout"
        case .disabled: "Не логировать"
        }
    }
}

/// `rotate` granularity.
enum LogRotation: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case hourly = "H"
    case daily = "D"
    case weekly = "W"
    case monthly = "M"
    case annually = "Y"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "Без ротации"
        case .hourly: "Каждый час"
        case .daily: "Каждый день"
        case .weekly: "Каждую неделю"
        case .monthly: "Каждый месяц"
        case .annually: "Каждый год"
        }
    }

    /// Suffix appended to `log <path>` — 3proxy takes it as the second argument.
    var directiveArgument: String? { self == .none ? nil : rawValue }
}
