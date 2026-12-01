import SwiftUI

/// The upstream SOCKS proxies the local proxy chains through: what there is, whether it
/// answers, and where it sits.
struct UpstreamsView: View {
    @Binding var profile: ProxyProfile
    @Bindable var state: AppState
    /// Bindable separately: `state.upstreams` is a `let`, so a toggle cannot bind through it.
    @Bindable var upstreams: UpstreamsModel

    @State private var showingAdd = false
    @State private var showingDiagnostics = false

    private var serviceIndex: Int? {
        guard let id = state.upstreamTargetService?.id else { return nil }
        return profile.services.firstIndex { $0.id == id }
    }

    private var parents: [ParentProxy] {
        serviceIndex.map { profile.services[$0].parents } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // In normal mode this tab is the whole setup: the local listener has no tab of
            // its own, so its essentials sit above the upstreams that serve it.
            if !state.preferences.isExpertMode, let index = serviceIndex {
                VStack(alignment: .leading, spacing: 6) {
                    LocalProxyCard(profile: $profile, serviceIndex: index,
                                   isExpanded: $state.preferences.showsLocalProxyCard)
                    if profile.services.count > 1 {
                        extraServicesWarning(keeping: index)
                    }
                }
                .padding(12)
                Divider()
            }
            toolbar
            Divider()
            // Переключение апстрима — правка профиля, а не команда демону. Без этой полосы
            // выбор нового прокси выглядел как уже подействовавший, и разница обнаруживалась
            // только по тому, что ничего не изменилось.
            if state.isConfigStale {
                applyStrip
                Divider()
            }
            if parents.isEmpty {
                EmptyStateView(title: "Апстримов нет",
                               systemImage: "point.3.connected.trianglepath.dotted",
                               message: "Пока не добавлен ни один SOCKS, наружу не выходит ничего: конфиг содержит только deny *.")
            } else {
                table
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $showingAdd) {
            AddUpstreamView(state: state)
        }
        .sheet(isPresented: $showingDiagnostics) {
            DiagnosticsView(state: state)
        }
    }

