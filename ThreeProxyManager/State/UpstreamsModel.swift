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

    /// Ask a third party where each proxy sits. Off by default — see `GeoLookup`.
    var looksUpLocation = false

    private var tasks: [UUID: Task<Void, Never>] = [:]

    func health(for parent: ParentProxy) -> UpstreamHealth {
        health[parent.id] ?? UpstreamHealth()
    }

    func check(_ parent: ParentProxy) {
        tasks[parent.id]?.cancel()
        health[parent.id] = UpstreamHealth(state: .checking,
                                           location: health[parent.id]?.location,
                                           address: health[parent.id]?.address)
        let wantsLocation = looksUpLocation
        tasks[parent.id] = Task { [weak self] in
            var result = await UpstreamProbe.check(parent)
            if wantsLocation, let found = await GeoLookup.look(up: parent.host) {
                result.location = found.place.summary
                result.address = found.address
            } else {
                result.location = self?.health[parent.id]?.location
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

    private func rank(_ item: UpstreamHealth) -> Int {
        switch item.state {
        case .alive(let ms): ms
        case .checking: 1_000_000
        case .unknown: 2_000_000
        case .failed: 3_000_000
        }
    }
}
