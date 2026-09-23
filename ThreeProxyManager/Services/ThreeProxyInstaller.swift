import CryptoKit
import Foundation

/// The exact 3proxy the app knows how to build.
///
/// Pinned to a **commit**, not a tag, and checked against a hash baked into the app: a tag can
/// be moved, and TLS only proves the bytes came from GitHub, not that upstream is still the
/// upstream we vetted. Moving to a newer 3proxy is an app release, not something that happens
/// silently behind the user.
struct ThreeProxySource: Sendable, Equatable {
    var version: String
    var commit: String
    var archiveURL: URL
    /// SHA-256 of the archive at `archiveURL`, hex, lowercase.
    var sha256: String

    /// Human-facing origin, shown before anything is downloaded.
    var originDescription: String { "github.com/3proxy/3proxy @ \(String(commit.prefix(12)))" }

    static let pinned = ThreeProxySource(
        version: "0.9.5",
        commit: "f23fc4fc4458606a257a9f26bc37251fc60e1cc7",
        archiveURL: URL(string: "https://codeload.github.com/3proxy/3proxy/tar.gz/f23fc4fc4458606a257a9f26bc37251fc60e1cc7")!,
        sha256: "ae19fd27ad8d5183471b3630bab54f3e5450a560be3245fe6495cf9cb4810399"
    )
}

/// Steps of an install, in order. Shown as a progress list while it runs.
enum InstallPhase: Int, Sendable, CaseIterable, Identifiable {
    case preflight
    case download
    case verify
    case unpack
    case build
    case install
    case check

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .preflight: "Проверка инструментов"
        case .download: "Загрузка исходников"
        case .verify: "Сверка SHA-256"
        case .unpack: "Распаковка"
        case .build: "Сборка"
        case .install: "Установка"
        case .check: "Проверка бинаря"
        }
    }
}

enum InstallEvent: Sendable {
    case phase(InstallPhase)
    case log(String)
    /// Path of the installed executable.
    case installed(String)
}

enum InstallError: LocalizedError {
    case commandLineToolsMissing
    case toolBroken(String, String)
    case downloadFailed(String)
    case tooLarge(Int)
    case checksumMismatch(expected: String, actual: String)
    case unpackFailed(String)
    case sourceLayoutUnexpected
    case buildFailed(Int32)
    case binaryMissing
    case architectureMismatch(built: String, machine: String)
    case notRunnable(String)

    var errorDescription: String? {
        switch self {
        case .commandLineToolsMissing:
            "Не установлены Command Line Tools. Выполните в терминале: xcode-select --install"
        case .toolBroken(let tool, let details):
            "\(tool) не работает — \(details)"
        case .downloadFailed(let details):
            "Не удалось скачать исходники — \(details)"
        case .tooLarge(let bytes):
            "Архив неправдоподобно большой (\(bytes) байт) — загрузка прервана."
        case .checksumMismatch(let expected, let actual):
            """
            Контрольная сумма архива не совпала.
            Ожидалась: \(expected)
            Получена:  \(actual)
            Установка прервана: содержимое по ссылке не то, которое проверяли при выпуске приложения.
            """
        case .unpackFailed(let details):
            "Не удалось распаковать архив — \(details)"
        case .sourceLayoutUnexpected:
            "В архиве нет ожидаемого каталога с исходниками."
        case .buildFailed(let status):
            "Сборка завершилась с кодом \(status). Подробности — в логе выше."
        case .binaryMissing:
            "Сборка прошла, но исполняемого файла bin/3proxy нет."
        case .architectureMismatch(let built, let machine):
            "Собранный бинарь под \(built), а машина \(machine)."
        case .notRunnable(let details):
            "Собранный бинарь не запускается — \(details)"
        }
    }
}

/// Downloads, builds and installs 3proxy into the app's own directory.
///
/// Homebrew dropped the formula and upstream ships no macOS binaries, so building from source
/// is the only route left. Everything happens in a temp directory and lands in
/// `tools/versions/<version>/` only after the result has been checked — a failed or cancelled
/// run leaves whatever was working before untouched.
struct ThreeProxyInstaller: Sendable {
    let paths: AppPaths
    let source: ThreeProxySource

