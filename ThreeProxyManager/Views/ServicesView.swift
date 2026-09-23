import SwiftUI

/// Master/detail over the services of one profile.
struct ServicesView: View {
    @Binding var profile: ProxyProfile
    @Bindable var state: AppState

    var body: some View {
        HSplitView {
            serviceList
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
            detail
                .frame(minWidth: 380)
        }
    }

    @ViewBuilder
    private var serviceList: some View {
        VStack(spacing: 0) {
            if profile.services.isEmpty {
                EmptyStateView(title: "Нет сервисов", systemImage: "server.rack",
                               message: "Добавьте HTTP-прокси или SOCKS5.")
            } else {
                serviceRows
            }
            serviceListToolbar
        }
    }

    private var serviceRows: some View {
        List(selection: $state.selectedServiceID) {
            ForEach($profile.services) { $service in
                ServiceRow(service: $service, isListening: isListening(service))
                    .tag(service.id)
                    .contextMenu {
                        Button("Дублировать") { state.duplicateService(service) }
                        Button("Удалить", role: .destructive) { state.deleteService(service) }
                    }
            }
            .onMove { source, destination in
                profile.services.move(fromOffsets: source, toOffset: destination)
            }
        }
    }

    private var serviceListToolbar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 4) {
                Menu {
                    ForEach(ServiceKind.allCases) { kind in
                        Button {
                            state.addService(kind: kind)
                        } label: {
                            Label(kind.displayName, systemImage: kind.symbolName)
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Добавить сервис")

                Button {
                    guard let service = state.selectedService else { return }
                    state.deleteService(service)
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(.borderless)
                .disabled(state.selectedService == nil)
                .help("Удалить выбранный сервис")
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let index = profile.services.firstIndex(where: { $0.id == state.selectedServiceID }) {
            ServiceEditorView(
                service: $profile.services[index],
                knownUsers: profile.enabledUsers.map(\.username),
                issues: state.issues.filter { $0.serviceID == profile.services[index].id }
            )
        } else {
            EmptyStateView(title: "Сервис не выбран", systemImage: "hand.point.left",
                           message: "Выберите сервис слева, чтобы изменить его настройки.")
        }
    }

    private func isListening(_ service: ProxyService) -> Bool {
        state.controller.status.isRunning && state.controller.status.listeningPorts.contains(service.port)
    }
}

private struct ServiceRow: View {
    @Binding var service: ProxyService
    var isListening: Bool

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $service.isEnabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .help("Включить сервис в конфиг")
            Image(systemName: service.kind.symbolName)
                .foregroundStyle(service.isEnabled ? Color.accentColor : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.displayName)
                    .lineLimit(1)
                Text(service.listenDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
            if isListening {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.green)
                    .help("Порт отвечает на подключения")
            }
        }
        .opacity(service.isEnabled ? 1 : 0.55)
    }
}
