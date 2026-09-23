import SwiftUI

/// The upstream SOCKS proxies the local proxy chains through: what there is, whether it
/// answers, and where it sits.
struct UpstreamsView: View {
    @Binding var profile: ProxyProfile
    @Bindable var state: AppState
    /// Bindable separately: `state.upstreams` is a `let`, so a toggle cannot bind through it.
    @Bindable var upstreams: UpstreamsModel

    @State private var showingAdd = false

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
                    LocalProxyCard(profile: $profile, serviceIndex: index)
                    if profile.services.count > 1 {
                        extraServicesWarning(keeping: index)
                    }
                }
                .padding(12)
                Divider()
            }
            toolbar
            Divider()
            if parents.isEmpty {
                EmptyStateView(title: "Апстримов нет",
                               systemImage: "point.3.connected.trianglepath.dotted",
                               message: "Пока не добавлен ни один SOCKS, наружу не выходит ничего: конфиг содержит только deny *.")
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $showingAdd) {
            AddUpstreamView(state: state)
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
                Spacer()
                if upstreams.isCheckingAll {
                    ProgressView().controlSize(.small)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Toggle("Определять страну по IP", isOn: $upstreams.looksUpLocation)
                .controlSize(.small)
            Text("Адреса прокси при этом уходят на сторонний сервис ipinfo.io. Проверка живости работает и без этого — она идёт напрямую к самому прокси.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let service = state.upstreamTargetService {
                Text("Апстримы принадлежат сервису «\(service.displayName)» — именно он ходит через них наружу.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(upstreams.sorted(parents)) { parent in
                    row(parent)
                    Divider()
                }
            }
        }
    }

    private func row(_ parent: ParentProxy) -> some View {
        let item = upstreams.health(for: parent)
        let active = isActive(parent)
        return HStack(spacing: 10) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .imageScale(.large)
                .foregroundStyle(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                .help(active ? "Активный апстрим — трафик идёт через него" : "Сделать активным")

            Circle()
                .fill(color(for: item))
                .frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(.black.opacity(0.15)))

            VStack(alignment: .leading, spacing: 2) {
                Text("\(parent.host):\(parent.port)")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(parent.kind.displayName)
                    if !parent.username.trimmed.isEmpty {
                        Text("логин \(parent.username)")
                    }
                    if let location = item.location {
                        Label(location, systemImage: "mappin.and.ellipse")
                    }
                    if let address = item.address, address != parent.host {
                        Text(address)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if item.isBusy {
                ProgressView().controlSize(.small)
            } else {
                Text(item.summary)
                    .font(.caption)
                    .foregroundStyle(color(for: item))
                    .lineLimit(2)
                    .frame(maxWidth: 220, alignment: .trailing)
            }

            Button {
                upstreams.check(parent)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Проверить этот апстрим")

            Button {
                remove(parent)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Удалить")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(active ? Color.accentColor.opacity(0.12) : .clear)
        // The two buttons above still get the tap first, so this only fires on the row itself.
        .contentShape(Rectangle())
        .onTapGesture { setActive(parent) }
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
