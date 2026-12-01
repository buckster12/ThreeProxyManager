import Foundation

/// How one log line reads at a glance.
enum LogSeverity: Equatable, Sendable {
    /// A request that went through.
    case ok
    case warning
    case error
    /// Bookkeeping: startup banners, thread notices, anything with no verdict in it.
    case neutral
}

/// Classifies log lines so the pane can be read without reading it.
///
/// Two different things end up in that pane. The traffic log is structured — 3proxy writes
/// the result of every request as `%E`, the sixth field, zero when nothing went wrong. The
/// process output is free text from the daemon's own stdout, where the only signal is the
/// wording; that is where a rejected config line shows up, and it is the first place worth
/// looking when the proxy will not start at all.
enum LogHighlighter {
    /// Position of `%E` in the format this app writes — see `GlobalSettings.logFormat`:
    /// `L%Y-%m-%d %H:%M:%S %z %N.%p %E …` splits into date, time, zone, service, code.
    private static let errorCodeField = 4

    private static let errorWords = [
        "error", "unknown command", "failed", "cannot", "can't", "denied",
        "refused", "invalid", "no such", "ошибк", "не удалось",
    ]
    private static let warningWords = ["warning", "deprecated", "предупрежд"]

    static func severity(of line: String) -> LogSeverity {
        let trimmed = line.trimmed
        guard !trimmed.isEmpty else { return .neutral }

        if let code = errorCode(in: trimmed) {
            // Отказ самого сервиса — `bind(): Address already in use` — 3proxy пишет строкой
            // трафика с кодом 00000. По коду она «успешная», и зелёным тонула среди запросов.
            if isSystemCallFailure(message(of: trimmed)) { return .error }
            // `00000` is 3proxy's way of saying the request completed.
            return code.allSatisfy { $0 == "0" } ? .ok : .error
        }

        let lowered = trimmed.lowercased()
        if errorWords.contains(where: lowered.contains) { return .error }
        if warningWords.contains(where: lowered.contains) { return .warning }
        return .neutral
    }

    /// Position of `%T`, the free text at the end of a traffic line.
    private static let textField = 11

    /// Текст в конце строки трафика (`%T`): запрос или сообщение сервиса. Для строки другого
    /// вида — сама строка.
    static func message(of line: String) -> String {
        let trimmed = line.trimmed
        guard errorCode(in: trimmed) != nil else { return trimmed }
        let fields = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count > textField else { return trimmed }
        return fields[textField...].joined(separator: " ")
    }

    /// `bind(): …`, `listen(): …` — так 3proxy сообщает об отказе системного вызова. В
    /// запросе (`CONNECT host:443 HTTP/1.1`) такого не бывает.
    private static func isSystemCallFailure(_ text: String) -> Bool {
        text.range(of: #"^[a-z_]+\(\): "#, options: .regularExpression) != nil
    }

    /// The `%E` field of a traffic line, or nil when this is not one.
    private static func errorCode(in line: String) -> String? {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count > errorCodeField else { return nil }
        let candidate = String(fields[errorCodeField])
        // Always digits and always padded, which is what tells a traffic line apart from a
        // sentence that happens to have five words in front of a number.
        guard candidate.count >= 4, candidate.allSatisfy(\.isNumber) else { return nil }
        return candidate
    }
}
