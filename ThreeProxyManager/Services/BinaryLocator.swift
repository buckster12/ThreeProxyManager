import Foundation

/// Finds the `3proxy` executable. Homebrew dropped the formula, so installs end up in
/// wildly different places — hence a candidate list plus a user-configurable override.
struct BinaryLocator: Sendable {
    static let candidates = [
        "/opt/homebrew/bin/3proxy",
        "/opt/homebrew/sbin/3proxy",
        "/usr/local/bin/3proxy",
        "/usr/local/sbin/3proxy",
        "/usr/local/3proxy/bin/3proxy",
        "/opt/3proxy/bin/3proxy",
        "/usr/bin/3proxy",
        "/usr/sbin/3proxy",
    ]

    /// Returns the first usable path: the override if it works, then a build the app made
    /// itself, then the known locations, then whatever `PATH` resolves.
    ///
    /// The managed build wins over `/usr/local/bin` on purpose — it is the one the app knows
    /// the provenance of, and the one an in-app update replaces.
    static func resolve(override: String?, paths: AppPaths = .shared) -> String? {
        if let override, !override.trimmed.isEmpty {
            return isExecutable(override.trimmed) ? override.trimmed : nil
        }
        if let managed = managedPath(paths: paths) { return managed }
        if let known = candidates.first(where: isExecutable) { return known }
        return resolveFromPath()
    }

    /// Newest managed build, as an absolute real path — LaunchAgent plists carry it verbatim
    /// and launchd resolves nothing for us.
    static func managedPath(paths: AppPaths = .shared) -> String? {
        for version in paths.installedToolVersions {
            let path = paths.managedBinary(version: version).path(percentEncoded: false)
            if isExecutable(path) { return path }
        }
        return nil
    }

    static func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    private static func resolveFromPath() -> String? {
        let searchPath = ProcessInfo.processInfo.environment["PATH"]
            ?? "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
        for directory in searchPath.split(separator: ":") {
            let candidate = "\(directory)/3proxy"
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    /// Best-effort version string, used only for display.
    static func version(of path: String) async -> String? {
        // 3proxy has no --version flag. Its usage text — the only place the version appears —
        // is printed solely when it gets *more than one* argument (src/3proxy.c: `argc > 2`).
        // With none it reads a config from stdin, and with one it starts the daemon and never
        // returns: both hang until the timeout instead of answering.
        guard case .success(let result) = await Shell.run(path, ["--version", "--version"], timeout: 5)
        else { return nil }
        let text = result.standardError.isEmpty ? result.standardOutput : result.standardError
        let line = text.split(separator: "\n").first { $0.lowercased().contains("3proxy") }
        return line.map { String($0).trimmed }
    }
}