    /// Sanity cap: the real archive is well under a megabyte.
    private static let maximumArchiveBytes = 32 * 1024 * 1024

    init(paths: AppPaths = .shared, source: ThreeProxySource = .pinned) {
        self.paths = paths
        self.source = source
    }

    var installedBinary: String? {
        let url = paths.managedBinary(version: source.version)
        return BinaryLocator.isExecutable(url.path(percentEncoded: false))
            ? url.path(percentEncoded: false)
            : nil
    }

    func install(includePlugins: Bool = false) -> AsyncThrowingStream<InstallEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(includePlugins: includePlugins) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    // MARK: - Steps

    private func run(includePlugins: Bool, emit: @Sendable (InstallEvent) -> Void) async throws {
        emit(.phase(.preflight))
        try await preflight(emit: emit)

        let workspace = FileManager.default.temporaryDirectory
            .appending(path: "ThreeProxyManager-build-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }

        emit(.phase(.download))
        emit(.log("Источник: \(source.originDescription)"))
        emit(.log("URL: \(source.archiveURL.absoluteString)"))
        let archive = try await download(to: workspace, emit: emit)

        emit(.phase(.verify))
        try verifyChecksum(of: archive, emit: emit)

        emit(.phase(.unpack))
        let sourceRoot = try await unpack(archive, in: workspace, emit: emit)

        emit(.phase(.build))
        try await build(in: sourceRoot, emit: emit)

        emit(.phase(.install))
        let installed = try install(from: sourceRoot, includePlugins: includePlugins, emit: emit)

        emit(.phase(.check))
        try await verifyInstalled(at: installed, emit: emit)
        emit(.installed(installed.path(percentEncoded: false)))
    }

    /// `xcode-select -p` only says a developer directory is *selected*. A machine can have a
    /// stale selection, or an unaccepted licence, and still answer it — so each tool is actually
    /// invoked once.
    private func preflight(emit: @Sendable (InstallEvent) -> Void) async throws {
        guard case .success(let selected) = await Shell.run("/usr/bin/xcode-select", ["-p"], timeout: 15),
              selected.succeeded
        else { throw InstallError.commandLineToolsMissing }
        emit(.log("Developer directory: \(selected.standardOutput.trimmed)"))

        for (tool, path) in [("clang", "/usr/bin/clang"), ("make", "/usr/bin/make")] {
            guard case .success(let result) = await Shell.run(path, ["--version"], timeout: 30) else {
                throw InstallError.toolBroken(tool, "не удалось запустить \(path)")
            }
            guard result.succeeded else {
                throw InstallError.toolBroken(tool, result.message)
            }
            let first = result.standardOutput.split(separator: "\n").first.map(String.init) ?? tool
            emit(.log(first.trimmed))
        }
    }

    private func download(to directory: URL, emit: @Sendable (InstallEvent) -> Void) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: source.archiveURL)
        request.setValue("ThreeProxyManager", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw InstallError.downloadFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw InstallError.downloadFailed("HTTP \(http.statusCode)")
        }
        guard data.count <= Self.maximumArchiveBytes else {
            throw InstallError.tooLarge(data.count)
        }
        emit(.log("Скачано \(data.count) байт"))

