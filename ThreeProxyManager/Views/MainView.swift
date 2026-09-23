import SwiftUI

/// The app's main window: profiles on the left, the editor for the selected profile on
/// the right, daemon controls in the toolbar.
struct MainView: View {
    @Bindable var state: AppState

    var body: some View {
        NavigationSplitView {
            ProfileSidebar(state: state)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            detail
        }
        .navigationTitle(state.selectedProfile?.name ?? "3proxy Manager")
        .navigationSubtitle(state.controller.status.summary)
        .toolbar { toolbarContent }
        .task {
            state.startPolling()
        }
        .onDisappear { state.stopPolling() }
    }

    @ViewBuilder
    private var detail: some View {
        if let index = state.profiles.firstIndex(where: { $0.id == state.selectedProfileID }) {
            VStack(spacing: 0) {
                if let notice = state.notice {
                    NoticeBanner(notice: notice) { state.notice = nil }
                }
                Picker("", selection: $state.selectedTab) {
                    ForEach(AppState.Tab.allCases) { tab in
                        Label(tab.title, systemImage: tab.symbolName).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                content(profileIndex: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: state.profiles) { _, _ in state.markProfilesChanged() }
        } else {
            ContentUnavailableView("Профиль не выбран", systemImage: "shippingbox",
                                   description: Text("Создайте профиль или выберите существующий."))
        }
    }

    @ViewBuilder
    private func content(profileIndex index: Int) -> some View {
        let profile = $state.profiles[index]
        switch state.selectedTab {
        case .services:
            ServicesView(profile: profile, state: state)
        case .users:
            UsersView(profile: profile)
        case .access:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Эти правила добавляются в каждый сервис профиля. 3proxy сбрасывает список ACL директивой flush между блоками, поэтому приложение повторяет их в каждом блоке конфига.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    RuleListEditor(rules: profile.globalRules,
                                   knownUsers: state.selectedProfile?.enabledUsers.map(\.username) ?? [],
                                   footnote: "Выберите правило, чтобы изменить его поля.")
                }
                .padding(16)
            }
        case .global:
            GlobalSettingsView(profile: profile, paths: state.paths)
        case .config:
            ConfigPreviewView(state: state)
        case .log:
            LogView(state: state)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Режим запуска", selection: $state.runMode) {
                ForEach(RunMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .frame(width: 210)
            .help(state.runMode.explanation)

            Button {
                Task { await state.applyAndRestart() }
            } label: {
                Label("Применить", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!state.canStart)
            .help("Записать конфиг и перезапустить 3proxy")

            Button {
                Task { await state.toggleRunning() }
            } label: {
                if state.controller.status.isRunning {
                    Label("Остановить", systemImage: "stop.fill")
                } else {
                    Label("Запустить", systemImage: "play.fill")
                }
            }
            .disabled(!state.canStart && !state.controller.status.isRunning)

            StatusIndicator(status: state.controller.status)
        }
    }
}
