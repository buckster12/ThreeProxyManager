import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Установка 3proxy")
struct InstallerTests {
    /// A throwaway Application Support root, so nothing here touches the real one.
    private func makeSandbox() throws -> AppPaths {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "TPMTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let paths = AppPaths(root: root)
        try paths.ensureDirectories()
        return paths
    }

    private func placeFakeBinary(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test("Версии сравниваются по числам, а не лексически")
    func versionsCompareNumerically() {
        #expect(AppPaths.isVersion("0.9.10", newerThan: "0.9.5"))
        #expect(AppPaths.isVersion("0.10.0", newerThan: "0.9.99"))
        #expect(!AppPaths.isVersion("0.9.5", newerThan: "0.9.5"))
        #expect(AppPaths.isVersion("1.0", newerThan: "0.9.5"))
    }

    @Test("Установленные версии перечисляются от новой к старой")
    func installedVersionsAreSortedNewestFirst() throws {
        let paths = try makeSandbox()
        for version in ["0.9.5", "0.9.10", "0.8.13"] {
            try placeFakeBinary(at: paths.managedBinary(version: version))
        }
        #expect(paths.installedToolVersions == ["0.9.10", "0.9.5", "0.8.13"])
    }

    @Test("Каталог версии без исполняемого файла не считается установкой")
    func versionWithoutBinaryIsIgnored() throws {
        let paths = try makeSandbox()
        try FileManager.default.createDirectory(at: paths.toolVersionDirectory("0.9.5"),
                                                withIntermediateDirectories: true)
        #expect(paths.installedToolVersions.isEmpty)
    }

    @Test("Собственная сборка выигрывает у путей из системы")
    func managedBuildWinsOverSystemCandidates() throws {
        let paths = try makeSandbox()
        try placeFakeBinary(at: paths.managedBinary(version: "0.9.5"))
        let resolved = BinaryLocator.resolve(override: nil, paths: paths)
        #expect(resolved == paths.managedBinary(version: "0.9.5").path(percentEncoded: false))
    }

    @Test("Явно указанный путь выигрывает у собственной сборки")
    func overrideWinsOverManagedBuild() throws {
        let paths = try makeSandbox()
        try placeFakeBinary(at: paths.managedBinary(version: "0.9.5"))
        let manual = paths.root.appending(path: "manual/3proxy")
        try placeFakeBinary(at: manual)
        let resolved = BinaryLocator.resolve(override: manual.path(percentEncoded: false), paths: paths)
        #expect(resolved == manual.path(percentEncoded: false))
    }

    @Test("Без установленных версий управляемого пути нет")
    func noManagedPathWhenNothingInstalled() throws {
        let paths = try makeSandbox()
        #expect(BinaryLocator.managedPath(paths: paths) == nil)
    }

    @Test("Закреплённый источник — https, коммит и полная SHA-256")
    func pinnedSourceIsWellFormed() {
        let source = ThreeProxySource.pinned
        #expect(source.archiveURL.scheme == "https")
        #expect(source.archiveURL.host() == "codeload.github.com")
        // The URL must carry the commit, not a tag: a tag can be moved to other content.
        #expect(source.archiveURL.absoluteString.hasSuffix(source.commit))
        #expect(source.commit.count == 40)
        #expect(source.commit.allSatisfy { $0.isHexDigit })
        #expect(source.sha256.count == 64)
        #expect(source.sha256.allSatisfy { $0.isHexDigit })
        #expect(source.sha256 == source.sha256.lowercased())
    }

    @Test("Ошибка контрольной суммы показывает обе суммы")
    func checksumErrorNamesBothDigests() {
        let error = InstallError.checksumMismatch(expected: "aaa", actual: "bbb")
        let message = error.localizedDescription
        #expect(message.contains("aaa"))
        #expect(message.contains("bbb"))
    }

    @Test("Сборка идёт в контролируемом окружении без пользовательского PATH")
    func buildEnvironmentIsMinimal() {
        let environment = ProcessStream.buildEnvironment
        #expect(environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(environment["CC"] == nil)
        #expect(environment["CFLAGS"] == nil)
        #expect(environment["MAKEFLAGS"] == nil)
    }

    @Test("Поток отдаёт строки и код выхода")
    func processStreamYieldsLinesThenExitCode() async throws {
        var lines: [String] = []
        var status: Int32 = -1
        for try await event in ProcessStream.run("/bin/sh", ["-c", "echo первая; echo вторая; exit 3"]) {
            switch event {
            case .line(let line): lines.append(line)
            case .exit(let code): status = code
            }
        }
        #expect(lines == ["первая", "вторая"])
        #expect(status == 3)
    }

    @Test("Последняя строка без перевода строки не теряется")
    func processStreamKeepsUnterminatedLastLine() async throws {
        var lines: [String] = []
        for try await event in ProcessStream.run("/bin/sh", ["-c", "printf 'без перевода'"]) {
            if case .line(let line) = event { lines.append(line) }
        }
        #expect(lines == ["без перевода"])
    }

    @Test("Вывод в stderr попадает в тот же поток")
    func processStreamMergesStandardError() async throws {
        var lines: [String] = []
        for try await event in ProcessStream.run("/bin/sh", ["-c", "echo ошибка 1>&2"]) {
            if case .line(let line) = event { lines.append(line) }
        }
        #expect(lines == ["ошибка"])
    }
}

@Suite("Установка 3proxy — полный прогон")
struct InstallerEndToEndTests {
    /// Ходит в сеть и компилирует 3proxy (около минуты), поэтому в обычном прогоне выключен.
    /// Снимите `.disabled`, когда меняете `ThreeProxyInstaller`.
    @Test("Скачать, собрать и установить в песочницу",
          .disabled("ходит в сеть и компилирует 3proxy — запускать вручную"))
    func installsIntoSandbox() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "TPMInstall-\(UUID().uuidString)", directoryHint: .isDirectory)
        let paths = AppPaths(root: root)
        try paths.ensureDirectories()
        defer { try? FileManager.default.removeItem(at: root) }

        let installer = ThreeProxyInstaller(paths: paths)
        var phases: [InstallPhase] = []
        var installed: String?
        for try await event in installer.install() {
            switch event {
            case .phase(let phase): phases.append(phase)
            case .log: break
            case .installed(let path): installed = path
            }
        }

        #expect(phases == InstallPhase.allCases)
        let binary = try #require(installed)
        #expect(binary == paths.managedBinary(version: ThreeProxySource.pinned.version).path(percentEncoded: false))
        #expect(BinaryLocator.isExecutable(binary))
        #expect(paths.installedToolVersions == [ThreeProxySource.pinned.version])
        #expect(BinaryLocator.resolve(override: nil, paths: paths) == binary)
        // Плагины не просили — каталога lib быть не должно.
        #expect(!FileManager.default.fileExists(
            atPath: paths.managedPluginsDirectory(version: ThreeProxySource.pinned.version).path))
    }
}
