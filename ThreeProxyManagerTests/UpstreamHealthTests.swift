import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Проверка апстримов")
struct UpstreamHealthTests {
    // Живых сокетов здесь нет намеренно: на машине с сетевым файрволом такие тесты
    // подвисают на запросе разрешения при каждой пересборке. Хендшейк SOCKS5 проверяется
    // вручную кнопкой «Проверить» в разделе Parent SOCKS.

    @Test("Литеральные адреса не требуют резолва")
    func numericAddressesAreRecognised() {
        #expect(GeoLookup.isNumericAddress("1.2.3.4"))
        #expect(GeoLookup.isNumericAddress("2001:db8::1"))
        #expect(!GeoLookup.isNumericAddress("proxy.example.com"))
        #expect(!GeoLookup.isNumericAddress(""))
    }

    @Test("Сводка состояния читается человеком")
    func summaryReadsWell() {
        #expect(UpstreamHealth(state: .alive(milliseconds: 42)).summary == "42 мс")
        #expect(UpstreamHealth(state: .failed("нет ответа")).summary == "нет ответа")
        #expect(UpstreamHealth().summary == "не проверялся")
    }

    /// Апстрим, который отвечает за 40 мс и при этом вешает каждую HTTPS-страницу, обязан
    /// выглядеть проблемным, а не лучшим в списке.
    @Test("Живой, но негодный для браузера — так и написано")
    func browserBrokenShowsInSummary() {
        var health = UpstreamHealth(state: .alive(milliseconds: 40))
        health.browserReach = .dropsLargeHandshake
        #expect(health.isBrowserBroken)
        #expect(health.summary == "40 мс — но не для браузера")
        #expect(health.warning != nil)

        var fine = UpstreamHealth(state: .alive(milliseconds: 40))
        fine.browserReach = .ok
        #expect(!fine.isBrowserBroken)
        #expect(fine.summary == "40 мс")
        #expect(fine.warning == nil)
    }

    @Test("ClientHello добивается до заданного размера и остаётся TLS-записью")
    func clientHelloPadsToSize() {
        let small = UpstreamProbe.clientHello(host: "example.com", paddedTo: 0)
        #expect(small.count < 200)

        let big = UpstreamProbe.clientHello(host: "example.com", paddedTo: 1800)
        #expect(big.count == 1800)

        // 0x16 handshake, версия записи 0x0301, дальше 0x01 — client_hello.
        #expect(big[0] == 0x16 && big[1] == 0x03 && big[2] == 0x01)
        #expect(big[5] == 0x01)
        // Длина в заголовке записи обязана сойтись с фактической.
        let declared = Int(big[3]) << 8 | Int(big[4])
        #expect(declared == big.count - 5)
    }

    @Test("Запрошенный размер меньше минимального не ломает рукопожатие")
    func clientHelloIgnoresTooSmallRequest() {
        let hello = UpstreamProbe.clientHello(host: "example.com", paddedTo: 10)
        #expect(hello.count > 10)
        #expect(hello[0] == 0x16)
    }

    /// Адрес прокси и адрес, который видит сайт, у цепочек разные — именно второй и
    /// вытаскивается из ответа эхо-сервиса.
    @Test("Выходной адрес вынимается из ответа, а заголовки игнорируются")
    func parsesEchoedAddress() {
        let plain = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n203.0.113.7"
        #expect(UpstreamProbe.parseEchoedAddress(Array(plain.utf8)) == "203.0.113.7")

        // Ответ по частям кладёт размер отдельной строкой перед значением.
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nb\r\n203.0.113.7\r\n0\r\n\r\n"
        #expect(UpstreamProbe.parseEchoedAddress(Array(chunked.utf8)) == "203.0.113.7")

        let ipv6 = "HTTP/1.1 200 OK\r\n\r\n2001:db8::1"
        #expect(UpstreamProbe.parseEchoedAddress(Array(ipv6.utf8)) == "2001:db8::1")
    }

    @Test("Мусор вместо ответа не превращается в адрес")
    func rejectsNonAddresses() {
        let html = "HTTP/1.1 403 Forbidden\r\n\r\n<html>Access denied</html>"
        #expect(UpstreamProbe.parseEchoedAddress(Array(html.utf8)) == nil)
        // Без пустой строки тела нет вовсе.
        #expect(UpstreamProbe.parseEchoedAddress(Array("HTTP/1.1 200 OK".utf8)) == nil)
        #expect(UpstreamProbe.parseEchoedAddress([]) == nil)
    }

    @Test("Датацентр угадывается по названию сети, residential не утверждается зря")
    func hostingGuess() {
        #expect(GeoLookup.Place(organisation: "AS16276 OVH SAS").hosting == .datacenter)
        #expect(GeoLookup.Place(organisation: "AS14061 DigitalOcean, LLC").hosting == .datacenter)
        #expect(GeoLookup.Place(organisation: "AS12345 Comcast Cable").hosting == .residential)
        // Без записи ASN выводов не делаем.
        #expect(GeoLookup.Place().hosting == .unknown)
        #expect(GeoLookup.Place(organisation: "   ").hosting == .unknown)
    }

    @Test("Из записи ASN вынимается имя провайдера")
    func providerName() {
        #expect(GeoLookup.Place(organisation: "AS16276 OVH SAS").providerName == "OVH SAS")
        #expect(GeoLookup.Place(organisation: "Хостинг без ASN").providerName == "Хостинг без ASN")
        #expect(GeoLookup.Place().providerName == nil)
    }

    @Test("Город и страна склеиваются в короткую строку")
    func placeSummary() {
        let place = GeoLookup.Place(city: "Франкфурт", region: "Hesse", country: "DE")
        #expect(place.summary == "Франкфурт, DE")
        #expect(GeoLookup.Place().summary == nil)
    }

    @MainActor
    @Test("Сортировка: быстрые сверху, мёртвые внизу")
    func sortsFastestFirst() {
        let model = UpstreamsModel()
        var slow = ParentProxy(); slow.host = "slow"
        var fast = ParentProxy(); fast.host = "fast"
        var dead = ParentProxy(); dead.host = "dead"
        var fresh = ParentProxy(); fresh.host = "fresh"

        model.setHealthForTesting(slow.id, .init(state: .alive(milliseconds: 400)))
        model.setHealthForTesting(fast.id, .init(state: .alive(milliseconds: 40)))
        model.setHealthForTesting(dead.id, .init(state: .failed("нет ответа")))

        let order = model.sorted([slow, dead, fresh, fast]).map(\.host)
        #expect(order == ["fast", "slow", "fresh", "dead"])
    }

    /// По скорости такой апстрим может быть первым в списке, а пользы от него нет —
    /// значит и наверху ему делать нечего.
    @MainActor
    @Test("Негодный для браузера уезжает ниже рабочих")
    func browserBrokenSinks() {
        let model = UpstreamsModel()
        var quickButBroken = ParentProxy(); quickButBroken.host = "broken"
        var slowButFine = ParentProxy(); slowButFine.host = "fine"

        var broken = UpstreamHealth(state: .alive(milliseconds: 10))
        broken.browserReach = .dropsLargeHandshake
        model.setHealthForTesting(quickButBroken.id, broken)

        var fine = UpstreamHealth(state: .alive(milliseconds: 900))
        fine.browserReach = .ok
        model.setHealthForTesting(slowButFine.id, fine)

        #expect(model.sorted([quickButBroken, slowButFine]).map(\.host) == ["fine", "broken"])
    }
}
