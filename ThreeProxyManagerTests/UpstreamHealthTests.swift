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
}
