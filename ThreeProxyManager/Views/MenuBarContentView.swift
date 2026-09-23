import AppKit
import SwiftUI

/// Contents of the menu bar extra: status, one-click toggle, profile switch and the
/// endpoints a user needs to paste into another app.
struct MenuBarContentView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Section(state.selectedProfile?.name ?? "Профиль не выбран") {
                Text(state.controller.status.summary)
                if let version = state.binaryVersion {
                    Text(version)
                } else if state.resolvedBinaryPath == nil {
                    Text("3proxy не найден — укажите путь в настройках")
                }
            }

            Divider()

            Button(state.controller.status.isRunning ? "Остановить" : "Запустить") {
                Task { await state.toggleRunning() }
            }
            .disabled(state.selectedProfile == nil)
            .keyboardShortcut("r")

            Button("Применить конфиг и перезапустить") {
                Task { await state.applyAndRestart() }
            }
            .disabled(!state.canStart)

            Divider()

            if let profile = state.selectedProfile, !profile.enabledServices.isEmpty {
                Section("Точки подключения") {
                    ForEach(profile.enabledServices) { service in
                        Button(endpointLabel(service)) {
                            copyEndpoint(service)
                        }
                        .help("Скопировать адрес в буфер обмена")
                    }
                }
                Divider()
            }

            Section("Профили") {
                ForEach(state.profiles) { profile in
                    Button {
                        state.selectedProfileID = profile.id
                        state.persistNow()
                        Task { await state.refreshStatus() }
                    } label: {
                        if profile.id == state.selectedProfileID {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
            }

            Divider()

            Button("Открыть окно…") {
                openWindow(id: MainWindowID.value)
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Настройки…") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            Divider()
            Button("Выйти") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private func endpointLabel(_ service: ProxyService) -> String {
        let host = service.bindAddress.trimmed.isEmpty ? "127.0.0.1" : service.bindAddress.trimmed
        let listening = state.controller.status.listeningPorts.contains(service.port)
        let scheme: String
        switch service.kind {
        case .proxy: scheme = "http"
        case .socks: scheme = "socks5"
        default: scheme = service.kind.directive
        }
        return "\(listening ? "● " : "○ ")\(scheme)://\(host):\(service.port)"
    }

    private func copyEndpoint(_ service: ProxyService) {
        let host = service.bindAddress.trimmed.isEmpty ? "127.0.0.1" : service.bindAddress.trimmed
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(host):\(service.port)", forType: .string)
    }
}

/// Window identifier shared between the app scene and the menu bar's "open window" item.
enum MainWindowID {
    static let value = "main"
}
