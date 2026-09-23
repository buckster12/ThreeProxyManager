import Foundation

/// A problem found in a profile before it is written to disk or started.
struct ValidationIssue: Identifiable, Hashable, Sendable {
    enum Severity: Int, Comparable, Sendable {
        case warning
        case error

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

        var symbolName: String { self == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill" }
    }

    var id = UUID()
    var severity: Severity
    var message: String
    /// Service the issue belongs to, when it is not profile-wide.
    var serviceID: UUID?
}

/// Checks a profile for the mistakes that make 3proxy refuse to start — or start and
/// then quietly refuse every connection.
struct ConfigValidator: Sendable {
    func validate(_ profile: ProxyProfile, binaryPath: String?) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        if binaryPath == nil {
            issues.append(.init(severity: .error,
                                message: "Не найден исполняемый файл 3proxy. Укажите путь в настройках."))
        }
        if profile.enabledServices.isEmpty {
            issues.append(.init(severity: .error, message: "В профиле нет включённых сервисов."))
        }

        var seenPorts: [String: String] = [:]
        for service in profile.enabledServices {
            let label = service.displayName

            if !(1...65535).contains(service.port) {
                issues.append(.init(severity: .error, message: "\(label): порт \(service.port) вне диапазона 1–65535.",
                                    serviceID: service.id))
            } else if service.port < 1024 {
                issues.append(.init(severity: .warning,
                                    message: "\(label): порт \(service.port) привилегированный — LaunchAgent пользователя его не займёт, нужен запуск от root.",
                                    serviceID: service.id))
            }

            let key = "\(service.bindAddress.trimmed.isEmpty ? "*" : service.bindAddress.trimmed):\(service.port)"
            if let other = seenPorts[key] {
                issues.append(.init(severity: .error, message: "\(label) и \(other) слушают один адрес \(key).",
                                    serviceID: service.id))
            } else {
                seenPorts[key] = label
            }

            if service.kind.needsTarget {
                if service.targetHost.trimmed.isEmpty {
                    issues.append(.init(severity: .error, message: "\(label): не задан хост назначения.",
                                        serviceID: service.id))
                }
                if !(1...65535).contains(service.targetPort) {
                    issues.append(.init(severity: .error, message: "\(label): порт назначения вне диапазона.",
                                        serviceID: service.id))
                }
            }

            if service.requiresCredentials, profile.enabledUsers.isEmpty {
                issues.append(.init(severity: .error,
                                    message: "\(label): включена авторизация strong, но не создано ни одного пользователя.",
                                    serviceID: service.id))
            }

            let allRules = profile.globalRules + service.rules
            if service.authMethods.contains(.none), !allRules.isEmpty {
                issues.append(.init(severity: .warning,
                                    message: "\(label): при auth none правила доступа игнорируются — прокси открыт для всех.",
                                    serviceID: service.id))
            }
            if !service.authMethods.contains(.none), allRules.filter({ $0.action == .allow }).isEmpty {
                issues.append(.init(severity: .warning,
                                    message: "\(label): нет ни одного allow-правила — по умолчанию 3proxy запретит всё.",
                                    serviceID: service.id))
            }
            if service.bindAddress.trimmed.isEmpty {
                issues.append(.init(severity: .warning,
                                    message: "\(label): сервис слушает все интерфейсы. Укажите 127.0.0.1, если прокси нужен только локально.",
                                    serviceID: service.id))
            }

            for rule in allRules where rule.action == .allow && rule.isEmpty {
                issues.append(.init(severity: .warning,
                                    message: "\(label): правило allow без ограничений разрешает доступ откуда угодно.",
                                    serviceID: service.id))
            }

            let knownUsers = Set(profile.enabledUsers.map(\.username.trimmed))
            for rule in allRules {
                for user in rule.users.split(separator: ",").map({ String($0).trimmed })
                where !user.isEmpty && !knownUsers.contains(user) {
                    issues.append(.init(severity: .warning,
                                        message: "\(label): в правиле указан неизвестный пользователь «\(user)».",
                                        serviceID: service.id))
                }
            }
        }

        for user in profile.users where user.isEnabled {
            if user.username.trimmed.isEmpty {
                issues.append(.init(severity: .error, message: "У пользователя не заполнено имя."))
            }
            if user.kind != .system, user.secret.isEmpty {
                issues.append(.init(severity: .error,
                                    message: "У пользователя «\(user.username)» пустой пароль."))
            }
            if user.username.contains(":") {
                issues.append(.init(severity: .error,
                                    message: "Имя «\(user.username)» содержит «:» — 3proxy разбирает его как разделитель."))
            }
        }

        if profile.global.runInBackground {
            issues.append(.init(severity: .warning,
                                message: "Директива daemon включена: launchd не увидит процесс и будет перезапускать его. Для запуска через LaunchAgent её лучше выключить."))
        }
        return issues
    }
}

extension Array where Element == ValidationIssue {
    var errors: [ValidationIssue] { filter { $0.severity == .error } }
    var warnings: [ValidationIssue] { filter { $0.severity == .warning } }
    var hasErrors: Bool { !errors.isEmpty }
}
