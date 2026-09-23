import Foundation

/// Directives that appear once, before any service block.
struct GlobalSettings: Codable, Hashable, Sendable {
    /// `nserver` entries. Empty falls back to the system resolver.
    var nameservers: [String] = ["1.1.1.1", "8.8.8.8"]
    /// `nscache` size in records. 0 disables the DNS cache.
    var dnsCacheRecords: Int = 65536
    /// `timeouts` — 3proxy expects nine values.
    var timeouts: String = "1 5 30 60 180 1800 15 60"
    /// `maxconn` — global connection cap. 0 omits the directive.
    var maxConnections: Int = 200
    /// `stacksize` in bytes. 0 omits the directive.
    var stackSize: Int = 0

    var logDestination: LogDestination = .file
    /// Used when `logDestination == .file`. Empty means "use the managed log path".
    var logPath: String = ""
    var logRotation: LogRotation = .daily
    /// `rotate` — how many rotated files to keep. 0 omits the directive.
    var rotateCount: Int = 7
    /// `logformat`. Empty omits the directive.
    var logFormat: String = "L%Y-%m-%d %H:%M:%S %z %N.%p %E %U %C:%c %R:%r %O %I %h %T"
    /// `daemon` — required when 3proxy is started by launchd with `RunAtLoad`.
    /// Off means 3proxy stays in the foreground, which is what launchd wants.
    var runInBackground: Bool = false
    /// `pidfile`. Empty means "use the managed path".
    var pidFilePath: String = ""

    /// Anything else the user wants at the top of the config, verbatim.
    var extraDirectives: String = ""

    static let `default` = GlobalSettings()
}
