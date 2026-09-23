import Foundation
import Observation

enum DaemonError: LocalizedError {
    case binaryNotFound
    case launchctlFailed(String)
    case processFailed(String)
    case configInvalid([ValidationIssue])

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            "Не найден исполняемый файл 3proxy."
        case .launchctlFailed(let details):
            "launchctl вернул ошибку — \(details)"
        case .processFailed(let details):
            "3proxy не запустился — \(details)"
        case .configInvalid(let issues):
            "Конфиг не прошёл проверку:\n" + issues.errors.map { "• " + $0.message }.joined(separator: "\n")
        }
    }
}

/// How the daemon is supervised.
enum RunMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// launchd owns the process: survives logout/login and can restart on crash.
    case launchAgent
    /// The app owns the process: dies with the app, but needs nothing installed.
    case foreground

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .launchAgent: "LaunchAgent (launchd)"
        case .foreground: "Дочерний процесс приложения"
        }
    }

    var explanation: String {
        switch self {
        case .launchAgent:
            "Ставит ~/Library/LaunchAgents/<label>.plist. Прокси живёт после закрытия приложения и поднимается при входе в систему."
        case .foreground:
            "3proxy запускается как дочерний процесс и останавливается вместе с приложением. Ничего в системе не прописывается."
        }
    }
}

/// Live state of one profile's daemon.
struct DaemonStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    var phase: Phase = .stopped
    var pid: Int32?
    var lastExitStatus: Int32?
    var agentInstalled = false
    /// Ports from the profile that answered a TCP connect.
    var listeningPorts: [Int] = []
    var checkedAt: Date?

    var isRunning: Bool { phase == .running }

    var summary: String {
        switch phase {
        case .stopped: "Остановлен"
        case .starting: "Запускается…"
        case .running: pid.map { "Работает (pid \($0))" } ?? "Работает"
        case .failed(let reason): "Ошибка: \(reason)"
        }
    }
}

/// Starts, stops and watches 3proxy for the selected profile.
@MainActor
@Observable
final class DaemonController {
    private(set) var status = DaemonStatus()
    var runMode: RunMode = .foreground

    private let paths: AppPaths
    private let agents: LaunchAgentManager
    private var childProcess: Process?
    private var childProfileID: UUID?

    init(paths: AppPaths = .shared) {
        self.paths = paths
        self.agents = LaunchAgentManager(paths: paths)
    }

    // MARK: - Lifecycle

