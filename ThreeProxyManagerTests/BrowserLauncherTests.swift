import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Запуск браузера через прокси")
struct BrowserLauncherTests {
    private func makeProfile(kinds: [ServiceKind]) -> ProxyProfile {
        var profile = ProxyProfile()
        profile.services = kinds.map { ProxyService.makeDefault(kind: $0) }
        return profile
    }

    @Test("SOCKS предпочитается HTTP-прокси")
    func prefersSocks() throws {
        let profile = makeProfile(kinds: [.proxy, .socks])
        #expect(BrowserLauncher.preferredService(in: profile)?.kind == .socks)
    }

    @Test("Без SOCKS берётся HTTP-прокси")
    func fallsBackToHTTP() throws {
        let profile = makeProfile(kinds: [.proxy])
        #expect(BrowserLauncher.preferredService(in: profile)?.kind == .proxy)
    }

    @Test("Порт-маппер браузеру не годится")
    func ignoresNonBrowserServices() {
        let profile = makeProfile(kinds: [.tcppm, .dnspr])
        #expect(BrowserLauncher.preferredService(in: profile) == nil)
    }

    @Test("Адрес прокси собирается по типу сервиса")
    func buildsProxyServerValue() {
        var socks = ProxyService.makeDefault(kind: .socks)
        socks.port = 1080
        socks.bindAddress = "127.0.0.1"
        #expect(BrowserLauncher.proxyServer(for: socks) == "socks5://127.0.0.1:1080")

        var http = ProxyService.makeDefault(kind: .proxy)
        http.port = 3128
        http.bindAddress = ""
        #expect(BrowserLauncher.proxyServer(for: http) == "http://127.0.0.1:3128")
    }

    @Test("Своя папка профиля — иначе уже открытый Brave проигнорирует флаги")
    func alwaysPassesUserDataDir() {
        let socks = ProxyService.makeDefault(kind: .socks)
        let directory = URL(fileURLWithPath: "/tmp/brave-profile")
        let arguments = BrowserLauncher.command(for: socks, userDataDirectory: directory,
                                                forceRemoteDNS: false)
        #expect(arguments.contains("--user-data-dir=/tmp/brave-profile"))
    }

    @Test("Для SOCKS имена резолвит прокси, а сам адрес прокси остаётся резолвимым")
    func forcesRemoteDNSForSocks() {
        var socks = ProxyService.makeDefault(kind: .socks)
        socks.bindAddress = "127.0.0.1"
        let arguments = BrowserLauncher.command(for: socks,
                                                userDataDirectory: URL(fileURLWithPath: "/tmp/p"),
                                                forceRemoteDNS: true)
        #expect(arguments.contains("--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1"))
    }

    @Test("HTTP-прокси не нуждается в подмене резолвера")
    func skipsResolverRulesForHTTP() {
        let http = ProxyService.makeDefault(kind: .proxy)
        let arguments = BrowserLauncher.command(for: http,
                                                userDataDirectory: URL(fileURLWithPath: "/tmp/p"),
                                                forceRemoteDNS: true)
        #expect(!arguments.contains { $0.hasPrefix("--host-resolver-rules") })
    }

    @Test("Выключенная галочка убирает подмену резолвера")
    func respectsRemoteDNSToggle() {
        let socks = ProxyService.makeDefault(kind: .socks)
        let arguments = BrowserLauncher.command(for: socks,
                                                userDataDirectory: URL(fileURLWithPath: "/tmp/p"),
                                                forceRemoteDNS: false)
        #expect(!arguments.contains { $0.hasPrefix("--host-resolver-rules") })
    }
}
