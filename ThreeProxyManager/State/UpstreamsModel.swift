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
    private(set) var isCheckingAll = false

    /// Also check that a browser can get through. On by default: an upstream that completes
    /// the SOCKS5 handshake and still breaks every HTTPS page is the failure this app is
    /// worst at explaining, and the only one the user cannot diagnose from the UI.
    var checksBrowser = true

    private var tasks: [UUID: Task<Void, Never>] = [:]

    func health(for parent: ParentProxy) -> UpstreamHealth {
        health[parent.id] ?? UpstreamHealth()
    }

    func check(_ parent: ParentProxy) {
        tasks[parent.id]?.cancel()
        health[parent.id] = UpstreamHealth(state: .checking,
                                           exitAddress: health[parent.id]?.exitAddress,
                                           place: health[parent.id]?.place,
                                           address: health[parent.id]?.address)
        let wantsBrowserCheck = checksBrowser
        tasks[parent.id] = Task { [weak self] in
            var result = await UpstreamProbe.check(parent, checksBrowser: wantsBrowserCheck)
            // Смотрим на выходной адрес, когда он известен: страна прокси и страна, из
            // которой сайт видит запрос, у цепочек расходятся, а интересна вторая.
            let target = result.exitAddress ?? parent.host
            if let found = await GeoLookup.look(up: target) {
                result.place = found.place
                result.address = found.address
            } else {
                result.place = self?.health[parent.id]?.place
                result.address = self?.health[parent.id]?.address
            }
            guard !Task.isCancelled else { return }
            self?.health[parent.id] = result
            self?.tasks[parent.id] = nil
        }
    }

    func checkAll(_ parents: [ParentProxy]) {
        guard !parents.isEmpty else { return }
        isCheckingAll = true
        for parent in parents {
            check(parent)
        }
        Task { [weak self] in
            // The per-upstream tasks report themselves; this only drives the spinner.
            while let self, self.tasks.values.contains(where: { !$0.isCancelled }), !self.tasks.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
            }
            self?.isCheckingAll = false
        }
    }

    /// Seeds a result without running a probe — used by the sorting test.
    func setHealthForTesting(_ id: UUID, _ value: UpstreamHealth) {
        health[id] = value
    }

    func forget(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        health[id] = nil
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
