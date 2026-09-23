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
            toolbar
            Divider()
            if parents.isEmpty {
                EmptyStateView(title: "Апстримов нет",
                               systemImage: "point.3.connected.trianglepath.dotted",
                               message: "Пока не добавлен ни один SOCKS, трафик наружу идёт напрямую.")
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $showingAdd) {
            AddUpstreamView(state: state)
        }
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
        return HStack(spacing: 10) {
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

    private func remove(_ parent: ParentProxy) {
        guard let index = serviceIndex else { return }
        profile.services[index].parents.removeAll { $0.id == parent.id }
        upstreams.forget(parent.id)
    }

    private func removeDead() {
        guard let index = serviceIndex else { return }
        let dead = Set(deadIdentifiers)
        profile.services[index].parents.removeAll { dead.contains($0.id) }
        for id in dead { upstreams.forget(id) }
    }
}
