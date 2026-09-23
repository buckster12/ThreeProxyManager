import Foundation
import Testing

@testable import ThreeProxyManager

/// Заглушка отвечает на запросы 3proxy вместо открытого DNS. Живых сокетов тут нет —
/// проверяется сборка ответа, то есть ровно то, что 3proxy разбирает.
@Suite("Локальный резолвер")
struct StubResolverTests {
    /// Запрос A-записи для example.com: заголовок, затем 7example3com0, тип 1, класс 1.
    private func query(name: String, type: UInt16, id: [UInt8] = [0xAB, 0xCD],
                       questions: UInt16 = 1) -> [UInt8] {
        var bytes = id
        bytes += [0x01, 0x00]                                       // стандартный запрос, RD=1
        bytes += [UInt8(questions >> 8), UInt8(questions & 0xFF)]   // QDCOUNT
        bytes += [0, 0, 0, 0, 0, 0]                                 // AN, NS, AR
        for label in name.split(separator: ".") {
            bytes.append(UInt8(label.count))
            bytes += Array(label.utf8)
        }
        bytes.append(0)
        bytes += [UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01]
        return bytes
    }

    @Test("На A-запрос приходит ответ с подставным адресом")
    func answersAQuery() throws {
        let reply = try #require(StubResolver.answer(to: query(name: "example.com", type: 1)))

        #expect(Array(reply[0...1]) == [0xAB, 0xCD])        // идентификатор запроса сохранён
        #expect(reply[2] & 0x80 != 0)                       // QR=1, это ответ
        #expect(reply[3] & 0x0F == 0)                       // RCODE=0
        #expect(Array(reply[4...5]) == [0x00, 0x01])        // QDCOUNT
        #expect(Array(reply[6...7]) == [0x00, 0x01])        // одна запись в ответе
        // Хвост — сама запись: адрес из RFC 5737, который заведомо никуда не ведёт.
        #expect(Array(reply.suffix(4)) == StubResolver.placeholderIPv4)
    }

    @Test("AAAA отвечается адресом из документационного префикса")
    func answersAAAAQuery() throws {
        let reply = try #require(StubResolver.answer(to: query(name: "example.com", type: 28)))
        #expect(Array(reply[6...7]) == [0x00, 0x01])
        #expect(Array(reply.suffix(16)) == StubResolver.placeholderIPv6)
    }

    /// Придумывать записи для типов, которых мы не понимаем, опаснее, чем сказать «пусто»:
    /// 3proxy нужен ответ, а не обязательно записи.
    @Test("Незнакомый тип запроса получает пустой ответ без ошибки")
    func answersUnknownTypeWithEmptyNoError() throws {
        let reply = try #require(StubResolver.answer(to: query(name: "example.com", type: 15)))
        #expect(reply[2] & 0x80 != 0)
        #expect(reply[3] & 0x0F == 0)
        #expect(Array(reply[6...7]) == [0x00, 0x00])
    }

    @Test("Мусор не превращается в ответ")
    func rejectsMalformed() {
        #expect(StubResolver.answer(to: []) == nil)
        #expect(StubResolver.answer(to: [UInt8](repeating: 0, count: 12)) == nil)
        // Ноль вопросов эхом не вернуть.
        #expect(StubResolver.answer(to: query(name: "example.com", type: 1, questions: 0)) == nil)
        // Сжатие имени в секции вопроса недопустимо.
        var pointer: [UInt8] = [0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        pointer += [0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01]
        #expect(StubResolver.answer(to: pointer) == nil)
    }
}

@Suite("Подмена резолвера в конфиге")
struct NameserverOverrideTests {
    private let paths = ConfigRenderer.Paths(logFile: "/tmp/l.log", pidFile: "/tmp/p.pid")

    private func profile(kind: ParentProxy.Kind) -> ProxyProfile {
        var profile = ProxyProfile.starter()
        profile.global.nameservers = ["1.1.1.1", "8.8.8.8"]
        var parent = ParentProxy()
        parent.host = "10.0.0.1"
        parent.port = 1080
        parent.kind = kind
        profile.services[0].parents = [parent]
        profile.services[0].activeParentID = parent.id
        return profile
    }

    @Test("«Плюс» у parent означает резолв на стороне апстрима")
    func plusKindsResolveRemotely() {
        #expect(ParentProxy.Kind.socks5Plus.resolvesRemotely)
        #expect(ParentProxy.Kind.socks4Plus.resolvesRemotely)
        #expect(ParentProxy.Kind.connectPlus.resolvesRemotely)
        #expect(!ParentProxy.Kind.socks5.resolvesRemotely)
        #expect(!ParentProxy.Kind.http.resolvesRemotely)
    }

    /// Без «плюса» 3proxy идёт по тому адресу, который сам отрезолвил, — заглушка увела бы
    /// весь трафик в никуда.
    @Test("Заглушка допустима только при апстримах с «плюсом»")
    func stubOnlyWithRemoteResolvers() {
        #expect(profile(kind: .socks5Plus).upstreamsResolveRemotely)
        #expect(!profile(kind: .socks5).upstreamsResolveRemotely)
        // Сервис без апстрима права голоса не имеет: он всё равно рендерится как deny *.
        #expect(!ProxyProfile.starter().upstreamsResolveRemotely)
    }

    @Test("Подмена вытесняет nserver профиля, не трогая сам профиль")
    func overrideReplacesNameservers() {
        let source = profile(kind: .socks5Plus)
        let config = ConfigRenderer(paths: paths, nameserverOverride: "127.0.0.1:15353").render(source)

        #expect(config.contains("nserver 127.0.0.1:15353"))
        #expect(!config.contains("nserver 1.1.1.1"))
        #expect(!config.contains("nserver 8.8.8.8"))
        // В модели адреса остались: выключение заглушки должно их вернуть.
        #expect(source.global.nameservers == ["1.1.1.1", "8.8.8.8"])
    }

    @Test("Без подмены пишутся адреса из профиля")
    func withoutOverrideKeepsProfileNameservers() {
        let config = ConfigRenderer(paths: paths).render(profile(kind: .socks5Plus))
        #expect(config.contains("nserver 1.1.1.1"))
        #expect(config.contains("nserver 8.8.8.8"))
        #expect(!config.contains("127.0.0.1:"))
    }
}
