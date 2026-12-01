import Testing

@testable import ThreeProxyManager

@Suite("Смена типа апстрима")
struct UpstreamKindChangeTests {
    private func service() -> ProxyService {
        var service = ProxyService.makeDefault(kind: .proxy)
        service.parents = [
            ParentProxy.parse("u:p@1.1.1.1:1080")!,
            ParentProxy.parse("u:p@2.2.2.2:1080")!,
        ]
        service.activeParentID = service.parents[1].id
        return service
    }

    @Test("Меняется только выбранный, активный остаётся активным")
    func changesOnlySelected() {
        var service = service()
        let target = service.parents[1].id
        let changed = service.setParentKind(.http, for: [target])
        #expect(changed == [target])
        #expect(service.parents[0].kind == .socks5Plus)
        #expect(service.parents[1].kind == .http)
        #expect(service.activeParentID == target)
    }

    @Test("Тот же тип — не изменение")
    func sameKindIsNoChange() {
        var service = service()
        #expect(service.setParentKind(.socks5Plus, for: Set(service.parents.map(\.id))).isEmpty)
    }

    @Test("Новый тип попадает в конфиг")
    func renderedWithNewKind() {
        var profile = ProxyProfile.starter()
        profile.services[0].parents = [ParentProxy.parse("u:p@1.1.1.1:1080")!]
        let id = profile.services[0].parents[0].id
        profile.services[0].setParentKind(.socks5, for: [id])
        let config = ConfigRenderer(paths: .init(logFile: "/tmp/tpm/t.log", pidFile: "/tmp/tpm/t.pid"))
            .render(profile)
        #expect(config.contains("parent 1000 socks5 1.1.1.1 1080"))
        #expect(!config.contains("socks5+"))
    }

    /// Проверка говорит только на SOCKS5: HTTP-апстрим она признала бы мёртвым, и
    /// «Удалить мёртвые» снесла бы рабочий прокси.
    @Test("Не-SOCKS5 апстрим не объявляется мёртвым")
    @MainActor
    func nonSocksIsNotDead() {
        let model = UpstreamsModel()
        var parent = ParentProxy.parse("u:p@1.1.1.1:8080")!
        parent.kind = .http
        model.check(parent)
        let health = model.health(for: parent)
        #expect(health.state == .unknown)
        #expect(health.summary == "проверка только для SOCKS5")
    }
}
