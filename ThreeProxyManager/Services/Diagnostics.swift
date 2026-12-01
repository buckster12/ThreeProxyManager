import Foundation
import Network
import Observation

/// One line of the diagnostics report.
struct DiagnosticStep: Identifiable, Sendable, Equatable {
    enum Outcome: Sendable, Equatable {
        case ok(String)
        case warning(String)
        case failed(String)
        /// Nothing to check yet, because an earlier step already answered the question.
        case skipped(String)

        var detail: String {
            switch self {
            case .ok(let text), .warning(let text), .failed(let text), .skipped(let text): text
            }
        }
    }

    var id: String { title }
    var title: String
    var outcome: Outcome
    /// What to do about it, when the answer is not "nothing".
    var advice: String?
}

/// Walks the whole chain — binary, config, daemon, upstream, and finally a request that
/// takes the exact route a browser takes — and says which link is broken.
///
/// It exists because every failure in this app looks the same from the outside: the browser
/// spins. The upstream can be alive and still useless, the config on disk can be older than
/// the profile, the local proxy can be listening and answering `deny *`. Each of those was
/// found by hand at least once, and each time the evidence was a two-line difference in a log.
@MainActor
@Observable
final class DiagnosticsModel {
    private(set) var steps: [DiagnosticStep] = []
    private(set) var isRunning = false
    private(set) var finishedAt: Date?

    /// Everything the run needs, gathered on the main actor before any network work starts.
    struct Input: Sendable {
        var binaryPath: String?
        var isDaemonRunning: Bool
        var listeningPorts: [Int]
        var isConfigStale: Bool
        var service: ProxyService?
        var proxyCredentials: (user: String, password: String)?
        var nameserverIsLocal: Bool
        var dnsWarning: String?
    }

    var summary: String? {
        guard !steps.isEmpty, !isRunning else { return nil }
        if let broken = steps.first(where: { if case .failed = $0.outcome { return true } else { return false } }) {
            return "Цепочка рвётся здесь: \(broken.title)."
        }
        if steps.contains(where: { if case .warning = $0.outcome { return true } else { return false } }) {
            return "Работает, но есть к чему придраться."
        }
        return "Вся цепочка проходит — от локального прокси до выхода наружу."
    }

    func run(_ input: Input) async {
        guard !isRunning else { return }
        isRunning = true
        steps = []
        finishedAt = nil
        defer {
            isRunning = false
            finishedAt = Date()
        }

        add(binaryStep(input))
        add(configStep(input))
        add(daemonStep(input))

        guard let service = input.service else {
            add(.init(title: "Локальный прокси", outcome: .failed("Сервис не выбран"),
                      advice: "Создайте HTTP-прокси в разделе «Сервисы»."))
            return
        }

        guard let upstream = service.activeParent else {
            add(.init(title: "Апстрим", outcome: .failed("Не задан ни один"),
                      advice: "Без апстрима конфиг сервиса — только `deny *`, наружу не идёт ничего. "
                            + "Добавьте SOCKS5 на вкладке «Parent SOCKS»."))
            add(.init(title: "Сквозной запрос через локальный прокси",
                      outcome: .skipped("Проверять нечего: наружу закрыто")))
            return
        }

        await addUpstreamSteps(upstream)
        add(dnsStep(input))
        await add(endToEndStep(service: service, credentials: input.proxyCredentials))
    }

    // MARK: - Steps

    private func binaryStep(_ input: Input) -> DiagnosticStep {
        guard let path = input.binaryPath else {
            return .init(title: "Бинарь 3proxy", outcome: .failed("Не найден"),
                         advice: "Настройки → 3proxy → «Установить 3proxy…».")
        }
        return .init(title: "Бинарь 3proxy", outcome: .ok(path))
    }

