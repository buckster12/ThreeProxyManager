import AppKit
import SwiftUI

/// Sidebar: the sections of the single local proxy setup.
///
/// There is deliberately no profile list. The flow this app is for is one local proxy
/// chained to an upstream SOCKS, so profiles stayed in the model — paths, the LaunchAgent
/// label and config round-trip are keyed off one — but left the interface.
struct ProfileSidebar: View {
    @Bindable var state: AppState

    var body: some View {
        List(selection: $state.selectedTab) {
            Section("Разделы") {
                ForEach(AppState.Tab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbolName)
                        .tag(tab)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 4) {
                    Button {
                        importConfig()
                    } label: {
                        Label("Импорт конфига", systemImage: "square.and.arrow.down")
                    }
                    .help("Импортировать существующий 3proxy.cfg")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(.bar)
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
