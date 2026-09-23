import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Проверка профиля")
struct ValidationTests {
    private let validator = ConfigValidator()

    @Test("Стартовый профиль валиден при найденном бинаре")
    func starterProfileIsValid() {
        let issues = validator.validate(.starter(), binaryPath: "/usr/local/bin/3proxy")
        #expect(!issues.hasErrors)
    }

    @Test("Отсутствие бинаря — ошибка")
    func missingBinaryIsError() {
        let issues = validator.validate(.starter(), binaryPath: nil)
        #expect(issues.hasErrors)
    }

    @Test("Одинаковый адрес и порт у двух сервисов — ошибка")
    func duplicateListenerIsError() {
        var profile = ProxyProfile.starter()
        profile.services[1].port = profile.services[0].port
        profile.services[1].bindAddress = profile.services[0].bindAddress
        let issues = validator.validate(profile, binaryPath: "/bin/3proxy")
        #expect(issues.errors.contains { $0.message.contains("слушают один адрес") })
    }

    @Test("auth strong без пользователей — ошибка")
    func strongAuthWithoutUsersIsError() {
        var profile = ProxyProfile.starter()
        profile.services[0].authMethods = [.strong]
        let issues = validator.validate(profile, binaryPath: "/bin/3proxy")
        #expect(issues.errors.contains { $0.message.contains("strong") })
    }

    @Test("Привилегированный порт — предупреждение, а не ошибка")
    func privilegedPortIsWarning() {
        var profile = ProxyProfile.starter()
        profile.services[0].port = 80
        let issues = validator.validate(profile, binaryPath: "/bin/3proxy")
        #expect(!issues.hasErrors)
        #expect(issues.warnings.contains { $0.message.contains("привилегированный") })
    }

    @Test("Пустое allow-правило помечается как открытый доступ")
    func wideOpenRuleIsWarning() {
        var profile = ProxyProfile.starter()
        profile.services[0].rules = [AccessRule(action: .allow)]
        let issues = validator.validate(profile, binaryPath: "/bin/3proxy")
        #expect(issues.warnings.contains { $0.message.contains("откуда угодно") })
    }

    @Test("Пользователь с двоеточием в имени — ошибка")
    func colonInUserNameIsError() {
        var profile = ProxyProfile.starter()
        profile.users = [ProxyUser(username: "bad:name", kind: .plain, secret: "pw")]
        let issues = validator.validate(profile, binaryPath: "/bin/3proxy")
        #expect(issues.hasErrors)
    }
}

@Suite("Пути и launchd")
struct PathsTests {
    @Test("Слаг профиля пригоден для имени файла")
    func slugIsFileSystemSafe() {
        var profile = ProxyProfile()
        profile.name = "Рабочий / офис #2"
        #expect(!profile.slug.contains("/"))
        #expect(!profile.slug.contains(" "))
        #expect(!profile.slug.hasPrefix("-"))
        #expect(!profile.slug.hasSuffix("-"))
    }

    @Test("Пустое имя даёт слаг из идентификатора")
    func emptyNameFallsBackToID() {
        var profile = ProxyProfile()
        profile.name = "   "
        #expect(profile.slug.hasPrefix("profile-"))
    }

    @Test("Файлы профиля лежат под общим корнем")
    func filesLiveUnderRoot() {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tpm-root"))
        let profile = ProxyProfile.starter()
        #expect(paths.configFile(for: profile).path.hasPrefix("/tmp/tpm-root/configs/"))
        #expect(paths.logFile(for: profile).path.hasSuffix(".log"))
        #expect(paths.launchAgentLabel(for: profile).hasPrefix("dev.local.threeproxymanager."))
    }

    @Test("plist агента содержит бинарь и конфиг")
    func agentPlistPointsAtBinaryAndConfig() throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tpm-root"))
        let manager = LaunchAgentManager(paths: paths)
        let profile = ProxyProfile.starter()
        var preferences = Preferences()
        preferences.keepAlive = true
        preferences.startAtLogin = false

        let data = try manager.plistData(for: profile, binaryPath: "/usr/local/bin/3proxy",
                                         preferences: preferences)
        let plist = try #require(try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil) as? [String: Any])

        #expect(plist["Label"] as? String == paths.launchAgentLabel(for: profile))
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["RunAtLoad"] as? Bool == false)
        let arguments = try #require(plist["ProgramArguments"] as? [String])
        #expect(arguments.first == "/usr/local/bin/3proxy")
        #expect(arguments.last == paths.configFile(for: profile).path)
    }

    @Test("Из вывода launchctl print вытаскивается pid")
    func parsesLaunchctlPrint() {
        let output = """
        dev.local.threeproxymanager.test = {
            active count = 1
            pid = 4213
            last exit code = 0
        }
        """
        #expect(LaunchAgentManager.integer(named: "pid", in: output) == 4213)
        #expect(LaunchAgentManager.integer(named: "last exit code", in: output) == 0)
        #expect(LaunchAgentManager.integer(named: "state", in: output) == nil)
    }
}
