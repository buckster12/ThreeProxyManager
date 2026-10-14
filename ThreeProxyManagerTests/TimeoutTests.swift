import Foundation
import Testing

@testable import ThreeProxyManager

@Suite("Таймауты проверок")
struct TimeoutTests {
    /// Работа, которая на отмену не реагирует, — как сетевой колбэк, который так и не
    /// пришёл. Раньше `withTimeout` на ней ждал до победного: «Проверить все» висело минутами.
    private static func stubbornWork(seconds: Double) async -> Int {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                continuation.resume(returning: 1)
            }
        }
    }

    @Test("Срок выходит вовремя, даже если работа игнорирует отмену")
    func deadlineDoesNotWaitForStubbornWork() async {
        let started = Date()
        await #expect(throws: TimeoutError.self) {
            try await withTimeout(0.2) { await Self.stubbornWork(seconds: 3) }
        }
        #expect(Date().timeIntervalSince(started) < 1.5)
    }

    @Test("Успевшая работа отдаёт свой результат")
    func fastWorkWins() async throws {
        let value = try await withTimeout(5) { 42 }
        #expect(value == 42)
    }

    @Test("Ошибка работы доходит как есть, а не как таймаут")
    func workErrorPassesThrough() async {
        await #expect(throws: UpstreamProbeError.self) {
            try await withTimeout(5) { () async throws -> Int in
                throw UpstreamProbeError.rejected("нет")
            }
        }
    }

    @Test("Отмена снаружи прерывает ожидание сразу")
    func outerCancellationStopsWaiting() async {
        let started = Date()
        let task = Task {
            try await withTimeout(30) { await Self.stubbornWork(seconds: 3) }
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(Date().timeIntervalSince(started) < 1.5)
    }
}