    /// A profile carrying more than one service is the shape that silently breaks the
    /// browser: the upstream lands on one of them and every other renders as `deny *`.
    /// Normal mode hides the service list, so the way out has to be offered right here.
    private func extraServicesWarning(keeping index: Int) -> some View {
        let kept = profile.services[index].displayName
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("В профиле \(profile.services.count) сервиса. Апстримы и браузер работают только с «\(kept)» — остальные всё запрещают, потому что апстрима у них нет.")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Оставить только «\(kept)»") {
                    profile.keepOnlyService(at: index)
                    state.selectedServiceID = profile.services.first?.id
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showingAdd = true
                } label: {
                    Label("Добавить", systemImage: "plus")
                }
                Button {
                    upstreams.checkAll(parents)
                } label: {
                    Label("Проверить все", systemImage: "bolt.horizontal")
                }
                .disabled(parents.isEmpty)
                Button {
                    removeDead()
                } label: {
                    Label("Удалить мёртвые", systemImage: "trash")
                }
                .disabled(deadIdentifiers.isEmpty)
                Button {
                    showingDiagnostics = true
                } label: {
                    Label("Диагностика", systemImage: "stethoscope")
                }
                .help("Проверить всю цепочку и сказать, на каком звене она рвётся")
                Spacer()
                if upstreams.isCheckingAll {
                    let progress = upstreams.batchProgress
                    ProgressView().controlSize(.small)
                    Text("Проверено \(progress.done) из \(progress.total)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("Каждый апстрим проверяется не дольше \(Int(UpstreamsModel.budget)) с")
                    Button("Стоп") {
                        upstreams.stopAll()
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Toggle("Проверять пригодность для браузера", isOn: $upstreams.checksBrowser)
                .controlSize(.small)
            Text("Страна, регион и провайдер приходят от стороннего сервиса ipinfo.io и считаются по выходному адресу — тому, который видит сайт, а не по адресу самого прокси: у цепочек они расходятся. «Датацентр» — догадка по названию сети в ASN, точный ответ дают только платные базы.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Браузерная проверка открывает через прокси соединение к example.com и шлёт TLS-рукопожатие того размера, что шлёт Chrome. Именно на нём ломаются прокси, которые SOCKS-проверку проходят идеально.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let service = state.upstreamTargetService {
                Text("Апстримы принадлежат сервису «\(service.displayName)» — именно он ходит через них наружу.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let warning = localResolutionWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !parents.isEmpty {
                Text(switchHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    /// Shown only while the written config differs from the profile — the moment the user
    /// has to act on, and nowhere else.
    private var applyStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
            Text("3proxy работает со старым апстримом — изменения ещё не применены.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Применить") {
                Task { await state.applyAndRestart() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!state.canStart)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
    }

    /// A table rather than a list: picking an upstream means comparing latency, country and
    /// whether a browser survives it — columns line those up, stacked rows do not.
    private var table: some View {
        Table(upstreams.sorted(parents)) {
            TableColumn("") { parent in
                Image(systemName: isActive(parent) ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isActive(parent) ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .help(isActive(parent) ? "Активный — трафик идёт через него" : "Сделать активным")
                    .contentShape(Rectangle())
                    .onTapGesture { setActive(parent) }
            }
            .width(24)

            TableColumn("Адрес") { parent in
                HStack(spacing: 6) {
                    Circle()
                        .fill(color(for: upstreams.health(for: parent)))
                        .frame(width: 8, height: 8)
                    Text("\(parent.host):\(parent.port)")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .width(min: 150, ideal: 190)

            TableColumn("Выходной IP") { parent in
                let item = upstreams.health(for: parent)
                Text(item.exitAddress ?? "—")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(item.exitAddress == nil ? .secondary : .primary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .help(item.exitAddress == nil
                          ? "Узнаётся вместе с браузерной проверкой"
                          : "Этот адрес видит сайт — у цепочек он не совпадает с адресом прокси")
            }
            .width(min: 110, ideal: 130)

            TableColumn("Пинг") { parent in
                let item = upstreams.health(for: parent)
                if item.isBusy {
                    CheckProgress(item: item)
                } else if case .alive(let ms) = item.state {
                    Text("\(ms) мс").monospacedDigit()
                } else {
                    Text(item.summary)
                        .foregroundStyle(color(for: item))
                        .lineLimit(1)
                        .help(item.summary)
                }
            }
            .width(min: 60, ideal: 100)

            TableColumn("Браузер") { parent in
                browserCell(upstreams.health(for: parent))
            }
            .width(min: 90, ideal: 110)

            TableColumn("Страна") { parent in
                Text(upstreams.health(for: parent).place?.summary ?? "—")
                    .foregroundStyle(upstreams.health(for: parent).place == nil ? .secondary : .primary)
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 120)

            TableColumn("Регион") { parent in
                Text(upstreams.health(for: parent).place?.region ?? "—")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 110)

            TableColumn("Провайдер") { parent in
                let place = upstreams.health(for: parent).place
                VStack(alignment: .leading, spacing: 1) {
                    Text(place?.providerName ?? "—")
                        .lineLimit(1)
                    if let place, place.hosting != .unknown {
                        Text(place.hosting.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .help(place?.organisation ?? "")
            }
            .width(min: 110, ideal: 150)

            TableColumn("Тип") { parent in
                Menu {
                    kindButtons(for: [parent.id])
                } label: {
                    Text(parent.kind.displayName)
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Сменить тип апстрима")
            }
            .width(min: 70, ideal: 80)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: ParentProxy.ID.self) { ids in
            Button("Сделать активным") {
                if let id = ids.first, let parent = parents.first(where: { $0.id == id }) {
                    setActive(parent)
                }
            }
            .disabled(ids.count != 1)
            Button("Проверить") {
                for parent in parents where ids.contains(parent.id) { upstreams.check(parent) }
            }
            Menu("Тип") {
                kindButtons(for: ids)
            }
            .disabled(ids.isEmpty)
            Button("Удалить", role: .destructive) {
                for parent in parents where ids.contains(parent.id) { remove(parent) }
            }
        } primaryAction: { ids in
            if let id = ids.first, let parent = parents.first(where: { $0.id == id }) {
                setActive(parent)
            }
        }
    }

    @ViewBuilder
    private func kindButtons(for ids: Set<ParentProxy.ID>) -> some View {
        let current = Set(parents.filter { ids.contains($0.id) }.map(\.kind))
        ForEach(ParentProxy.Kind.allCases) { kind in
            Button {
                setKind(kind, for: ids)
            } label: {
                if current == [kind] {
                    Label(kind.displayName, systemImage: "checkmark")
                } else {
                    Text(kind.displayName)
                }
            }
        }
    }

    /// Обычная правка профиля: как и переключение активного, вступает в силу по «Применить».
    private func setKind(_ kind: ParentProxy.Kind, for ids: Set<ParentProxy.ID>) {
        guard let index = serviceIndex else { return }
        let changed = profile.services[index].setParentKind(kind, for: ids)
        for id in changed {
            upstreams.forget(id)
            if let parent = profile.services[index].parents.first(where: { $0.id == id }) {
                upstreams.check(parent)
            }
        }
    }

    /// Имена без «+» резолвит эта машина: запрос уходит мимо туннеля, а заглушка DNS
    /// выключается — без неё 3proxy соединяться было бы не с чем.
    private var localResolutionWarning: String? {
        let local = parents.filter { !$0.kind.resolvesRemotely }
        guard !local.isEmpty else { return nil }
        let kinds = Set(local.map(\.kind.displayName)).sorted().joined(separator: ", ")
        return "Тип \(kinds) резолвит имена на этой машине — DNS-запросы уходят мимо апстрима. Чтобы имена резолвил прокси, выберите тип с «+» (socks5+)."
    }

    /// The verdict that costs the most to discover by hand — an upstream that answers the
    /// SOCKS handshake and still hangs every HTTPS page.
    @ViewBuilder
    private func browserCell(_ item: UpstreamHealth) -> some View {
        switch item.browserReach {
        case .notChecked:
            Text("—").foregroundStyle(.secondary)
        case .ok:
            Label("годен", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.green)
                .font(.caption)
        case .dropsLargeHandshake:
            Label("рвёт TLS", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.orange)
                .font(.caption)
                .help(item.warning ?? "")
        case .testHostUnreachable:
            Label("неясно", systemImage: "questionmark.circle")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
                .font(.caption)
                .help(item.warning ?? "")
        }
    }

    private func color(for item: UpstreamHealth) -> Color {
        switch item.state {
        case .alive: .green
        case .checking: .orange
        case .unknown: .secondary
        case .failed: .red
        }
    }

    private var deadIdentifiers: [UUID] {
        parents.filter {
            if case .failed = upstreams.health(for: $0).state { return true }
            return false
        }.map(\.id)
    }

    private func isActive(_ parent: ParentProxy) -> Bool {
        guard let index = serviceIndex else { return false }
        return profile.services[index].isActiveParent(parent)
    }

    /// Switching is an ordinary profile edit, so it obeys «Применять изменения сразу» like
    /// every other one — no separate confirmation of its own.
    private func setActive(_ parent: ParentProxy) {
        guard let index = serviceIndex, profile.services[index].activeParentID != parent.id else { return }
        profile.services[index].activeParentID = parent.id
    }

    private var switchHint: String {
        state.preferences.applyAutomatically
            ? "Наружу идёт только отмеченный апстрим, остальные лежат про запас. Переключение сразу переписывает конфиг и перезапускает 3proxy — открытые соединения при этом обрываются."
            : "Наружу идёт только отмеченный апстрим, остальные лежат про запас. Переключение вступит в силу после «Применить»."
    }

    private func remove(_ parent: ParentProxy) {
        guard let index = serviceIndex else { return }
        profile.services[index].parents.removeAll { $0.id == parent.id }
        dropActiveIfGone(index)
        upstreams.forget(parent.id)
    }

    private func removeDead() {
        guard let index = serviceIndex else { return }
        let dead = Set(deadIdentifiers)
        profile.services[index].parents.removeAll { dead.contains($0.id) }
        dropActiveIfGone(index)
        for id in dead { upstreams.forget(id) }
    }

    /// A dangling id would fall back to the first upstream anyway; clearing it keeps
    /// profiles.json from carrying a reference to something that no longer exists.
    private func dropActiveIfGone(_ index: Int) {
        let service = profile.services[index]
        guard let id = service.activeParentID, !service.parents.contains(where: { $0.id == id })
        else { return }
        profile.services[index].activeParentID = service.parents.first?.id
    }
}

/// A running check: which stage it is on and for how long, so a slow upstream is visibly
/// waiting on something rather than frozen.
private struct CheckProgress: View {
    let item: UpstreamHealth

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("\(stage) \(seconds(at: context.date)) с")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help("Идёт проверка: \(stage). Не дольше \(Int(UpstreamsModel.budget)) с на апстрим.")
    }

    private var stage: String { item.stage?.displayName ?? "проверка" }

    private func seconds(at date: Date) -> Int {
        guard let started = item.startedAt else { return 0 }
        return max(0, Int(date.timeIntervalSince(started)))
    }
}
