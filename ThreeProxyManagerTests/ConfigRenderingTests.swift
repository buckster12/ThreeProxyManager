import Foundation
import Testing

@testable import ThreeProxyManager

private let paths = ConfigRenderer.Paths(logFile: "/tmp/tpm/test.log", pidFile: "/tmp/tpm/test.pid")
private let renderer = ConfigRenderer(paths: paths)

@Suite("Рендеринг конфига")
struct ConfigRenderingTests {
    @Test("Каждый сервис получает свой блок с flush и auth")
    func servicesGetOwnBlocks() {
        let profile = twoServiceProfile()
        let config = renderer.render(profile)
        let lines = config.split(separator: "\n").map(String.init)

        #expect(lines.filter { $0 == "flush" }.count == 2)
        #expect(lines.contains { $0.hasPrefix("proxy -p3128") })
        #expect(lines.contains { $0.hasPrefix("socks -p1080") })
        // `auth` must precede the service directive it belongs to.
        let authIndex = lines.firstIndex { $0.hasPrefix("auth") }
        let serviceIndex = lines.firstIndex { $0.hasPrefix("proxy ") }
        #expect(authIndex != nil && serviceIndex != nil && authIndex! < serviceIndex!)
    }

    /// Заголовок конфига несёт время правки, поэтому сравнение файлов целиком объявляло бы
    /// устаревшим любой конфиг через секунду после записи. Баннер «работает со старыми
    /// настройками» держится на том, что комментарии отбрасываются.
    @Test("Сравнение конфигов смотрит на директивы, а не на комментарии")
    func directivesIgnoreComments() {
        let profile = twoServiceProfile()
        let first = renderer.render(profile)

        var later = profile
        later.updatedAt = profile.updatedAt.addingTimeInterval(3600)
        later.notes = "совсем другая заметка"

        #expect(first != renderer.render(later))
        #expect(ConfigRenderer.directives(of: first) == ConfigRenderer.directives(of: renderer.render(later)))
    }

    @Test("Смена апстрима видна в директивах")
    func directivesCatchRealChange() {
        var profile = ProxyProfile.starter()
        var first = ParentProxy(); first.host = "10.0.0.1"; first.port = 1080; first.kind = .socks5Plus
        var second = ParentProxy(); second.host = "10.0.0.2"; second.port = 1080; second.kind = .socks5Plus
        profile.services[0].parents = [first, second]
        profile.services[0].activeParentID = first.id
        let before = ConfigRenderer.directives(of: renderer.render(profile))

        profile.services[0].activeParentID = second.id
        #expect(ConfigRenderer.directives(of: renderer.render(profile)) != before)
    }

    @Test("Отключённые сервисы не попадают в конфиг")
    func disabledServicesAreSkipped() {
        var profile = twoServiceProfile()
        profile.services[1].isEnabled = false
        let config = renderer.render(profile)
        #expect(config.contains("proxy -p3128"))
        #expect(!config.contains("socks -p1080"))
    }

    @Test("Путь лога и pid подставляются из AppPaths, когда профиль их не задаёт")
    func managedPathsAreUsed() {
        let profile = ProxyProfile.starter()
        let config = renderer.render(profile)
        #expect(config.contains("log /tmp/tpm/test.log D"))
        #expect(config.contains("pidfile /tmp/tpm/test.pid"))
        #expect(config.contains("rotate 7"))
    }

    @Test("Хвостовые звёздочки в ACL отбрасываются")
    func trailingWildcardsAreTrimmed() {
        let rule = AccessRule(action: .allow, users: "bob", sources: "10.0.0.0/8")
        #expect(ConfigRenderer.ruleLines(rule).last == "allow bob 10.0.0.0/8")

        let portRule = AccessRule(action: .deny, ports: "25")
        #expect(ConfigRenderer.ruleLines(portRule).last == "deny * * * 25")
    }

    @Test("Порт-маппер пишет позиционные аргументы")
    func portMapperUsesPositionalArguments() {
        var service = ProxyService.makeDefault(kind: .tcppm)
        service.port = 9000
        service.bindAddress = "127.0.0.1"
        service.targetHost = "db.internal"
        service.targetPort = 5432
        #expect(ConfigRenderer.serviceLine(service) == "tcppm -i127.0.0.1 9000 db.internal 5432")
    }

    @Test("Флаги -a и -n только у HTTP-прокси")
    func anonymityFlagsAreHTTPOnly() {
        var http = ProxyService.makeDefault(kind: .proxy)
        http.isAnonymous = true
        http.disableNTLM = true
        http.bindAddress = ""
        #expect(ConfigRenderer.serviceLine(http) == "proxy -p3128 -a -n")

        var socks = ProxyService.makeDefault(kind: .socks)
        socks.isAnonymous = true
        socks.bindAddress = ""
        #expect(ConfigRenderer.serviceLine(socks) == "socks -p1080")
    }

