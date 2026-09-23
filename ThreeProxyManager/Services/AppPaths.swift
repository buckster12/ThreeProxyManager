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
    var logsDirectory: URL { root.appending(path: "logs", directoryHint: .isDirectory) }
    var runDirectory: URL { root.appending(path: "run", directoryHint: .isDirectory) }

    var launchAgentsDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    }

    func configFile(for profile: ProxyProfile) -> URL {
        configsDirectory.appending(path: "\(profile.slug).cfg")
    }

    func logFile(for profile: ProxyProfile) -> URL {
        logsDirectory.appending(path: "\(profile.slug).log")
    }

    func pidFile(for profile: ProxyProfile) -> URL {
        runDirectory.appending(path: "\(profile.slug).pid")
    }

    func stdoutFile(for profile: ProxyProfile) -> URL {
        logsDirectory.appending(path: "\(profile.slug).launchd.log")
    }

    func launchAgentLabel(for profile: ProxyProfile) -> String {
        "dev.local.threeproxymanager.\(profile.slug)"
    }

    func launchAgentPlist(for profile: ProxyProfile) -> URL {
        launchAgentsDirectory.appending(path: "\(launchAgentLabel(for: profile)).plist")
    }

    /// Creates the directory tree. Called before every write; cheap and idempotent.
    func ensureDirectories() throws {
        for url in [root, configsDirectory, logsDirectory, runDirectory] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
