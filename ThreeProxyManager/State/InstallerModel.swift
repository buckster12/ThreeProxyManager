import Foundation
import Observation

/// Drives one `ThreeProxyInstaller` run and holds what the install sheet shows.
///
/// The installer itself owns no state: this is the only place a build's progress lives, and it
/// consumes the event stream rather than reaching into the process.
@MainActor
@Observable
final class InstallerModel {
    private(set) var isRunning = false
    private(set) var currentPhase: InstallPhase?
    private(set) var finishedPhases: Set<InstallPhase> = []
    private(set) var log: [String] = []
    private(set) var failure: String?
    private(set) var installedPath: String?

    /// 3proxy needs no plugins unless a config uses the `plugin` directive, and each one is more
    /// executable code tied to this exact build — so they stay opt-in.
    var includePlugins = false

    let installer: ThreeProxyInstaller
    /// Called with the installed path once a run succeeds.
    var onInstalled: ((String) -> Void)?

    private var task: Task<Void, Never>?
    private let maximumLogLines = 2000

    init(paths: AppPaths = .shared, source: ThreeProxySource = .pinned) {
        self.installer = ThreeProxyInstaller(paths: paths, source: source)
    }

    var source: ThreeProxySource { installer.source }

    /// Path of a build this app already made, if there is one.
    var existingInstall: String? { installer.installedBinary }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        failure = nil
        installedPath = nil
        finishedPhases = []
        currentPhase = nil
        log = []

        let plugins = includePlugins
        task = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in installer.install(includePlugins: plugins) {
                    apply(event)
                }
                if let installedPath {
                    onInstalled?(installedPath)
                }
            } catch is CancellationError {
                append("— установка отменена —")
            } catch {
                failure = error.localizedDescription
                append("Ошибка: \(error.localizedDescription)")
            }
            isRunning = false
            currentPhase = nil
            task = nil
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func apply(_ event: InstallEvent) {
        switch event {
        case .phase(let phase):
            if let currentPhase { finishedPhases.insert(currentPhase) }
            currentPhase = phase
            append("▸ \(phase.title)")
        case .log(let line):
            append(line)
        case .installed(let path):
            if let currentPhase { finishedPhases.insert(currentPhase) }
            installedPath = path
        }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > maximumLogLines {
            log.removeFirst(log.count - maximumLogLines)
        }
    }
}
