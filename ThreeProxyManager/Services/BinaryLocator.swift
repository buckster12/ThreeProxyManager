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

    /// Returns the first usable path: the override if it works, then the known locations,
    /// then whatever `PATH` resolves.
    static func resolve(override: String?) -> String? {
        if let override, !override.trimmed.isEmpty {
            return isExecutable(override.trimmed) ? override.trimmed : nil
        }
        if let known = candidates.first(where: isExecutable) { return known }
        return resolveFromPath()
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
        // 3proxy has no --version flag; it prints its banner on stderr when told to
        // read a config that does not exist.
        guard case .success(let result) = await Shell.run(path, ["/dev/null"], timeout: 5) else { return nil }
        let text = result.standardError.isEmpty ? result.standardOutput : result.standardError
        let line = text.split(separator: "\n").first { $0.lowercased().contains("3proxy") }
        return line.map { String($0).trimmed }
    }
}
