import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Разбор строки апстрима")
struct UpstreamLineTests {
    @Test("user:pass@host:port")
    func credentialsBeforeHost() throws {
        let parent = try #require(ParentProxy.parse("alice:s3cret@1.2.3.4:1080"))
        #expect(parent.host == "1.2.3.4")
        #expect(parent.port == 1080)
        #expect(parent.username == "alice")
        #expect(parent.password == "s3cret")
        #expect(parent.weight == 1000)
    }

    @Test("host:port:user:pass")
    func credentialsAfterHost() throws {
        let parent = try #require(ParentProxy.parse("1.2.3.4:1080:alice:s3cret"))
        #expect(parent.host == "1.2.3.4")
        #expect(parent.port == 1080)
        #expect(parent.username == "alice")
        #expect(parent.password == "s3cret")
    }

    @Test("host:port без логина")
    func withoutCredentials() throws {
        let parent = try #require(ParentProxy.parse("proxy.example.com:1080"))
        #expect(parent.host == "proxy.example.com")
        #expect(parent.port == 1080)
        #expect(parent.username.isEmpty)
        #expect(parent.password.isEmpty)
    }

    @Test("По умолчанию socks5+, чтобы DNS не утекал мимо прокси")
    func defaultsToRemoteDNS() throws {
        #expect(try #require(ParentProxy.parse("1.2.3.4:1080")).kind == .socks5Plus)
        // Голая схема socks5 читается так же: обычный socks5 резолвит имена локально.
        #expect(try #require(ParentProxy.parse("socks5://1.2.3.4:1080")).kind == .socks5Plus)
    }

    @Test("Схема в строке задаёт тип")
    func schemeSelectsKind() throws {
        #expect(try #require(ParentProxy.parse("http://1.2.3.4:3128")).kind == .http)
        #expect(try #require(ParentProxy.parse("socks4://1.2.3.4:1080")).kind == .socks4)
        #expect(try #require(ParentProxy.parse("socks4a://1.2.3.4:1080")).kind == .socks4Plus)
    }

    @Test("Пароль со знаком @ не ломает разбор")
    func passwordWithAtSign() throws {
        let parent = try #require(ParentProxy.parse("alice:p@ss@1.2.3.4:1080"))
        #expect(parent.host == "1.2.3.4")
        #expect(parent.username == "alice")
        #expect(parent.password == "p@ss")
    }

    @Test("Мусор и негодные порты отбрасываются")
    func rejectsGarbage() {
        #expect(ParentProxy.parse("") == nil)
        #expect(ParentProxy.parse("просто текст") == nil)
        #expect(ParentProxy.parse("1.2.3.4") == nil)
        #expect(ParentProxy.parse("1.2.3.4:0") == nil)
        #expect(ParentProxy.parse("1.2.3.4:70000") == nil)
        #expect(ParentProxy.parse("1.2.3.4:порт") == nil)
        #expect(ParentProxy.parse("ftp://1.2.3.4:21") == nil)
    }

    @Test("Список разбирается построчно, негодные строки возвращаются отдельно")
    func parsesListAndReportsRejects() {
        let text = """
        alice:s3cret@1.2.3.4:1080

        # комментарий
        мусор
        5.6.7.8:1080
        """
        let outcome = ParentProxy.parseList(text)
        #expect(outcome.parsed.count == 2)
        #expect(outcome.rejected == ["мусор"])
    }

    @Test("Разобранное сворачивается обратно в ту же строку")
    func roundTripsToLine() throws {
        let line = "alice:s3cret@1.2.3.4:1080"
        #expect(try #require(ParentProxy.parse(line)).lineDescription == line)
    }
}
