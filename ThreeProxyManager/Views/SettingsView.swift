import AppKit
import SwiftUI

/// App-wide preferences: where 3proxy lives and how it should be supervised.
struct SettingsView: View {
    @Bindable var state: AppState
    @State private var showingInstaller = false

    var body: some View {
        TabView {
            binarySettings
                .tabItem { Label("3proxy", systemImage: "terminal") }
            daemonSettings
                .tabItem { Label("Запуск", systemImage: "bolt") }
            browserSettings
                .tabItem { Label("Браузер", systemImage: "globe") }
            locationSettings
                .tabItem { Label("Файлы", systemImage: "folder") }
        }
        .frame(width: 520, height: 340)
    }

    private var binarySettings: some View {
        Form {
            Section {
                HStack {
                    TextField("Путь к 3proxy", text: $state.preferences.binaryPathOverride,
                              prompt: Text("автоопределение"))
                        .font(.system(.body, design: .monospaced))
                    Button("Выбрать…") { chooseBinary() }
                }
                LabeledContent("Используется") {
                    Text(state.resolvedBinaryPath ?? "не найден")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(state.resolvedBinaryPath == nil ? Color.red : .secondary)
                        .textSelection(.enabled)
                }
                if let version = state.binaryVersion {
                    LabeledContent("Баннер") {
                        Text(version)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Проверить снова") {
                        state.refreshBinary()
                        state.persistNow()
                    }
                    Button(state.needsBinary ? "Установить 3proxy…" : "Собрать 3proxy \(ThreeProxySource.pinned.version)…") {
                        showingInstaller = true
                    }
                }
            } footer: {
                Text("Homebrew больше не поставляет формулу 3proxy, а готовых сборок под macOS апстрим не публикует. Приложение умеет собрать его само — из закреплённой версии исходников с проверкой SHA-256 — и положить в свой каталог. Путь можно указать и вручную, если 3proxy уже стоит в системе.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Экспертный режим", isOn: $state.preferences.isExpertMode)
            } header: {
                Text("Интерфейс")
            } footer: {
                Text("Открывает разделы «Сервисы», «Доступ», «Общие» и «Конфиг» — полный набор директив 3proxy. Без него остаются апстримы с настройками локального прокси и лог: для сценария «браузер через SOCKS» этого достаточно, а неверное значение в остальном тихо ломает туннель.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.preferences.binaryPathOverride) { _, _ in
            state.refreshBinary()
        }
        .onChange(of: state.preferences.isExpertMode) { _, _ in
            state.normalizeSelectedTab()
            state.persistNow()
        }
        .sheet(isPresented: $showingInstaller) {
            InstallerView(model: state.installer)
        }
    }

    private var daemonSettings: some View {
        Form {
            Picker("Режим", selection: $state.runMode) {
                ForEach(RunMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Text(state.runMode.explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Section("LaunchAgent") {
                Toggle("Запускать при входе в систему (RunAtLoad)", isOn: $state.preferences.startAtLogin)
                Toggle("Поднимать после падения (KeepAlive)", isOn: $state.preferences.keepAlive)
                LabeledContent("Label") {
                    Text(state.selectedProfile.map { state.paths.launchAgentLabel(for: $0) } ?? "—")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Переустановить агент") {
                        Task { await state.applyAndRestart() }
                    }
                    .disabled(!state.canStart || state.runMode != .launchAgent)
                    Button("Удалить агент") {
                        guard let profile = state.selectedProfile else { return }
                        Task {
                            await state.controller.forget(profile: profile)
                            await state.refreshStatus()
                            state.notice = .init(kind: .info, text: "LaunchAgent удалён.")
                        }
                    }
                    .disabled(state.selectedProfile == nil)
                }
            }

            Section {
                Toggle("Применять изменения сразу", isOn: $state.preferences.applyAutomatically)
            } footer: {
                Text("Каждая правка перезаписывает конфиг и перезапускает работающий 3proxy. Удобно при отладке, но обрывает активные соединения.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.preferences) { _, _ in state.persistNow() }
    }

    private var browserSettings: some View {
        Form {
            Section {
                Toggle("Очищать куки и кэш при каждом запуске", isOn: $state.preferences.clearsBrowserDataOnLaunch)
            } footer: {
                Text("Браузер запускается в отдельном профиле приложения. Chromium хранит куки, кэш и историю прямо в нём и переиспользует их при следующем запуске, поэтому «чисто каждый раз» — это удаление каталога профиля перед стартом.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Открывать проверку утечек при запуске", isOn: $state.preferences.opensLeakTestOnLaunch)
            } footer: {
                Text("Второй вкладкой открывается ipleak.net: он показывает видимый адрес, DNS-серверы, с которыми пришёл запрос, и что отдаёт WebRTC — ровно то, что приложение обещает держать в туннеле. Страница сторонняя, поэтому выключается.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Не выпускать DNS наружу", isOn: $state.preferences.keepsDNSLocal)
                if let warning = state.dnsLeakWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let nameserver = state.activeNameserverOverride {
                    LabeledContent("Локальный резолвер") {
                        Text(nameserver)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("3proxy резолвит каждое имя сам, даже когда отдаёт его апстриму, и валит запрос, если резолв не удался — ответ при этом выбрасывается. То есть каждый посещённый хост уходит в открытый DNS с вашего реального адреса без всякой пользы. С этой галочкой на запрос отвечает встроенная заглушка, а имена по-прежнему резолвит апстрим. Работает только с апстримами типа «socks5+»: без плюса 3proxy пошёл бы по подставному адресу.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("DNS через прокси", isOn: $state.preferences.forceRemoteDNS)
            } footer: {
                Text("Chromium резолвит имена сам даже с SOCKS-прокси. Без этой галочки каждый запрос имени уходит мимо туннеля.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.preferences) { _, _ in state.persistNow() }
    }

    private var locationSettings: some View {
        Form {
            pathRow("Профили", state.paths.profilesFile)
            pathRow("Конфиги", state.paths.configsDirectory)
            pathRow("Логи", state.paths.logsDirectory)
            pathRow("PID-файлы", state.paths.runDirectory)
            pathRow("LaunchAgents", state.paths.launchAgentsDirectory)
            Section {
                Button("Открыть папку приложения") {
                    NSWorkspace.shared.open(state.paths.root)
                }
            } footer: {
                Text("profiles.json и сгенерированные конфиги пишутся с правами 0600: в них лежат пароли прокси в открытом виде — 3proxy читает их сам.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func pathRow(_ title: String, _ url: URL) -> some View {
        LabeledContent(title) {
            Text(url.path(percentEncoded: false))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func chooseBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Выберите исполняемый файл 3proxy"
        panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.preferences.binaryPathOverride = url.path(percentEncoded: false)
        state.refreshBinary()
        state.persistNow()
    }
}