    @Test("parent без логина пишется пятью полями")
    func parentLineOmitsEmptyCredentials() {
        var parent = ParentProxy()
        parent.host = "10.1.1.1"
        parent.port = 8080
        #expect(ConfigRenderer.parentLine(parent) == "parent 1000 http 10.1.1.1 8080")

        parent.username = "bob"
        parent.password = "s3cret"
        #expect(ConfigRenderer.parentLine(parent) == "parent 1000 http 10.1.1.1 8080 bob s3cret")
    }

    @Test("Пользователи рендерятся одной строкой users")
    func usersAreRenderedOnOneLine() {
        var profile = ProxyProfile.starter()
        profile.users = [
            ProxyUser(username: "alice", kind: .plain, secret: "pw1"),
            ProxyUser(username: "bob", kind: .crypt, secret: "$1$hash"),
            ProxyUser(username: "carol", kind: .system),
            ProxyUser(username: "dave", isEnabled: false),
        ]
        let config = renderer.render(profile)
        #expect(config.contains("users alice:CL:pw1 bob:CR:$1$hash carol"))
        #expect(!config.contains("dave"))
    }
}

@Suite("Разбор конфига")
struct ConfigParsingTests {
    @Test("Свой же вывод читается обратно без потерь")
    func roundTripsOwnOutput() {
        var original = twoServiceProfile()
        original.users = [ProxyUser(username: "alice", kind: .plain, secret: "pw")]
        original.services[0].authMethods = [.strong]
        original.services[0].rules = [AccessRule(action: .allow, users: "alice", ports: "80,443")]
        // Апстрим обязателен: без него конфиг намеренно рендерится как «всё запрещено» и
        // правил в нём нет вовсе — см. FailClosedTests.
        var parent = ParentProxy()
        parent.host = "1.2.3.4"
        parent.port = 1080
        parent.kind = .socks5Plus
        original.services[0].parents = [parent]

        let text = renderer.render(original)
        let parsed = ConfigParser().parse(text).profile

        #expect(parsed.services.count == 2)
        #expect(parsed.services[0].kind == .proxy)
        #expect(parsed.services[0].port == 3128)
        #expect(parsed.services[0].bindAddress == "127.0.0.1")
        #expect(parsed.services[0].authMethods == [.strong])
        #expect(parsed.services[0].rules.first?.users == "alice")
        #expect(parsed.services[0].rules.first?.ports == "80,443")
        #expect(parsed.users.first?.username == "alice")
        #expect(parsed.users.first?.kind == .plain)
        #expect(parsed.global.nameservers == ["1.1.1.1", "8.8.8.8"])
        #expect(parsed.global.logRotation == .daily)
        #expect(parsed.global.logPath == "/tmp/tpm/test.log")
    }

    @Test("Читается конфиг, написанный человеком")
    func parsesHandWrittenConfig() {
        let text = """
        # my proxy
        daemon
        maxconn 300
        nserver 9.9.9.9
        nscache 32768
        log /var/log/3proxy.log D
        rotate 3
        users admin:CL:secret operator:CR:$1$abc

        auth strong
        allow admin * * 80,443 HTTP,HTTPS
        deny *
        parent 1000 socks5 10.0.0.5 1080 up user
        maxconn 50
        proxy -p8080 -i0.0.0.0 -a

        flush
        auth iponly
        allow * 192.168.0.0/16
        socks -p1081
        tcppm -i127.0.0.1 2525 mail.example.com 25
        """

        let result = ConfigParser().parse(text)
        let profile = result.profile

        #expect(profile.global.runInBackground)
        #expect(profile.global.maxConnections == 300)
        #expect(profile.global.nameservers == ["9.9.9.9"])
        #expect(profile.global.dnsCacheRecords == 32768)
        #expect(profile.global.logDestination == .file)
        #expect(profile.global.logPath == "/var/log/3proxy.log")
        #expect(profile.global.rotateCount == 3)
        #expect(profile.users.count == 2)
        #expect(profile.users[1].kind == .crypt)

        #expect(profile.services.count == 3)

        let http = profile.services[0]
        #expect(http.kind == .proxy)
        #expect(http.port == 8080)
        #expect(http.bindAddress == "0.0.0.0")
        #expect(http.isAnonymous)
        #expect(http.authMethods == [.strong])
        #expect(http.rules.count == 2)
        #expect(http.maxConnections == 50)
        #expect(http.parents.first?.kind == .socks5)
        #expect(http.parents.first?.username == "up")

        let socks = profile.services[1]
        #expect(socks.kind == .socks)
        #expect(socks.port == 1081)
        #expect(socks.authMethods == [.iponly])
        #expect(socks.rules.first?.sources == "192.168.0.0/16")

        let mapper = profile.services[2]
        #expect(mapper.kind == .tcppm)
        #expect(mapper.port == 2525)
        #expect(mapper.targetHost == "mail.example.com")
        #expect(mapper.targetPort == 25)
        // 3proxy keeps auth and the ACL list in effect until the next flush, so the
        // mapper inherits both from the SOCKS block above it.
        #expect(mapper.authMethods == [.iponly])
        #expect(mapper.rules.first?.sources == "192.168.0.0/16")
    }

