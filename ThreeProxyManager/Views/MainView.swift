import SwiftUI

/// The app's main window: profiles on the left, the editor for the selected profile on
/// the right, daemon controls in the toolbar.
struct MainView: View {
    @Bindable var state: AppState
    @State private var showingInstaller = false
    @State private var showingAddUpstream = false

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
        .sheet(isPresented: $showingInstaller) {
            InstallerView(model: state.installer)
        }
        .sheet(isPresented: $showingAddUpstream) {
            AddUpstreamView(state: state)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let index = state.profiles.firstIndex(where: { $0.id == state.selectedProfileID }) {
            VStack(spacing: 0) {
                if state.needsBinary {
                    missingBinaryBanner
                }
                if let notice = state.notice {
                    NoticeBanner(notice: notice) { state.notice = nil }
                }
                content(profileIndex: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .onChange(of: state.profiles) { _, _ in state.markProfilesChanged() }
        } else {
            ContentUnavailableView("Профиль не выбран", systemImage: "shippingbox",
                                   description: Text("Создайте профиль или выберите существующий."))
        }
    }

    /// Nothing in the app works without the daemon, so this sits above everything else until
    /// a binary exists — and offers the one action that fixes it.
    private var missingBinaryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("3proxy не найден")
                    .font(.callout.weight(.medium))
                Text("Без него профиль можно редактировать, но не запускать.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Установить…") { showingInstaller = true }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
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
        // The tab switcher lives in the toolbar, not in the content: laid out inside the detail
        // pane it lost its height to whatever tab was showing and disappeared entirely.
        ToolbarItem(placement: .principal) {
            Picker("", selection: $state.selectedTab) {
                ForEach(AppState.Tab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbolName).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(state.selectedProfile == nil)
        }

        ToolbarItemGroup(placement: .navigation) {
            Button {
                showingAddUpstream = true
            } label: {
                Label("Добавить SOCKS5", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .labelStyle(.titleAndIcon)
            .disabled(state.upstreamTargetService == nil)
            .help("Вставить строку user:pass@ip:port и добавить апстрим")

            Button {
                Task { await state.launchBrowser() }
            } label: {
                Label("Brave", systemImage: "network.badge.shield.half.filled")
            }
            .labelStyle(.titleAndIcon)
            .disabled(state.braveLaunchTarget == nil)
            .help(state.braveHelp)
        }

        ToolbarItemGroup {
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
