import SwiftUI

/// The app's main window: profiles on the left, the editor for the selected profile on
/// the right, daemon controls in the toolbar.
struct MainView: View {
    @Bindable var state: AppState
    @State private var showingInstaller = false
    @State private var showingAddUpstream = false

    var body: some View {
        // Сайдбар не прячется: скрывать единственную навигацию нечем и незачем.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            ProfileSidebar(state: state)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            detail
                .frame(minWidth: 620, minHeight: 480)
        }
        .toolbar(removing: .sidebarToggle)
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
                // На вкладке апстримов баннер рисует она сама, прямо над таблицей: там
                // правка и делается, там же должно быть и последствие.
                if state.isConfigStale, state.selectedTab != .upstreams {
                    staleConfigBanner
                }
                if let notice = state.notice {
                    NoticeBanner(notice: notice) { state.notice = nil }
                }
                content(profileIndex: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .onChange(of: state.profiles) { _, _ in state.markProfilesChanged() }
            // Настройки правятся не только из окна настроек: сворачивание карточки живёт
            // здесь, и без этого оно не переживало бы перезапуск.
            .onChange(of: state.preferences) { _, _ in state.persistNow() }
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

    /// The daemon reads its config once, at startup. Every edit until «Применить» changes
    /// only what the app shows — which looks exactly like a change that took effect and is
    /// the single most expensive misunderstanding this app can produce.
    private var staleConfigBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("3proxy работает со старыми настройками")
                    .font(.callout.weight(.medium))
                Text("Изменения записаны в профиль, но демон их ещё не читал.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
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

    @ViewBuilder
    private func content(profileIndex index: Int) -> some View {
        let profile = $state.profiles[index]
        switch state.selectedTab {
        case .upstreams:
            UpstreamsView(profile: profile, state: state, upstreams: state.upstreams)
        case .services:
            ServicesView(profile: profile, state: state)
        case .access:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AccessRulesHelp()
                    Text("Эти правила добавляются в каждый сервис. 3proxy сбрасывает список ACL директивой flush между блоками, поэтому приложение повторяет их в каждом блоке конфига.")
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
        ToolbarItemGroup(placement: .navigation) {
            Button {
                showingAddUpstream = true
            } label: {
                Label("Добавить SOCKS5", systemImage: "plus.circle.fill")
            }
            // Намеренно не prominent: единственная выделенная кнопка в окне — пуск.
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

        // Управление демоном — по центру. У правого края «Запустить» стояло вплотную к
        // индикатору состояния, и кнопка с индикатором сливались в одно пятно.
        ToolbarItem(placement: .principal) {
            // Разделитель и широкий зазор намеренно: «Применить» перезапускает демон и
            // обрывает открытые соединения, так что промахнуться мимо «Остановить» в неё
            // не должно быть легко.
            HStack(spacing: 14) {
                Button {
                    Task { await state.toggleRunning() }
                } label: {
                    if state.controller.status.isRunning {
                        Label("Остановить", systemImage: "stop.fill")
                    } else {
                        Label("Запустить", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .labelStyle(.titleAndIcon)
                .controlSize(.large)
                // Зелёная — нажатие запустит, красная — остановит. Цвет про последствие,
                // а не про текущее состояние.
                .tint(state.controller.status.isRunning ? .red : .green)
                .disabled(!state.canStart && !state.controller.status.isRunning)
                .help(state.controller.status.isRunning ? "Остановить 3proxy" : "Запустить 3proxy")

                Divider()
                    .frame(height: 22)

                Button {
                    Task { await state.applyAndRestart() }
                } label: {
                    Label("Применить", systemImage: "arrow.triangle.2.circlepath")
                }
                // Без этого macOS рисует в тулбаре одну иконку: главная кнопка приложения
                // превращалась в безымянные круговые стрелки, и найти её было нельзя.
                .labelStyle(.titleAndIcon)
                .controlSize(.large)
                .disabled(!state.canStart)
                .help("Записать конфиг и перезапустить 3proxy")
            }
        }

        ToolbarItem {
            StatusIndicator(status: state.controller.status)
        }
    }
}
