import Darwin
import Foundation
import Testing

@testable import ThreeProxyManager

private func scratchFile(_ name: String = "log") -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "tpm-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: name)
}

@Suite("Журнал программы и очистка лога")
struct ProgramLogTests {
    @Test("Запись попадает в файл с меткой времени")
    func writesStampedLine() throws {
        let log = ProgramLog(url: scratchFile())
        log.write("Запуск")
        log.write("Остановлен")
        let text = try String(contentsOf: log.url, encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("  Запуск"))
        #expect(lines[1].hasSuffix("  Остановлен"))
        #expect(lines[0].range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}  "#, options: .regularExpression) != nil)
    }

    /// Ровно так «очищенный» лог возвращался: писатель без O_APPEND продолжал с прежнего
    /// смещения, и файл вырастал обратно, начинаясь с нулей.
    @Test("После обрезки дозапись идёт с начала файла, без нулей")
    func truncateUnderOpenWriter() throws {
        let url = scratchFile()
        let handle = try #require(LogFile.appendingHandle(at: url))
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(String(repeating: "старое\n", count: 200).utf8))

        try LogFile.truncate(url)
        try handle.write(contentsOf: Data("новое\n".utf8))

        let data = try Data(contentsOf: url)
        #expect(!data.contains(0))
        #expect(String(decoding: data) == "новое\n")
    }

    @Test("Очистка в окне лога обрезает файл, и строки не возвращаются")
    @MainActor
    func tailerClearDoesNotComeBack() throws {
        let log = ProgramLog(url: scratchFile())
        log.write("первая")
        log.write("вторая")
        let tailer = LogTailer()
        tailer.follow(log.url, interval: 3600)
        defer { tailer.stop() }
        let showsSecond = tailer.lines.contains { $0.hasSuffix("вторая") }
        #expect(showsSecond)

        try tailer.clearFile()
        tailer.reload(force: true)
        let screenIsEmpty = tailer.lines.allSatisfy { $0.isEmpty }
        #expect(screenIsEmpty)

        log.write("третья")
        tailer.reload()
        let shown = tailer.lines.filter { !$0.isEmpty }
        #expect(shown.count == 1)
        #expect(shown.first?.hasSuffix("третья") == true)
    }

    @Test("Новые строки — после смещения, а у обрезанного файла — все")
    func newLinesAfterOffset() throws {
        let url = scratchFile()
        let log = ProgramLog(url: url)
        log.write("до")
        let offset = UInt64(try Data(contentsOf: url).count)
        log.write("после")
        #expect(DaemonController.newLines(in: url, after: offset).map { $0.hasSuffix("после") } == [true])

        try LogFile.truncate(url)
        log.write("заново")
        #expect(DaemonController.newLines(in: url, after: offset).count == 1)
    }
}

@Suite("Почему 3proxy не запустился")
struct DaemonFailureTests {
    /// `terminationStatus` у убитого сигналом процесса — номер сигнала. Наш же SIGTERM
    /// показывался как «код выхода 15».
    @Test("SIGTERM — остановка, а не «код выхода 15»")
    func sigtermIsStop() {
        #expect(DaemonController.phase(afterExit: SIGTERM, reason: .uncaughtSignal) == .stopped)
        #expect(DaemonController.phase(afterExit: SIGKILL, reason: .uncaughtSignal) == .stopped)
    }

    @Test("Настоящий код выхода и падение остаются сбоем")
    func realFailuresStayFailures() {
        #expect(DaemonController.phase(afterExit: 15, reason: .exit) == .failed("код выхода 15"))
        #expect(DaemonController.phase(afterExit: 0, reason: .exit) == .stopped)
        guard case .failed(let text) = DaemonController.phase(afterExit: SIGSEGV, reason: .uncaughtSignal) else {
            Issue.record("SIGSEGV должен быть сбоем")
            return
        }
        #expect(text.hasPrefix("упал"))
    }

    @Test("Занятый порт объясняется словами, с номером порта")
    func addressInUseIsExplained() {
        let profile = ProxyProfile.starter()
        let lines = ["bind(): Address already in use"]
        let reason = DaemonController.explain(lines, profile: profile)
        #expect(reason?.contains("3128") == true)
        #expect(reason?.contains("занят") == true)
    }

    /// Журнал общий: свои строки приложения не должны становиться «причиной» отказа.
    @Test("В причину попадает вывод 3proxy, а не строки приложения")
    func ownLinesAreNotReasons() {
        let lines = [
            ProgramLog.line("Запуск — Дочерний процесс приложения", at: Date()),
            "error: cannot open log file",
            ProgramLog.line("Процесс 3proxy (pid 1) завершился: код 1", at: Date()),
        ].flatMap { $0.split(separator: "\n").map(String.init) }
        #expect(DaemonController.processOutput(lines) == ["error: cannot open log file"])
    }

    @Test("Отвергнутая директива называется прямо")
    func unknownCommandIsExplained() {
        let reason = DaemonController.explain(["Unknown command: 'logformat' line 14"],
                                              profile: ProxyProfile.starter())
        #expect(reason?.contains("logformat") == true)
    }

    @Test("Ошибка про занятый порт называет, кто его держит")
    func portBusyNamesHolder() {
        let holder = PortProbe.Holder(pid: 4242, command: "/opt/homebrew/bin/squid -N")
        let text = DaemonError.portBusy(3128, holder).localizedDescription
        #expect(text.contains("3128"))
        #expect(text.contains("squid (pid 4242)"))
    }

    @Test("pid из вывода lsof")
    func lsofPID() {
        #expect(PortProbe.parseLsofPID("p812\nf5\n") == 812)
        #expect(PortProbe.parseLsofPID("") == nil)
    }
}