        let archive = directory.appending(path: "3proxy-\(source.version).tar.gz")
        try data.write(to: archive, options: .atomic)
        return archive
    }

    private func verifyChecksum(of archive: URL, emit: @Sendable (InstallEvent) -> Void) throws {
        let data = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == source.sha256.lowercased() else {
            throw InstallError.checksumMismatch(expected: source.sha256, actual: digest)
        }
        emit(.log("SHA-256 совпала: \(digest)"))
    }

    private func unpack(_ archive: URL, in workspace: URL,
                        emit: @Sendable (InstallEvent) -> Void) async throws -> URL {
        let destination = workspace.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let result = await Shell.run("/usr/bin/tar", [
            "-xzf", archive.path(percentEncoded: false),
            "-C", destination.path(percentEncoded: false),
        ], timeout: 120)
        guard case .success(let unpacked) = result, unpacked.succeeded else {
            throw InstallError.unpackFailed((try? result.get().message) ?? "tar не запустился")
        }
        // The archive holds a single top-level directory named after the commit.
        let entries = try FileManager.default.contentsOfDirectory(atPath: destination.path(percentEncoded: false))
        guard let root = entries.first(where: { !$0.hasPrefix(".") }), entries.filter({ !$0.hasPrefix(".") }).count == 1 else {
            throw InstallError.sourceLayoutUnexpected
        }
        let sourceRoot = destination.appending(path: root, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: sourceRoot.appending(path: "Makefile.unix").path) else {
            throw InstallError.sourceLayoutUnexpected
        }
        emit(.log("Распаковано в \(root)"))
        return sourceRoot
    }

    private func build(in sourceRoot: URL, emit: @Sendable (InstallEvent) -> Void) async throws {
        var status: Int32 = -1
        for try await event in ProcessStream.run("/usr/bin/make", ["-f", "Makefile.unix"],
                                                 currentDirectory: sourceRoot) {
            switch event {
            case .line(let line): emit(.log(line))
            case .exit(let code): status = code
            }
            try Task.checkCancellation()
        }
        guard status == 0 else { throw InstallError.buildFailed(status) }
    }

    /// Stages the result next to the target and swaps it in, so an interrupted install can
    /// never leave `versions/<version>/` half-written.
    private func install(from sourceRoot: URL, includePlugins: Bool,
                         emit: @Sendable (InstallEvent) -> Void) throws -> URL {
        let built = sourceRoot.appending(path: "bin/3proxy")
        guard FileManager.default.isExecutableFile(atPath: built.path(percentEncoded: false)) else {
            throw InstallError.binaryMissing
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: paths.toolVersionsDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let staging = paths.toolVersionsDirectory
            .appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging.appending(path: "bin", directoryHint: .isDirectory),
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: staging) }

        let stagedBinary = staging.appending(path: "bin/3proxy")
        try fileManager.copyItem(at: built, to: stagedBinary)
        try fileManager.setAttributes([.posixPermissions: 0o755],
                                      ofItemAtPath: stagedBinary.path(percentEncoded: false))

        if includePlugins {
            let libraries = staging.appending(path: "lib", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: libraries, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            let names = (try? fileManager.contentsOfDirectory(atPath: sourceRoot.appending(path: "bin").path)) ?? []
            for name in names where name.hasSuffix(".ld.so") {
                try fileManager.copyItem(at: sourceRoot.appending(path: "bin/\(name)"),
                                         to: libraries.appending(path: name))
            }
            emit(.log("Плагинов установлено: \(names.filter { $0.hasSuffix(".ld.so") }.count)"))
        }

        let target = paths.toolVersionDirectory(source.version)
        if fileManager.fileExists(atPath: target.path(percentEncoded: false)) {
            _ = try fileManager.replaceItemAt(target, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: target)
        }
        let installed = paths.managedBinary(version: source.version)
        emit(.log("Установлено: \(installed.path(percentEncoded: false))"))
        return installed
    }

    private func verifyInstalled(at binary: URL, emit: @Sendable (InstallEvent) -> Void) async throws {
        let path = binary.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil,
              FileManager.default.isExecutableFile(atPath: path)
        else { throw InstallError.binaryMissing }

        if case .success(let architectures) = await Shell.run("/usr/bin/lipo", ["-archs", path], timeout: 15),
           architectures.succeeded {
            let built = architectures.standardOutput.trimmed
            let machine = Self.machineArchitecture
            guard built.split(separator: " ").contains(where: { $0 == machine }) else {
                throw InstallError.architectureMismatch(built: built, machine: machine)
            }
            emit(.log("Архитектура: \(built)"))
        }

        guard let banner = await BinaryLocator.version(of: path) else {
            throw InstallError.notRunnable("не удалось прочитать баннер версии")
        }
        emit(.log(banner))
    }

    /// The slice this app is running as, which is also what the build will produce: a
    /// translated app spawns a translated `make`, so `clang` emits the same architecture.
    static var machineArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }
}
