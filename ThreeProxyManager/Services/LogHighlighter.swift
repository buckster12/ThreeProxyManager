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
            // `00000` is 3proxy's way of saying the request completed.
            return code.allSatisfy { $0 == "0" } ? .ok : .error
        }

        let lowered = trimmed.lowercased()
        if errorWords.contains(where: lowered.contains) { return .error }
        if warningWords.contains(where: lowered.contains) { return .warning }
        return .neutral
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
