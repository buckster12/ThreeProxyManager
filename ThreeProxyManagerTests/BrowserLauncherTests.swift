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

    /// Регрессия: апстрим ложился на первый сервис стартового профиля (HTTP 3128), а браузер
    /// уходил на второй (SOCKS 1080) — у того нет parent, значит `deny *`, и в окне пусто,
    /// хотя проверка апстрима зелёная: она ходит к прокси напрямую, мимо 3proxy.
    @Test("Браузер идёт через сервис, которому принадлежат апстримы")
    func followsUpstreamOwner() {
        var profile = makeProfile(kinds: [.proxy, .socks])
        profile.services[0].parents = [ParentProxy(host: "10.0.0.1", port: 1080)]
        let owner = profile.services[0]

        let chosen = BrowserLauncher.launchService(in: profile, owner: owner)
        #expect(chosen?.id == owner.id)
        // Без учёта владельца сработал бы именно этот выбор — и браузер ничего бы не загрузил.
        #expect(BrowserLauncher.preferredService(in: profile)?.kind == .socks)
    }

    @Test("Без владельца выбор прежний")
    func fallsBackWhenNoOwner() {
        let profile = makeProfile(kinds: [.proxy, .socks])
        #expect(BrowserLauncher.launchService(in: profile, owner: nil)?.kind == .socks)
    }

    @Test("Владелец, непригодный для браузера, игнорируется")
    func ignoresUnusableOwner() {
        var profile = makeProfile(kinds: [.proxy, .socks, .tcppm])
        profile.services[2].parents = [ParentProxy(host: "10.0.0.1", port: 1080)]
        let owner = profile.services[2]

        #expect(BrowserLauncher.launchService(in: profile, owner: owner)?.kind == .socks)
    }

    @Test("Выключенный владелец игнорируется")
    func ignoresDisabledOwner() {
        var profile = makeProfile(kinds: [.proxy, .socks])
        profile.services[0].isEnabled = false
        let owner = profile.services[0]

        #expect(BrowserLauncher.launchService(in: profile, owner: owner)?.kind == .socks)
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

    /// WebRTC ходит по UDP, а `--proxy-server` закрывает только TCP: без этого ключа
    /// STUN-запрос уходит напрямую к провайдеру и отдаёт странице реальный адрес — мимо
    /// прокси и мимо главной гарантии приложения. Выключателя у него нет намеренно.
    @Test("WebRTC не выпускается мимо прокси — всегда, для любого сервиса")
    func alwaysBlocksWebRTCLeak() {
        for kind in [ServiceKind.socks, .proxy] {
            for remoteDNS in [true, false] {
                let arguments = BrowserLauncher.command(for: ProxyService.makeDefault(kind: kind),
                                                        userDataDirectory: URL(fileURLWithPath: "/tmp/p"),
                                                        forceRemoteDNS: remoteDNS)
                #expect(arguments.contains("--webrtc-ip-handling-policy=disable_non_proxied_udp"))
            }
        }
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

@Suite("Метка окна Brave")
struct BrowserMarkerTests {
    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "TPMBrowser-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Стартовая страница называет прокси и сервис")
    func startPageNamesTheRoute() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var service = ProxyService.makeDefault(kind: .socks)
        service.port = 1080
        service.name = "Мой SOCKS"
        let url = try #require(BrowserLauncher.writeStartPage(in: directory, service: service,
                                                             remoteDNS: true))
        let html = try String(contentsOf: url, encoding: .utf8)
        #expect(html.contains("socks5://127.0.0.1:1080"))
        #expect(html.contains("Мой SOCKS"))
        #expect(html.contains("socks5+"))
    }

    @Test("Профиль браузера помечается именем и цветом только на первом запуске")
    func seedsProfileOnce() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        BrowserLauncher.seedProfile(at: directory)
        let preferences = directory.appending(path: "Default/Preferences")
        let first = try Data(contentsOf: preferences)
        #expect(String(decoding: first, as: UTF8.self).contains("ThreeProxy"))

        // Повторный запуск не должен затирать то, что пользователь настроил в браузере.
        try Data("{\"profile\":{\"name\":\"изменено\"}}".utf8).write(to: preferences)
        BrowserLauncher.seedProfile(at: directory)
        let second = try String(contentsOf: preferences, encoding: .utf8)
        #expect(second.contains("изменено"))
    }
}

@Suite("Очистка профиля браузера")
struct BrowserResetTests {
    @Test("Удаляются данные браузера, но не тема и стартовая страница")
    func keepsOwnFilesOnly() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
            .appending(path: "TPMReset-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }

        try manager.createDirectory(at: directory.appending(path: "Default"),
                                    withIntermediateDirectories: true)
        try Data("cookies".utf8).write(to: directory.appending(path: "Default/Cookies"))
        try Data("state".utf8).write(to: directory.appending(path: "Local State"))
        try manager.createDirectory(at: directory.appending(path: "theme"),
                                    withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appending(path: "theme/manifest.json"))
        try Data("<html>".utf8).write(to: directory.appending(path: "start.html"))

        BrowserLauncher.resetBrowsingData(in: directory)

        let left = Set(try manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
        #expect(left == ["theme", "start.html"])
    }
}
