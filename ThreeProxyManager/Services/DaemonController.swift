import Foundation
import Observation

enum DaemonError: LocalizedError {
    case binaryNotFound
    case launchctlFailed(String)
    case processFailed(String)
    case configInvalid([ValidationIssue])
    case portBusy(Int, PortProbe.Holder?)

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
        case .portBusy(let port, let holder):
            "Порт \(port) уже занят — "
                + (holder.map { "его держит \($0.summary). " } ?? "его держит процесс, которого не видно без прав администратора. ")
                + "3proxy на занятом порту не падает, а живёт без него. Остановите тот процесс или смените порт."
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
    /// Процесс 3proxy существует — независимо от того, слушает ли он что-нибудь.
    var isProcessAlive = false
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

    /// Идёт запуск или остановка. Периодический опрос в это время молчит: иначе он успевает
    /// увидеть процесс, который мы же только что убили, и выставить «код выхода 15».
    private(set) var isTransitioning = false

    func programLog(for profile: ProxyProfile) -> ProgramLog {
        ProgramLog(url: paths.programLogFile(for: profile))
    }

    func start(profile: ProxyProfile, binaryPath: String, preferences: Preferences) async throws {
        isTransitioning = true
        defer { isTransitioning = false }
        status.phase = .starting
        let log = programLog(for: profile)
        log.write("Запуск — \(runMode.displayName): \(binaryPath) \(paths.configFile(for: profile).path(percentEncoded: false))")

        do {
            try await prepareForStart(profile: profile, log: log)
        } catch {
            status.phase = .failed(error.localizedDescription)
            log.write("Не запущен: \(error.localizedDescription)")
            throw error
        }

        // Всё, что 3proxy напишет об этом запуске, ляжет после этих смещений.
        let trafficLog = paths.currentLogFile(for: profile)
        let trafficOffset = Self.size(of: trafficLog)
        let programOffset = Self.size(of: log.url)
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
            log.write("Не запущен: \(error.localizedDescription)")
            throw error
        }