    @Test("Неизвестные директивы сохраняются, а не теряются")
    func unknownDirectivesArePreserved() {
        let text = """
        setgid 65534
        internal 127.0.0.1
        auth none
        proxy -p3128
        """
        let profile = ConfigParser().parse(text).profile
        #expect(profile.global.extraDirectives.contains("setgid 65534"))
        #expect(profile.global.extraDirectives.contains("internal 127.0.0.1"))
    }

    @Test("Кавычки и комментарии учитываются при разборе строки")
    func tokenizerHandlesQuotesAndComments() {
        #expect(ConfigParser.tokenize("log \"/тест/с пробелом.log\" D") == ["log", "/тест/с пробелом.log", "D"])
        #expect(ConfigParser.tokenize("proxy -p3128 # слушаем локально") == ["proxy", "-p3128"])
        #expect(ConfigParser.tokenize("   ").isEmpty)
    }
}

@Suite("Формат лога")
struct LogFormatTests {
    @Test("logformat пишется одним аргументом в кавычках")
    func logFormatIsQuoted() {
        let text = renderer.render(.starter())
        let line = text.split(separator: "\n").first { $0.hasPrefix("logformat") }
        let unwrapped = try? #require(line).description
        #expect(unwrapped?.contains("\"") == true)
        // 3proxy принимает ровно один аргумент: команда + значение в кавычках.
        #expect(ConfigParser.tokenize(unwrapped ?? "").count == 2)
    }

    @Test("Формат лога переживает round-trip")
    func logFormatRoundTrips() {
        let original = ProxyProfile.starter()
        let text = renderer.render(original)
        let parsed = ConfigParser().parse(text, name: "round").profile
        #expect(parsed.global.logFormat == original.global.logFormat)
    }
}

@Suite("Выход наружу только через апстрим")
struct FailClosedTests {
    private func profileWithoutUpstream() -> ProxyProfile {
        var profile = ProxyProfile.starter()
        for index in profile.services.indices {
            profile.services[index].parents = []
        }
        return profile
    }

    @Test("Без апстрима в конфиге нет ни одного allow")
    func noAllowWithoutUpstream() {
        let text = renderer.render(profileWithoutUpstream())
        #expect(!text.split(separator: "\n").contains { $0.hasPrefix("allow") })
    }

    @Test("Без апстрима всё запрещено явным deny")
    func deniesEverythingWithoutUpstream() {
        let text = renderer.render(profileWithoutUpstream())
        #expect(text.contains("deny *"))
    }

    @Test("auth none не пишется никогда — он отключает и ACL, и parent")
    func neverWritesAuthNone() {
        var profile = ProxyProfile.starter()
        for index in profile.services.indices {
            profile.services[index].authMethods = [.none]
        }
        let text = renderer.render(profile)
        #expect(!text.contains("auth none"))
        #expect(text.contains("auth iponly"))
    }

    @Test("С апстримом allow возвращается и parent идёт следом")
    func allowReturnsWithUpstream() {
        var profile = ProxyProfile.starter()
        var parent = ParentProxy()
        parent.host = "1.2.3.4"
        parent.port = 1080
        parent.kind = .socks5Plus
        profile.services[0].parents = [parent]
        profile.services[0].rules = [AccessRule(action: .allow, sources: "127.0.0.1")]

        let lines = renderer.render(profile).split(separator: "\n").map(String.init)
        let allowIndex = lines.firstIndex { $0.hasPrefix("allow") }
        let parentIndex = lines.firstIndex { $0.hasPrefix("parent") }
        #expect(allowIndex != nil)
        #expect(parentIndex != nil)
        // parent расширяет последнее allow, поэтому обязан идти после него.
        #expect((allowIndex ?? 0) < (parentIndex ?? 0))
    }
}

@Suite("Блокировка важнее сохранности правил")
struct BlockedConfigTests {
    /// Round-trip держится для конфигов с апстримом. Без него правила в файл не попадают
    /// вовсе — иначе `allow` без `parent` означал бы прямой выход в сеть. Правила при этом
    /// никуда не деваются: они живут в profiles.json, а конфиг — их проекция.
    @Test("Без апстрима правила не переносятся в конфиг — и это намеренно")
    func rulesAreDroppedWhenBlocked() {
        var profile = ProxyProfile.starter()
        profile.services[0].parents = []
        profile.services[0].rules = [AccessRule(action: .allow, sources: "10.0.0.1")]

        let text = renderer.render(profile)
        #expect(!text.contains("10.0.0.1"))
        #expect(text.contains("deny *"))
    }
}