    private func configStep(_ input: Input) -> DiagnosticStep {
        guard input.isDaemonRunning else {
            return .init(title: "Конфиг", outcome: .skipped("Демон не запущен, сравнивать не с чем"))
        }
        guard input.isConfigStale else {
            return .init(title: "Конфиг", outcome: .ok("Совпадает с тем, что показывает приложение"))
        }
        return .init(title: "Конфиг", outcome: .failed("3proxy работает со старым"),
                     advice: "Демон читает файл один раз, при старте. Нажмите «Применить» — "
                           + "до этого всё, что вы меняли, существует только в интерфейсе.")
    }

    private func daemonStep(_ input: Input) -> DiagnosticStep {
        guard input.isDaemonRunning else {
            return .init(title: "Демон", outcome: .failed("Не запущен"),
                         advice: "Нажмите «Запустить».")
        }
        guard let port = input.service?.port else {
            return .init(title: "Демон", outcome: .ok("Процесс жив"))
        }
        guard input.listeningPorts.contains(port) else {
            return .init(title: "Демон", outcome: .failed("Процесс жив, но порт \(port) не слушается"),
                         advice: "Обычно это отвергнутая директива в конфиге — смотрите «Вывод процесса» в логе.")
        }
        return .init(title: "Демон", outcome: .ok("Слушает порт \(port)"))
    }

    private func dnsStep(_ input: Input) -> DiagnosticStep {
        if let warning = input.dnsWarning {
            return .init(title: "DNS", outcome: .warning("Имена уходят в открытый DNS"), advice: warning)
        }
        guard input.nameserverIsLocal else {
            return .init(title: "DNS", outcome: .warning("Имена уходят в открытый DNS"),
                         advice: "Настройки → Браузер → «Не выпускать DNS наружу».")
        }
        return .init(title: "DNS", outcome: .ok("Резолвер локальный, имена наружу не уходят"))
    }

    private func addUpstreamSteps(_ upstream: ParentProxy) async {
        guard upstream.kind.isCheckable else {
            add(.init(title: "Апстрим отвечает",
                      outcome: .warning("Тип \(upstream.kind.displayName) — проверка умеет только SOCKS5"),
                      advice: "Сквозной запрос ниже всё равно покажет, ходит ли трафик."))
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .skipped("Апстрим не SOCKS5")))
            add(.init(title: "Выходной IP", outcome: .skipped("Апстрим не SOCKS5")))
            return
        }
        let health = await UpstreamProbe.check(upstream, checksBrowser: false)
        switch health.state {
        case .alive(let ms):
            add(.init(title: "Апстрим отвечает", outcome: .ok("\(upstream.host):\(upstream.port) — \(ms) мс")))
        default:
            add(.init(title: "Апстрим отвечает", outcome: .failed(health.summary),
                      advice: "Проверьте адрес, логин и пароль на вкладке «Parent SOCKS»."))
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .skipped("Апстрим не отвечает")))
            add(.init(title: "Выходной IP", outcome: .skipped("Апстрим не отвечает")))
            return
        }

        switch await UpstreamProbe.browserReach(upstream) {
        case .ok:
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .ok("Проходит")))
        case .dropsLargeHandshake:
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .failed("Апстрим его роняет"),
                      advice: "Chrome и Brave шлют ~1800 байт, этот прокси глотает всё крупнее ~1 КБ "
                            + "и не отвечает. SOCKS-проверку он проходит, а каждая HTTPS-страница "
                            + "висит вечно. Лечится только заменой апстрима."))
        case .testHostUnreachable(let reason):
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .warning("Проверить не вышло"),
                      advice: reason))
        case .notChecked:
            add(.init(title: "Браузерное TLS-рукопожатие", outcome: .skipped("Не проверялось")))
        }

        if let exit = await UpstreamProbe.exitAddress(upstream) {
            add(.init(title: "Выходной IP", outcome: .ok("\(exit) — этот адрес видит сайт")))
        } else {
            add(.init(title: "Выходной IP", outcome: .warning("Узнать не удалось")))
        }
    }

    /// The one check nothing else covers: a request down the exact path the browser uses —
    /// into the local proxy, through its ACLs and its `parent`, out to a real site.
    private func endToEndStep(service: ProxyService,
                              credentials: (user: String, password: String)?) async -> DiagnosticStep {
        let host = service.bindAddress.trimmed.isEmpty ? "127.0.0.1" : service.bindAddress.trimmed
        let title = "Сквозной запрос через локальный прокси"
        do {
            let reply = try await LocalProxyProbe.fetchHandshake(
                proxyHost: host, proxyPort: service.port,
                target: UpstreamProbe.testHost, targetPort: UpstreamProbe.testPort,
                credentials: credentials,
                helloSize: UpstreamProbe.browserHelloSize
            )
            return .init(title: title, outcome: .ok("\(host):\(service.port) → \(UpstreamProbe.testHost): "
                                                    + "ответ \(reply) байт"))
        } catch let error as LocalProxyProbe.Failure {
            return .init(title: title, outcome: .failed(error.message), advice: error.advice)
        } catch {
            return .init(title: title, outcome: .failed(error.localizedDescription))
        }
    }

    private func add(_ step: DiagnosticStep) {
        steps.append(step)
    }
}

