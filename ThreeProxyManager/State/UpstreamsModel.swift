import Foundation
import Observation

/// Health and location of the upstream proxies, kept next to — not inside — the profile.
///
/// None of this is persisted: a latency from last week is worse than no number at all, and a
/// location is cheap to fetch again.
@MainActor
@Observable
final class UpstreamsModel {
    private(set) var health: [UUID: UpstreamHealth] = [:]

    /// Hard limit for one upstream, every stage included. Past it the row gets a verdict
    /// from whatever finished — a check that may spin for minutes reads as a frozen app.
    nonisolated static let budget: TimeInterval = 15

    /// Also check that a browser can get through. On by default: an upstream that completes
    /// the SOCKS5 handshake and still breaks every HTTPS page is the failure this app is
    /// worst at explaining, and the only one the user cannot diagnose from the UI.
    var checksBrowser = true

    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Upstreams of the last "check all", for the "3 из 10" counter.
    private var batch: [UUID] = []

    var isCheckingAll: Bool {
        batch.contains { health[$0]?.isBusy == true }
    }

    /// How far the last "check all" got.
    var batchProgress: (done: Int, total: Int) {
        (batch.filter { health[$0]?.isBusy != true }.count, batch.count)
    }

    func health(for parent: ParentProxy) -> UpstreamHealth {
        health[parent.id] ?? UpstreamHealth()
    }

    func check(_ parent: ParentProxy) {
        let id = parent.id
        tasks[id]?.cancel()
        guard parent.kind.isCheckable else {
            tasks[id] = nil
            health[id] = UpstreamHealth(uncheckableReason: "проверка только для SOCKS5")
            return
        }
        let previous = health[id]
        let started = Date()
        health[id] = UpstreamHealth(state: .checking,
                                    exitAddress: previous?.exitAddress,
                                    place: previous?.place,
                                    address: previous?.address,
                                    stage: .socks,
                                    startedAt: started)
        let wantsBrowserCheck = checksBrowser
        let deadline = started.addingTimeInterval(Self.budget)
        tasks[id] = Task { [weak self] in
            var result = await UpstreamProbe.check(parent, timeout: 5)
            if case .alive = result.state, wantsBrowserCheck {
                guard !Task.isCancelled else { return }
                self?.health[id]?.stage = .browser
                // Independent questions to the same proxy — asked at once, so the slower of
                // the two sets the pace rather than their sum.
                async let reach = Self.browserReach(parent, until: deadline)
                async let exit = UpstreamProbe.exitAddress(
                    parent, timeout: min(8, max(deadline.timeIntervalSinceNow, 0)))
                result.browserReach = await reach
                result.exitAddress = await exit
            }

            guard !Task.isCancelled else { return }
            self?.health[id]?.stage = .location
            // Смотрим на выходной адрес, когда он известен: страна прокси и страна, из
            // которой сайт видит запрос, у цепочек расходятся, а интересна вторая.
            let target = result.exitAddress ?? parent.host
            let remaining = deadline.timeIntervalSinceNow
            let found = remaining > 0.5
                ? try? await withTimeout(remaining) { await GeoLookup.look(up: target) }
                : nil
            if let found {
                result.place = found.place
                result.address = found.address
            } else {
                result.place = previous?.place
                result.address = previous?.address
            }
            guard !Task.isCancelled else { return }
            self?.health[id] = result
            self?.tasks[id] = nil
        }
    }

    /// The browser check, cut off at the upstream's deadline. Running out of time says
    /// nothing about the proxy itself, so it is "unclear", not "broken".
    private nonisolated static func browserReach(_ parent: ParentProxy,
                                                 until deadline: Date) async -> UpstreamHealth.BrowserReach {
        do {
            return try await withTimeout(deadline.timeIntervalSinceNow) {
                await UpstreamProbe.browserReach(parent, timeout: 5)
            }
        } catch {
            return .testHostUnreachable("не уложилась в \(Int(budget)) с")
        }
    }

    func checkAll(_ parents: [ParentProxy]) {
        guard !parents.isEmpty else { return }
        batch = parents.map(\.id)
        for parent in parents {
            check(parent)
        }
    }

    /// Abandons every running check. What was known before the check is not coming back,
    /// so the rows say "не проверялся" rather than pretend.
    func stopAll() {
        for (id, task) in tasks {
            task.cancel()
            guard health[id]?.isBusy == true else { continue }
            health[id]?.state = .unknown
            health[id]?.stage = nil
            health[id]?.startedAt = nil
        }
        tasks = [:]
    }

    /// Seeds a result without running a probe — used by the sorting test.
    func setHealthForTesting(_ id: UUID, _ value: UpstreamHealth) {
        health[id] = value
    }

    func forget(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        health[id] = nil
        batch.removeAll { $0 == id }
    }

    /// Fastest first, unchecked and dead ones last — the order you want when picking one.
    func sorted(_ parents: [ParentProxy]) -> [ParentProxy] {
        parents.sorted { left, right in
            rank(health(for: left)) < rank(health(for: right))
        }
    }

    /// Живой, но негодный для браузера уезжает ниже любого рабочего: по скорости он может
    /// быть лучшим в списке, а пользы от него нет.
    private func rank(_ item: UpstreamHealth) -> Int {
        switch item.state {
        case .alive(let ms): item.isBrowserBroken ? 2_500_000 + ms : ms
        case .checking: 1_000_000
        case .unknown: 2_000_000
        case .failed: 3_000_000
        }
    }
}