        // Плохой конфиг убивает 3proxy сразу, хороший открывает порты не мгновенно. Пока
        // процесс жив, ждём порт — до трёх секунд; умер — ждать нечего.
        for attempt in 0..<10 {
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 400 : 300))
            await refresh(profile: profile)
            if status.phase == .running {
                let pid = status.pid.map { "pid \($0)" } ?? "pid неизвестен"
                let ports = status.listeningPorts.map(String.init).joined(separator: ", ")
                log.write("Работает: \(pid), слушает \(ports)")
                return
            }
            if !status.isProcessAlive { break }
        }

        // Anything other than "running" here is a failed start, not a quiet success. Saying
        // «перезапущен» while the daemon is dead is worse than saying nothing.
        let wasAlive = status.isProcessAlive
        var reason: String
        if case .failed(let details) = status.phase {
            reason = details
        } else {
            reason = "процесс не поднялся"
        }

        // 3proxy пишет причину в два места: ошибки разбора конфига — в stdout, а отказ
        // сервиса (`bind(): Address already in use`) — в лог подключений, строкой с кодом
        // 00000 среди трафика. Достаём оба и переносим в журнал программы.
        let trafficErrors = Self.newLines(in: paths.currentLogFile(for: profile),
                                          after: paths.currentLogFile(for: profile) == trafficLog ? trafficOffset : 0)
            .filter { LogHighlighter.severity(of: $0) == .error }
            .map(LogHighlighter.message(of:))
        let output = Self.processOutput(Self.newLines(in: log.url, after: programOffset))
        for line in trafficErrors { log.write("3proxy (лог подключений): \(line)") }

        if let explained = Self.explain(trafficErrors + output, profile: profile) {
            reason = explained
        } else if let detail = trafficErrors.last ?? output.last {
            reason += " — \(detail)"
        }

        // Живой процесс без единого порта бесполезен и только мешает следующей попытке.
        if wasAlive, runMode == .foreground { stopChild() }
        status.phase = .failed(reason)
        log.write("Не запустился: \(reason)")
        throw DaemonError.processFailed(reason)
    }

    /// Убирает всё, из-за чего новый 3proxy не займёт порт, и проверяет, что порт свободен.
    private func prepareForStart(profile: ProxyProfile, log: ProgramLog) async throws {
        // Дочерний процесс прошлой попытки останавливаем сами — иначе его снимет
        // `killOrphans`, и опрос увидит смерть от SIGTERM как сбой.
        if runMode == .foreground { stopChild() }

        // Режим переключили с LaunchAgent, а агент остался: launchd поднимает его при входе
        // и перезапускает (KeepAlive) после каждого `kill`. Он держит тот же порт, и
        // дочерний процесс жив, но порт ему не достаётся.
        if runMode == .foreground,
           FileManager.default.fileExists(atPath: paths.launchAgentPlist(for: profile).path(percentEncoded: false)) {
            await agents.uninstall(profile: profile)
            log.write("Снят LaunchAgent \(paths.launchAgentLabel(for: profile)) — остался от режима LaunchAgent и занимал бы тот же порт")
        }

        // Предыдущий сеанс приложения мог оставить работающий 3proxy: он держит порт и
        // продолжает отдавать старый конфиг, а приложение о нём не знает. Тогда новый
        // процесс не занимает порт, статус врёт, и трафик идёт по старым правилам.
        let killed = await killOrphans(for: profile)
        if !killed.isEmpty {
            log.write("Остановлен оставшийся 3proxy этого профиля: pid " + killed.map(String.init).joined(separator: ", "))
        }

        let ownConfig = paths.configFile(for: profile).path(percentEncoded: false)
        for service in profile.enabledServices {
            guard await PortProbe.isListening(host: service.bindAddress, port: service.port) else { continue }
            let holder = await PortProbe.holder(of: service.port)
            // Свой агент `kickstart -k` заменит сам.
            if runMode == .launchAgent, holder?.command.contains(ownConfig) == true { continue }
            throw DaemonError.portBusy(service.port, holder)
        }
    }

    private static func size(of url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Строки, дописанные в файл после `offset`. Если файл с тех пор обрезали — весь файл.
    nonisolated static func newLines(in url: URL, after offset: UInt64) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: offset <= size ? offset : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Из журнала программы — только то, что напечатал сам 3proxy: свои строки приложение
    /// пишет с меткой времени, и «Дочерний процесс запущен» причиной отказа не бывает.
    nonisolated static func processOutput(_ lines: [String]) -> [String] {
        lines
            .map(\.trimmed)
            .filter { !$0.isEmpty && !$0.contains("ulimits are too low") && !ProgramLog.isOwnLine($0) }
    }

    /// Переводит известные сообщения 3proxy на человеческий.
    nonisolated static func explain(_ lines: [String], profile: ProxyProfile) -> String? {
        if lines.contains(where: { $0.localizedCaseInsensitiveContains("address already in use") }) {
            let ports = profile.enabledServices.map { String($0.port) }.joined(separator: ", ")
            return "порт \(ports) занят другим процессом (bind(): Address already in use)"
        }
        if let unknown = lines.first(where: { $0.hasPrefix("Unknown command") }) {
            return "3proxy не понял конфиг — \(unknown)"
        }
        return nil
    }

    func stop(profile: ProxyProfile) async throws {
        isTransitioning = true
        defer { isTransitioning = false }
        switch runMode {
        case .launchAgent:
            try await agents.stop(profile: profile)
        case .foreground:
            stopChild()
        }
        await killOrphans(for: profile)
        programLog(for: profile).write("Остановлен")
        try? await Task.sleep(for: .milliseconds(250))
        await refresh(profile: profile)
    }

    func restart(profile: ProxyProfile, binaryPath: String, preferences: Preferences) async throws {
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
    @discardableResult
    private func killOrphans(for profile: ProxyProfile) async -> [Int32] {
        let config = paths.configFile(for: profile).path(percentEncoded: false)
        guard case .success(let found) = await Shell.run("/usr/bin/pgrep", ["-f", config], timeout: 5),
              found.succeeded
        else { return [] }

        let pids = found.standardOutput
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32(String($0).trimmed) }
            .filter { $0 > 0 && $0 != ProcessInfo.processInfo.processIdentifier }
        guard !pids.isEmpty else { return [] }

        for pid in pids { kill(pid, SIGTERM) }
        try? await Task.sleep(for: .milliseconds(300))
        for pid in pids { kill(pid, SIGKILL) }
        // Порт освобождается, когда ядро доберёт процесс, — не в момент сигнала.
        try? await Task.sleep(for: .milliseconds(100))
        return pids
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
                    next.isProcessAlive = true
                } else if let lastExit, lastExit != 0 {
                    // Смерть от сигнала launchd пишет не сюда, а отдельной строкой
                    // `last terminating signal = Terminated: 15` — она остановкой и считается.
                    next.phase = Self.phase(afterExit: lastExit, reason: .exit)
                } else {
                    next.phase = .stopped
                }
            }
        case .foreground:
            if let process = childProcess, process.isRunning, childProfileID == profile.id {
                next.phase = .running
                next.isProcessAlive = true
                next.pid = process.processIdentifier
            } else if let process = childProcess, childProfileID == profile.id {
                let code = process.terminationStatus
                next.lastExitStatus = code
                next.phase = Self.phase(afterExit: code, reason: process.terminationReason)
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

    /// `terminationStatus` у убитого сигналом процесса — номер сигнала, поэтому SIGTERM
    /// выглядел как «код выхода 15». Сам 3proxy себя не убивает: SIGTERM или SIGKILL — это
    /// остановка снаружи, а не сбой.
    nonisolated static func phase(afterExit code: Int32, reason: Process.TerminationReason) -> DaemonStatus.Phase {
        switch reason {
        case .uncaughtSignal:
            switch code {
            case SIGTERM, SIGKILL, SIGINT, SIGHUP: return .stopped
            default:
                let name = strsignal(code).map { String(cString: $0) } ?? "сигнал \(code)"
                return .failed("упал: \(name)")
            }
        case .exit:
            return code == 0 ? .stopped : .failed("код выхода \(code)")
        @unknown default:
            return .failed("код выхода \(code)")
        }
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
        // O_APPEND, как и у launchd: иначе после «Очистить» 3proxy пишет с прежнего
        // смещения, и файл снова вырастает до старого размера.
        let log = programLog(for: profile)
        if let handle = LogFile.appendingHandle(at: log.url) {
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { finished in
            let code = finished.terminationStatus
            let reason = finished.terminationReason
            let pid = finished.processIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                let description = reason == .uncaughtSignal
                    ? "сигнал \(code)" + (code == SIGTERM ? " (SIGTERM)" : code == SIGKILL ? " (SIGKILL)" : "")
                    : "код \(code)"
                log.write("Процесс 3proxy (pid \(pid)) завершился: \(description)")
                // Опрос во время запуска молчит, а здесь — только про текущий процесс.
                guard self.childProcess?.processIdentifier == pid, !self.isTransitioning else { return }
                self.status.phase = Self.phase(afterExit: code, reason: reason)
                self.status.isProcessAlive = false
                self.status.listeningPorts = []
            }
        }
        do {
            try process.run()
        } catch {
            throw DaemonError.processFailed(error.localizedDescription)
        }
        childProcess = process
        childProfileID = profile.id
        log.write("Дочерний процесс запущен: pid \(process.processIdentifier)")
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
