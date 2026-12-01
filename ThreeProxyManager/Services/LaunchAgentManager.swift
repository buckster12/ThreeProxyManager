import Foundation

/// Installs, removes and pokes the per-profile LaunchAgent.
///
/// The agent lives in `~/Library/LaunchAgents`, runs in the user's GUI domain and
/// therefore cannot bind ports below 1024 — the validator warns about that separately.
struct LaunchAgentManager: Sendable {
    /// What launchd reports for a label.
    enum AgentState: Equatable, Sendable {
        case notInstalled
        case installedNotLoaded
        case loaded(pid: Int32?, lastExitStatus: Int32?)
    }

    static let launchctl = "/bin/launchctl"

    let paths: AppPaths

    init(paths: AppPaths = .shared) {
        self.paths = paths
    }

    var guiDomain: String { "gui/\(getuid())" }

    func serviceTarget(for profile: ProxyProfile) -> String {
        "\(guiDomain)/\(paths.launchAgentLabel(for: profile))"
    }

    // MARK: - plist

    func plistData(for profile: ProxyProfile, binaryPath: String,
                   preferences: Preferences) throws -> Data {
        let configPath = paths.configFile(for: profile).path(percentEncoded: false)
        var plist: [String: Any] = [
            "Label": paths.launchAgentLabel(for: profile),
            "ProgramArguments": [binaryPath, configPath],
            "RunAtLoad": preferences.startAtLogin,
            "KeepAlive": preferences.keepAlive,
            "ProcessType": "Interactive",
            "StandardOutPath": paths.programLogFile(for: profile).path(percentEncoded: false),
            "StandardErrorPath": paths.programLogFile(for: profile).path(percentEncoded: false),
            "WorkingDirectory": paths.root.path(percentEncoded: false),
        ]
        plist["EnvironmentVariables"] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"]
        // Тот же лимит дескрипторов, что и у дочернего процесса: иначе 3proxy занижает maxconn.
        plist["SoftResourceLimits"] = ["NumberOfFiles": 8192]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    @discardableResult
    func install(profile: ProxyProfile, binaryPath: String,
                 preferences: Preferences) async throws -> URL {
        try FileManager.default.createDirectory(at: paths.launchAgentsDirectory,
                                                withIntermediateDirectories: true)
        let url = paths.launchAgentPlist(for: profile)
        let data = try plistData(for: profile, binaryPath: binaryPath, preferences: preferences)
        try data.write(to: url, options: .atomic)

        // Re-register so launchd picks up the new plist.
        _ = await Shell.run(Self.launchctl, ["bootout", serviceTarget(for: profile)])
        let result = await Shell.run(Self.launchctl, ["bootstrap", guiDomain, url.path(percentEncoded: false)])
        if case .success(let command) = result, !command.succeeded {
            throw DaemonError.launchctlFailed("bootstrap: \(command.message)")
        }
        return url
    }

    func uninstall(profile: ProxyProfile) async {
        _ = await Shell.run(Self.launchctl, ["bootout", serviceTarget(for: profile)])
        try? FileManager.default.removeItem(at: paths.launchAgentPlist(for: profile))
    }

    /// Starts (or restarts) the job. `kickstart -k` kills the running copy first, which is
    /// exactly what "apply the new config" needs.
    func kickstart(profile: ProxyProfile, restart: Bool) async throws {
        var arguments = ["kickstart"]
        if restart { arguments.append("-k") }
        arguments.append(serviceTarget(for: profile))
        guard case .success(let result) = await Shell.run(Self.launchctl, arguments) else {
            throw DaemonError.launchctlFailed("kickstart не запустился")
        }
        if !result.succeeded {
            throw DaemonError.launchctlFailed("kickstart: \(result.message)")
        }
    }

    func stop(profile: ProxyProfile) async throws {
        // `kill -TERM` stops the process; with KeepAlive set, `bootout` is the honest stop.
        guard case .success(let result) = await Shell.run(Self.launchctl, ["bootout", serviceTarget(for: profile)]) else {
            throw DaemonError.launchctlFailed("bootout не запустился")
        }
        // 3: no such process — already stopped, which is not an error for us.
        if !result.succeeded, result.status != 3, !result.message.contains("No such process") {
            throw DaemonError.launchctlFailed("bootout: \(result.message)")
        }
    }

    func state(of profile: ProxyProfile) async -> AgentState {
        guard FileManager.default.fileExists(atPath: paths.launchAgentPlist(for: profile).path) else {
            return .notInstalled
        }
        guard case .success(let result) = await Shell.run(Self.launchctl, ["print", serviceTarget(for: profile)], timeout: 10),
              result.succeeded
        else { return .installedNotLoaded }
        return .loaded(pid: Self.integer(named: "pid", in: result.standardOutput),
                       lastExitStatus: Self.integer(named: "last exit code", in: result.standardOutput))
    }

    /// `launchctl print` emits `key = value` lines; pull one integer out of the dump.
    static func integer(named key: String, in output: String) -> Int32? {
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard name == key else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if let number = Int32(value) { return number }
        }
        return nil
    }
}