/// Speaks HTTP CONNECT to the app's own proxy, the way a browser would.
enum LocalProxyProbe {
    struct Failure: Error {
        var message: String
        var advice: String?
    }

    /// Opens a tunnel through the local proxy and puts a browser-sized ClientHello down it.
    /// Returns how many bytes came back.
    static func fetchHandshake(proxyHost: String, proxyPort: Int,
                               target: String, targetPort: UInt16,
                               credentials: (user: String, password: String)?,
                               helloSize: Int,
                               timeout: TimeInterval = 20) async throws -> Int {
        guard proxyPort > 0, proxyPort <= 65535,
              let port = NWEndpoint.Port(rawValue: UInt16(proxyPort))
        else {
            throw Failure(message: "Некорректный порт \(proxyPort)", advice: nil)
        }
        return try await withTimeout(timeout) {
            let channel = Channel(host: proxyHost, port: port)
            defer { channel.close() }
            do {
                try await channel.open()
            } catch {
                throw Failure(message: "Порт \(proxyHost):\(proxyPort) не принимает соединения",
                              advice: "3proxy не запущен или слушает другой адрес.")
            }

            var request = "CONNECT \(target):\(targetPort) HTTP/1.1\r\nHost: \(target):\(targetPort)\r\n"
            if let credentials {
                let token = Data("\(credentials.user):\(credentials.password)".utf8).base64EncodedString()
                request += "Proxy-Authorization: Basic \(token)\r\n"
            }
            request += "\r\n"
            try await channel.send(Array(request.utf8))

            let head = try await channel.receiveSome(max: 1024)
            let status = String(bytes: head, encoding: .utf8)?
                .split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
            guard status.contains(" 200") else {
                throw Self.failure(forStatus: status)
            }

            try await channel.send(UpstreamProbe.clientHello(host: target, paddedTo: helloSize))
            let reply = try await channel.receiveSome(max: 8192)
            guard !reply.isEmpty else {
                throw Failure(message: "Туннель открылся, но на TLS-рукопожатие ответа нет",
                              advice: "Так ведёт себя апстрим, который роняет большие рукопожатия.")
            }
            return reply.count
        }
    }

    private static func failure(forStatus status: String) -> Failure {
        if status.contains(" 403") {
            return Failure(message: "Прокси ответил 403 — запрос запрещён его правилами",
                           advice: "Обычно это сервис без апстрима: тогда в конфиге у него только "
                                 + "`deny *`. Проверьте, что апстрим принадлежит именно тому сервису, "
                                 + "который слушает этот порт.")
        }
        if status.contains(" 407") {
            return Failure(message: "Прокси требует логин и пароль",
                           advice: "Задайте их в карточке локального прокси.")
        }
        return Failure(message: status.isEmpty ? "Прокси закрыл соединение молча" : "Прокси ответил: \(status)",
                       advice: nil)
    }
}