@Suite("Активный апстрим")
struct ActiveUpstreamTests {
    private func upstream(_ host: String, port: Int = 1080) -> ParentProxy {
        var parent = ParentProxy()
        parent.host = host
        parent.port = port
        parent.kind = .socks5Plus
        return parent
    }

    /// При нескольких `parent` с одинаковым весом 3proxy выбирает из группы случайно —
    /// поэтому в конфиг обязан попасть ровно один, и именно выбранный.
    @Test("В конфиг попадает ровно один parent — выбранный")
    func rendersOnlyTheActiveUpstream() {
        var profile = twoServiceProfile()
        let first = upstream("10.9.0.1")
        let second = upstream("10.9.0.2")
        let third = upstream("10.9.0.3")
        profile.services[0].parents = [first, second, third]
        profile.services[0].activeParentID = second.id
        profile.services[1].parents = []

        let lines = renderer.render(profile).split(separator: "\n").map(String.init)
        let parentLines = lines.filter { $0.hasPrefix("parent ") }

        #expect(parentLines.count == 1)
        #expect(parentLines.first == "parent 1000 socks5+ 10.9.0.2 1080")
        #expect(!lines.contains { $0.contains("10.9.0.1") })
        #expect(!lines.contains { $0.contains("10.9.0.3") })
    }

    /// Профили, сохранённые до появления поля, активного апстрима не знают.
    @Test("Без выбранного берётся первый апстрим в списке")
    func fallsBackToTheFirstUpstream() {
        var profile = ProxyProfile.starter()
        profile.services[0].parents = [upstream("10.9.0.1"), upstream("10.9.0.2")]
        profile.services[0].activeParentID = nil

        let text = renderer.render(profile)
        #expect(text.contains("parent 1000 socks5+ 10.9.0.1 1080"))
        #expect(!text.contains("10.9.0.2"))
    }

    @Test("Ссылка на удалённый апстрим не оставляет сервис без parent")
    func danglingIdentifierFallsBack() throws {
        var profile = ProxyProfile.starter()
        profile.services[0].parents = [upstream("10.9.0.1")]
        profile.services[0].activeParentID = UUID()

        let lines = renderer.render(profile).split(separator: "\n").map(String.init)
        #expect(lines.contains("parent 1000 socks5+ 10.9.0.1 1080"))
        // Блок этого сервиса не должен схлопнуться в «всё запрещено».
        let serviceIndex = try #require(lines.firstIndex { $0.hasPrefix("proxy ") })
        #expect(!lines[..<serviceIndex].contains("deny *"))
    }

    /// Вес имеет смысл только внутри группы; с одним `parent` он обязан быть 1000,
    /// иначе 3proxy с какой-то вероятностью пойдёт напрямую.
    @Test("Вес выбранного апстрима всегда 1000")
    func activeUpstreamAlwaysWeighsFull() {
        var profile = ProxyProfile.starter()
        var parent = upstream("10.9.0.1")
        parent.weight = 250
        profile.services[0].parents = [parent]
        profile.services[0].activeParentID = parent.id

        let text = renderer.render(profile)
        #expect(text.contains("parent 1000 socks5+ 10.9.0.1 1080"))
    }

    @Test("Апстрим без хоста не считается выбранным")
    func emptyHostIsNotUsable() {
        var profile = ProxyProfile.starter()
        let blank = ParentProxy()
        let real = upstream("10.9.0.1")
        profile.services[0].parents = [blank, real]
        profile.services[0].activeParentID = blank.id

        let text = renderer.render(profile)
        #expect(text.contains("parent 1000 socks5+ 10.9.0.1 1080"))
    }

    @Test("После разбора конфига выбранным становится прочитанный parent")
    func parsingMarksTheParentActive() {
        var profile = ProxyProfile.starter()
        let chosen = upstream("10.9.0.2")
        profile.services[0].parents = [upstream("10.9.0.1"), chosen]
        profile.services[0].activeParentID = chosen.id

        let parsed = ConfigParser().parse(renderer.render(profile)).profile
        let service = parsed.services[0]

        #expect(service.parents.count == 1)
        #expect(service.activeParentID == service.parents.first?.id)
        #expect(service.activeParent?.host == "10.9.0.2")
        // Повторный рендер даёт тот же текст — round-trip держится.
        #expect(renderer.render(parsed).contains("parent 1000 socks5+ 10.9.0.2 1080"))
    }
}
