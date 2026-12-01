import Foundation

/// Every file the app owns lives under one Application Support folder, so a profile's
/// config, pidfile and log can be found (and removed) by profile slug alone.
struct AppPaths: Sendable {
    static let shared = AppPaths()

    let root: URL

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
            self.root = base.appending(path: "ThreeProxyManager", directoryHint: .isDirectory)
        }
    }

    var profilesFile: URL { root.appending(path: "profiles.json") }
    var preferencesFile: URL { root.appending(path: "preferences.json") }
    var configsDirectory: URL { root.appending(path: "configs", directoryHint: .isDirectory) }
    /// Root of the 3proxy builds the app made itself.
    var toolsDirectory: URL { root.appending(path: "tools", directoryHint: .isDirectory) }
    /// One subdirectory per installed version, so an upgrade never overwrites a working build.
    var toolVersionsDirectory: URL { toolsDirectory.appending(path: "versions", directoryHint: .isDirectory) }
    var logsDirectory: URL { root.appending(path: "logs", directoryHint: .isDirectory) }
    var runDirectory: URL { root.appending(path: "run", directoryHint: .isDirectory) }

    var launchAgentsDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    }

    /// Each launched browser gets its own profile directory: Chromium only applies proxy
    /// flags when it starts a fresh instance, and the user's real profile stays untouched.
    var browserProfilesDirectory: URL {
        root.appending(path: "browsers", directoryHint: .isDirectory)
    }

    func browserProfile(for bundleIdentifier: String) -> URL {
        browserProfilesDirectory.appending(path: bundleIdentifier, directoryHint: .isDirectory)
    }

    func toolVersionDirectory(_ version: String) -> URL {
        toolVersionsDirectory.appending(path: version, directoryHint: .isDirectory)
    }

    /// Where a managed build of `version` keeps its executable.
    func managedBinary(version: String) -> URL {
        toolVersionDirectory(version).appending(path: "bin/3proxy")
    }

    /// Where a managed build of `version` keeps its `*.ld.so` plugins, if any were installed.
    func managedPluginsDirectory(version: String) -> URL {
        toolVersionDirectory(version).appending(path: "lib", directoryHint: .isDirectory)
    }

    /// Versions with a usable executable, newest first. Read off the file system rather than
    /// a manifest, so a half-removed install cannot make the app point at a missing binary.
    var installedToolVersions: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: toolVersionsDirectory.path)) ?? []
        return names
            .filter { FileManager.default.isExecutableFile(atPath: managedBinary(version: $0).path) }
            .sorted { AppPaths.isVersion($0, newerThan: $1) }
    }

    /// Numeric component-wise compare, so 0.9.10 sorts above 0.9.5.
    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return lhs > rhs
    }

    func configFile(for profile: ProxyProfile) -> URL {
        configsDirectory.appending(path: "\(profile.slug).cfg")
    }

    func logFile(for profile: ProxyProfile) -> URL {
        logsDirectory.appending(path: "\(profile.slug).log")
    }

    /// The file 3proxy is actually writing to.
    ///
    /// With rotation on (`log <file> D`) 3proxy appends the period to the name —
    /// `proxy.log` becomes `proxy.log.2026.09.23` — so watching the bare name shows an empty
    /// pane forever. Picks the newest file that starts with the configured name.
    func currentLogFile(for profile: ProxyProfile) -> URL {
        let base = logFile(for: profile)
        let name = base.lastPathComponent
        let manager = FileManager.default
        let entries = (try? manager.contentsOfDirectory(atPath: logsDirectory.path(percentEncoded: false))) ?? []
        let candidates = entries.filter { $0 == name || $0.hasPrefix(name + ".") }
        guard !candidates.isEmpty else { return base }

        let newest = candidates
            .map { logsDirectory.appending(path: $0) }
            .max { left, right in
                let leftDate = (try? left.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rightDate = (try? right.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return leftDate < rightDate
            }
        return newest ?? base
    }

    func pidFile(for profile: ProxyProfile) -> URL {
        runDirectory.appending(path: "\(profile.slug).pid")
    }

    /// Журнал программы: что делало приложение (запуск, остановка, кто держит порт, чем
    /// кончился процесс) вперемешку со stdout/stderr самого 3proxy. Отдельно от лога
    /// подключений, где эти строки тонут среди трафика.
    ///
    /// Все пишущие открывают файл с `O_APPEND`, поэтому его можно обрезать на ходу.
    func programLogFile(for profile: ProxyProfile) -> URL {
        logsDirectory.appending(path: "\(profile.slug).program.log")
    }

    func launchAgentLabel(for profile: ProxyProfile) -> String {
        "dev.local.threeproxymanager.\(profile.slug)"
    }

    func launchAgentPlist(for profile: ProxyProfile) -> URL {
        launchAgentsDirectory.appending(path: "\(launchAgentLabel(for: profile)).plist")
    }

    /// Creates the directory tree. Called before every write; cheap and idempotent.
    func ensureDirectories() throws {
        for url in [root, configsDirectory, logsDirectory, runDirectory, toolsDirectory, toolVersionsDirectory] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
