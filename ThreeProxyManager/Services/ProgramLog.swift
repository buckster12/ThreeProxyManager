import Darwin
import Foundation

/// Журнал программы — то, что приложение делало с демоном, строкой с меткой времени.
///
/// Нужен потому, что 3proxy о своих бедах пишет туда же, куда и трафик (`bind(): Address
/// already in use` — строка лога подключений с кодом 00000), а о том, что сделало само
/// приложение — убило сироту, сняло старый LaunchAgent, получило SIGTERM — не пишет никто.
struct ProgramLog: Sendable {
    let url: URL

    /// Тот же вид, что у строк 3proxy, — чтобы журналы читались одинаково.
    static func line(_ message: String, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(formatter.string(from: date))  \(message)\n"
    }

    /// Строка, которую написало приложение, а не 3proxy.
    static func isOwnLine(_ line: String) -> Bool {
        line.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}  "#, options: .regularExpression) != nil
    }

    func write(_ message: String, at date: Date = Date()) {
        guard let handle = LogFile.appendingHandle(at: url) else { return }
        defer { try? handle.close() }
        try? handle.write(contentsOf: Data(Self.line(message, at: date).utf8))
    }
}

enum LogFile {
    /// Дескриптор для дозаписи, открытый с `O_APPEND`.
    ///
    /// Без `O_APPEND` пишущий помнит своё смещение: после обрезки файла он продолжит с
    /// прежнего места, и файл снова вырастет до старого размера, начавшись с нулей —
    /// «очищенный» лог возвращается. С ним каждая запись идёт в текущий конец.
    static func appendingHandle(at url: URL) -> FileHandle? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let descriptor = open(url.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Обрезает файл до нуля, не удаляя: 3proxy держит его открытым, и удалённый файл он
    /// продолжал бы писать в никуда, а новый так и не появился бы.
    static func truncate(_ url: URL) throws {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return }
        guard Darwin.truncate(path, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSFilePathErrorKey: path])
        }
    }

    /// Последние `limit` байт файла строками — для поиска ошибки свежего запуска.
    static func tail(of url: URL, limit: Int = 16 * 1024) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(limit) ? size - UInt64(limit) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
    }
}
