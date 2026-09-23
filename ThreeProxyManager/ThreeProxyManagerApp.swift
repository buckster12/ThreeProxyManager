import SwiftUI

@main
struct ThreeProxyManagerApp: App {
    @State private var state = AppState()

    var body: some Scene {
        Window("3proxy Manager", id: MainWindowID.value) {
            MainView(state: state)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1080, height: 700)
        .commands { commands }

        MenuBarExtra {
            MenuBarContentView(state: state)
        } label: {
            Image(systemName: state.controller.status.isRunning
                  ? "globe.americas.fill"
                  : "globe.americas")
        }

        Settings {
            SettingsView(state: state)
        }
    }

    @CommandsBuilder
    private var commands: some Commands {
        CommandGroup(after: .newItem) {
            Button("Новый профиль") { state.addProfile() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Дублировать профиль") { state.duplicateSelectedProfile() }
        }
        CommandMenu("3proxy") {
            Button(state.controller.status.isRunning ? "Остановить" : "Запустить") {
                Task { await state.toggleRunning() }
            }
            .keyboardShortcut("r", modifiers: [.command])
            Button("Применить конфиг и перезапустить") {
                Task { await state.applyAndRestart() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!state.canStart)
            Divider()
            Button("Записать конфиг на диск") { state.applyConfig() }
                .keyboardShortcut("s", modifiers: [.command])
            Button("Обновить статус") {
                Task { await state.refreshStatus() }
            }
            .keyboardShortcut("k", modifiers: [.command])
        }
    }
}
