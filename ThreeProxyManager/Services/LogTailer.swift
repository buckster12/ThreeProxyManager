import Foundation
import Observation

/// Tails the tail of a log file for the log pane.
///
/// Only the last `windowSize` bytes are read, and only when the file actually grew, so
/// leaving the pane open on a busy proxy stays cheap.
@MainActor
@Observable
final class LogTailer {
    private(set) var lines: [String] = []
    private(set) var fileURL: URL?
    private(set) var isFollowing = false
    private(set) var errorMessage: String?

    /// How much of the file's tail to keep in memory.
    var windowSize: Int = 128 * 1024
    var maximumLines: Int = 1000

    private var timer: Timer?
    private var lastSize: UInt64 = 0

    func follow(_ url: URL, interval: TimeInterval = 1.5) {
        stop()
        fileURL = url
        isFollowing = true
        lastSize = 0
        reload()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isFollowing = false
    }

    /// Обрезает сам файл, а не только экран: прежняя «очистка» стирала строки в памяти, и
    /// следующий же опрос подтягивал их из файла обратно.
    ///
    /// Пишущие (3proxy, launchd, приложение) держат файл с `O_APPEND`, так что новые строки
    /// после обрезки пишутся с начала, а не с прежнего смещения.
    func clearFile() throws {
        guard let fileURL else { return }
        try LogFile.truncate(fileURL)
        lastSize = 0
        lines = []
        errorMessage = nil
    }

    func reload(force: Bool = false) {
        guard let fileURL else { return }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            guard force || size != lastSize else { return }
            lastSize = size

            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            if size > UInt64(windowSize) {
                try handle.seek(toOffset: size - UInt64(windowSize))
            }
            let data = (try handle.readToEnd()) ?? Data()
            var text = String(decoding: data)
            if size > UInt64(windowSize), let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            }
            var result = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if result.count > maximumLines {
                result = Array(result.suffix(maximumLines))
            }
            lines = result
            errorMessage = nil
        } catch {
            lines = []
            let nsError = error as NSError
            let missing = nsError.domain == NSCocoaErrorDomain
                && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError)
            errorMessage = missing ? "Файл лога ещё не создан." : error.localizedDescription
        }
    }
}
