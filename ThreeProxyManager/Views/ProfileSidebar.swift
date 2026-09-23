import AppKit
import SwiftUI

/// One row of the sidebar: a profile, or a section of the selected profile.
///
/// Both live in one `List` so a single selection drives the whole sidebar — two stacked
/// lists would each want to be greedy and fight over the height.
enum SidebarItem: Hashable {
    case profile(UUID)
    case section(AppState.Tab)
}

/// Profiles on top, the selected profile's sections below.
struct ProfileSidebar: View {
    @Bindable var state: AppState
    @State private var profileToDelete: ProxyProfile?

    /// Maps the two independent selections in `AppState` onto the one the `List` drives.
    private var selection: Binding<SidebarItem?> {
        Binding(
            get: { state.selectedProfileID.map { .profile($0) } },
            set: { item in
                switch item {
                case .profile(let id): state.selectedProfileID = id
                case .section(let tab): state.selectedTab = tab
                case nil: break
                }
            }
        )
    }

    var body: some View {
        List(selection: selection) {
            Section("Разделы") {
                ForEach(AppState.Tab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbolName)
                        .foregroundStyle(state.selectedTab == tab ? Color.accentColor : .primary)
                        .fontWeight(state.selectedTab == tab ? .semibold : .regular)
                        .tag(SidebarItem.section(tab))
                }
            }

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
                    .tag(SidebarItem.profile(profile.id))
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
