import AppKit
import SwiftUI

/// Profile list with the status of the running one.
struct ProfileSidebar: View {
    @Bindable var state: AppState
    @State private var profileToDelete: ProxyProfile?

    var body: some View {
        List(selection: $state.selectedProfileID) {
            Section("Профили") {
                ForEach(state.profiles) { profile in
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox")
                            .foregroundStyle(profile.id == state.selectedProfileID ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(profile.name)
                                .lineLimit(1)
                            Text("\(profile.enabledServices.count) сервис(ов)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 2)
                        if profile.id == state.selectedProfileID {
                            StatusIndicator(status: state.controller.status, showsLabel: false)
                        }
                    }
                    .tag(profile.id)
                    .contextMenu {
                        Button("Дублировать") {
                            state.selectedProfileID = profile.id
                            state.duplicateSelectedProfile()
                        }
                        Button("Показать конфиг в Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([state.paths.configFile(for: profile)])
                        }
                        Divider()
                        Button("Удалить", role: .destructive) { profileToDelete = profile }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 4) {
                    Button {
                        state.addProfile()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("Новый профиль")
                    Button {
                        guard let profile = state.selectedProfile else { return }
                        profileToDelete = profile
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(state.selectedProfile == nil || state.profiles.count <= 1)
                    .help("Удалить профиль")
                    Button {
                        importConfig()
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .help("Импортировать существующий 3proxy.cfg")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(.bar)
        }
        .onChange(of: state.selectedProfileID) { _, _ in
            state.selectedServiceID = state.selectedProfile?.services.first?.id
            state.persistNow()
            Task { await state.refreshStatus() }
        }
        .confirmationDialog(
            "Удалить профиль «\(profileToDelete?.name ?? "")»?",
            isPresented: Binding(get: { profileToDelete != nil }, set: { if !$0 { profileToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let profile = profileToDelete { state.deleteProfile(profile) }
                profileToDelete = nil
            }
            Button("Отмена", role: .cancel) { profileToDelete = nil }
        } message: {
            Text("LaunchAgent профиля будет снят с загрузки, а сгенерированный конфиг удалён.")
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Выберите 3proxy.cfg"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.importConfig(from: url)
    }
}
