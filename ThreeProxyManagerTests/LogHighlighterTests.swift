import Testing

@testable import ThreeProxyManager

/// Строки взяты из настоящего лога: и формат трафика, и вывод процесса.
@Suite("Раскраска лога")
struct LogHighlighterTests {
    @Test("Прошедший запрос — зелёный")
    func completedRequestIsOK() {
        let line = "2026-09-23 15:36:05 +0200 PROXY.3128 00000 - 127.0.0.1:52426 "
            + "5.161.108.183:59349 1834 64 1 CONNECT go-updater.brave.com:443 HTTP/1.1"
        #expect(LogHighlighter.severity(of: line) == .ok)
    }

    /// Ровно так выглядел сломанный апстрим: код 00001 и нули вместо адреса апстрима.
    @Test("Ненулевой код ошибки — красный")
    func failedRequestIsError() {
        let line = "2026-09-23 14:03:11 +0200 PROXY.3128 00001 - 127.0.0.1:64404 "
            + "0.0.0.0:0 0 0 0 CONNECT whoer.net:443 HTTP/1.1"
        #expect(LogHighlighter.severity(of: line) == .error)
    }

    @Test("Служебная строка старта тоже считается успешной")
    func startupLineIsOK() {
        let line = "2026-09-23 15:34:58 +0200 PROXY.3128 00000 - 127.0.0.1:3128 "
            + "0.0.0.0:0 0 0 0 Accepting connections [19679/1801809920]"
        #expect(LogHighlighter.severity(of: line) == .ok)
    }

    /// Вывод процесса — свободный текст, и первое место, куда смотреть, если прокси
    /// вообще не стартует.
    @Test("Отвергнутая директива конфига — красный")
    func rejectedDirectiveIsError() {
        #expect(LogHighlighter.severity(of: "Unknown command: 'logformat' line 14") == .error)
    }

    @Test("Предупреждение — оранжевый, а не красный")
    func warningIsWarning() {
        let line = "[line 15] Warning: current open file ulimits are too low (cur: 256/max: -1), "
            + "maxconn requires at least 400 for every running service."
        #expect(LogHighlighter.severity(of: line) == .warning)
    }

    @Test("Ничего не говорящая строка остаётся нейтральной")
    func plainTextIsNeutral() {
        #expect(LogHighlighter.severity(of: "") == .neutral)
        #expect(LogHighlighter.severity(of: "   ") == .neutral)
        #expect(LogHighlighter.severity(of: "3proxy 0.9.5") == .neutral)
    }

    /// Пять слов и число в шестой позиции ещё не делают строку записью о трафике —
    /// иначе обычный текст красился бы по случайному числу в нём.
    @Test("Число в шестом поле обычного текста не принимается за код")
    func doesNotMistakeProseForTraffic() {
        #expect(LogHighlighter.severity(of: "a b c d 42 e") == .neutral)
        #expect(LogHighlighter.severity(of: "one two three four five six") == .neutral)
    }
}

/// Отказ сервиса 3proxy пишет строкой трафика с кодом 00000 — по коду она «успешная».
@Suite("Отказ сервиса в логе подключений")
struct ServiceFailureLineTests {
    let bindFailure = "2026-12-01 13:47:12 +0100 PROXY.3999 00000 - 127.0.0.1:3999 "
        + "0.0.0.0:0 0 0 0 bind(): Address already in use"

    @Test("bind() с кодом 00000 — красный, а не зелёный")
    func bindFailureIsError() {
        #expect(LogHighlighter.severity(of: bindFailure) == .error)
    }

    @Test("Из строки трафика достаётся только сообщение")
    func messageIsExtracted() {
        #expect(LogHighlighter.message(of: bindFailure) == "bind(): Address already in use")
        #expect(LogHighlighter.message(of: "Unknown command: 'x' line 3") == "Unknown command: 'x' line 3")
    }

    @Test("Запрос со скобками в имени не считается отказом")
    func requestIsNotSystemCall() {
        let line = "2026-12-01 13:47:12 +0100 PROXY.3128 00000 - 127.0.0.1:5000 "
            + "1.2.3.4:1080 10 20 1 CONNECT errors.example.com:443 HTTP/1.1"
        #expect(LogHighlighter.severity(of: line) == .ok)
    }
}