    func start(profile: ProxyProfile, binaryPath: String, preferences: Preferences) async throws {
        status.phase = .starting
        // Предыдущий сеанс приложения мог оставить работающий 3proxy: он держит порт и
        // продолжает отдавать старый конфиг, а приложение о нём не знает. Тогда новый
        // процесс не занимает порт, статус врёт, и трафик идёт по старым правилам.
        await killOrphans(for: profile)
        do {
            switch runMode {
            case .launchAgent:
                try await agents.install(profile: profile, binaryPath: binaryPath, preferences: preferences)
                try await agents.kickstart(profile: profile, restart: true)
            case .foreground:
                try startChild(profile: profile, binaryPath: binaryPath)
            }
        } catch {
            status.phase = .failed(error.localizedDescription)
            throw error
        }
        // Give 3proxy a moment to bind, and look more than once: a bad config kills it
        // immediately, a good one may need a beat to open its ports.
        for attempt in 0..<4 {
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 400 : 350))
            await refresh(profile: profile)
            if status.phase == .running { return }
            if case .failed = status.phase { break }
        }
        // Anything other than "running" here is a failed start, not a quiet success. Saying
        // «перезапущен» while the daemon is dead is worse than saying nothing.
        let reason: String
        if case .failed(let details) = status.phase {
            reason = details
        } else {
            reason = "процесс не поднялся"
        }
        status.phase = .failed(reason)
        throw DaemonError.processFailed(lastLogLine(for: profile).map { "\(reason) — \($0)" } ?? reason)
    }

    /// Last meaningful line 3proxy printed, which is where a rejected config shows up
    /// («Unknown command: …»). Without it the user only sees that nothing started.
    private func lastLogLine(for profile: ProxyProfile) -> String? {
        let url = paths.stdoutFile(for: profile)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmed }
            .last { !$0.isEmpty }
    }

    func stop(profile: ProxyProfile) async throws {
        switch runMode {
        case .launchAgent:
            try await agents.stop(profile: profile)
        case .foreground:
            stopChild()
        }
        await killOrphans(for: profile)
        try? await Task.sleep(for: .milliseconds(250))
        await refresh(profile: profile)
    }

    func restart(profile: ProxyProfile, binaryPath: String, preferences: Preferences) async throws {
        if runMode == .foreground { stopChild() }
        try await start(profile: profile, binaryPath: binaryPath, preferences: preferences)
    }

    /// Removes the LaunchAgent so nothing is left behind when a profile is deleted.
    func forget(profile: ProxyProfile) async {
        if childProfileID == profile.id { stopChild() }
        await agents.uninstall(profile: profile)
    }

    /// Kills any 3proxy still running against this profile's config file.
    ///
    /// Matched by the config path in the command line: that is what uniquely identifies
    /// *our* daemon, as opposed to a 3proxy the user runs for their own reasons.
    private func killOrphans(for profile: ProxyProfile) async {
        let config = paths.configFile(for: profile).path(percentEncoded: false)
        guard case .success(let found) = await Shell.run("/usr/bin/pgrep", ["-f", config], timeout: 5),
              found.succeeded
        else { return }

        let pids = found.standardOutput
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32(String($0).trimmed) }
            .filter { $0 > 0 && $0 != ProcessInfo.processInfo.processIdentifier }
        guard !pids.isEmpty else { return }

        for pid in pids { kill(pid, SIGTERM) }
        try? await Task.sleep(for: .milliseconds(300))
        for pid in pids { kill(pid, SIGKILL) }
    }

    // MARK: - Status

    func refresh(profile: ProxyProfile) async {
        var next = DaemonStatus()
        next.checkedAt = Date()
        next.agentInstalled = FileManager.default.fileExists(
            atPath: paths.launchAgentPlist(for: profile).path
        )

        switch runMode {
        case .launchAgent:
            switch await agents.state(of: profile) {
            case .notInstalled:
                next.phase = .stopped
            case .installedNotLoaded:
                next.phase = .stopped
            case .loaded(let pid, let lastExit):
                next.pid = pid
                next.lastExitStatus = lastExit
                if let pid, pid > 0 {
                    next.phase = .running
                } else if let lastExit, lastExit != 0 {
                    next.phase = .failed("код выхода \(lastExit)")
                } else {
                    next.phase = .stopped
                }
            }
        case .foreground:
            if let process = childProcess, process.isRunning, childProfileID == profile.id {
                next.phase = .running
                next.pid = process.processIdentifier
            } else if let process = childProcess, childProfileID == profile.id {
                let code = process.terminationStatus
                next.lastExitStatus = code
                next.phase = code == 0 ? .stopped : .failed("код выхода \(code)")
            } else {
                next.phase = .stopped
            }
        }

        if next.phase == .running {
            var listening: [Int] = []
            for service in profile.enabledServices {
                if await PortProbe.isListening(host: service.bindAddress, port: service.port) {
                    listening.append(service.port)
                }
            }
            next.listeningPorts = listening
            if listening.isEmpty, !profile.enabledServices.isEmpty {
                next.phase = .failed("процесс жив, но ни один порт не слушается — смотрите лог")
            }
        }
        status = next
    }

    // MARK: - Child process mode

    private func startChild(profile: ProxyProfile, binaryPath: String) throws {
        stopChild()
        let process = Process()
        // 3proxy ругается «current open file ulimits are too low» и режет maxconn: macOS даёт
        // процессу 256 дескрипторов, а ему нужно ~400 на сервис. Поднять лимит можно только
        // до exec, поэтому запуск идёт через sh.
        let config = paths.configFile(for: profile).path(percentEncoded: false)
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "ulimit -n 8192 2>/dev/null; exec \"$0\" \"$1\"", binaryPath, config]
        process.currentDirectoryURL = paths.root
        let logURL = paths.stdoutFile(for: profile)
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: Data())
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { _ in
            Task { @MainActor [weak self] in
                guard let self, self.childProfileID == profile.id else { return }
                if self.status.phase == .running || self.status.phase == .starting {
                    self.status.phase = .stopped
                }
            }
        }
        do {
            try process.run()
        } catch {
            throw DaemonError.processFailed(error.localizedDescription)
        }
        childProcess = process
        childProfileID = profile.id
    }

    private func stopChild() {
        guard let process = childProcess else { return }
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        childProcess = nil
        childProfileID = nil
    }
}
