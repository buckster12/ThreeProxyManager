import Testing
@testable import ThreeProxyManager

/// Обычный режим прячет разделы, но не должен тихо ломать то, что за ними стоит.
@Suite("Обычный и экспертный режим")
struct BasicModeTests {
    @MainActor
    @Test("Обычный режим оставляет только апстримы и лог")
    func базовыеВкладки() {
        let basic = AppState.Tab.allCases.filter { !$0.isExpertOnly }
        #expect(basic == [.upstreams, .log])
    }

    @MainActor
    @Test("Экспертные разделы — это полный набор директив 3proxy")
    func экспертныеВкладки() {
        let expert = AppState.Tab.allCases.filter(\.isExpertOnly)
        #expect(expert == [.services, .access, .global, .config])
    }

    @Test("Включение пароля переводит и метод, и правило на пользователя")
    func парольВключается() {
        var profile = ProxyProfile.starter()
        profile.setRequiresCredentials(true, forServiceAt: 0)

        #expect(profile.services[0].authMethods == [.strong])
        #expect(profile.users.count == 1)
        #expect(profile.services[0].rules.count == 1)
        // Правило `iponly` по адресу здесь не сработало бы: strong сверяет имя пользователя.
        #expect(profile.services[0].rules[0].users == profile.users[0].username)
        #expect(profile.services[0].rules[0].sources.isEmpty)
    }

    @Test("Выключение пароля возвращает доступ по адресу")
    func парольВыключается() {
        var profile = ProxyProfile.starter()
        profile.setRequiresCredentials(true, forServiceAt: 0)
        profile.setRequiresCredentials(false, forServiceAt: 0)

        #expect(profile.services[0].authMethods == [.iponly])
        #expect(profile.services[0].rules.count == 1)
        #expect(profile.services[0].rules[0].sources == "127.0.0.1")
        // Правило по имени осталось бы навсегда запрещающим: iponly не знает пользователей.
        #expect(profile.services[0].rules[0].users.isEmpty)
    }

    @Test("Пользователи импортированного профиля не затираются")
    func импортированныеПользователиСохраняются() {
        var profile = ProxyProfile.starter()
        profile.users = [
            ProxyUser(username: "alice", kind: .plain, secret: "s3cret", isEnabled: false),
            ProxyUser(username: "bob", kind: .plain, secret: "hunter2"),
        ]
        profile.setRequiresCredentials(true, forServiceAt: 0)

        #expect(profile.users.count == 2)
        #expect(profile.users[0].username == "alice")
        #expect(profile.users[0].secret == "s3cret")
        // Первый пользователь — тот, чьи поля правит карточка, поэтому он и включается.
        #expect(profile.users[0].isEnabled)
        #expect(profile.services[0].rules[0].users == "alice")
    }

    @Test("Переименование пользователя тянет за собой правило")
    func переименованиеПравитПравило() {
        var profile = ProxyProfile.starter()
        profile.setRequiresCredentials(true, forServiceAt: 0)
        profile.renameBasicUser(to: "grzegorz")

        #expect(profile.users[0].username == "grzegorz")
        #expect(profile.services[0].rules[0].users == "grzegorz")
    }

    @Test("Пароль без апстрима всё равно не выпускает наружу")
    func парольНеОтменяетFailClosed() {
        var profile = ProxyProfile.starter()
        profile.setRequiresCredentials(true, forServiceAt: 0)

        let renderer = ConfigRenderer(paths: .init(logFile: "/tmp/l.log", pidFile: "/tmp/p.pid"))
        let config = renderer.render(profile)

        #expect(config.contains("deny *"))
        #expect(!config.contains("allow "))
    }
}
