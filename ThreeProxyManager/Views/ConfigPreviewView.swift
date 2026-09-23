import AppKit
import SwiftUI

/// Read-only preview of the file that will be written, plus the write/reveal actions.
struct ConfigPreviewView: View {
    var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    state.applyConfig()
                } label: {
                    Label("Записать файл", systemImage: "square.and.arrow.down")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.renderedConfig, forType: .string)
                    state.notice = .init(kind: .success, text: "Конфиг скопирован в буфер обмена.")
                } label: {
                    Label("Скопировать", systemImage: "doc.on.doc")
                }
                Button {
                    guard let url = state.configURL else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Показать в Finder", systemImage: "folder")
                }
                .disabled(!FileManager.default.fileExists(atPath: state.configURL?.path ?? ""))
                Button {
                    export()
                } label: {
                    Label("Экспорт…", systemImage: "square.and.arrow.up")
                }
                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(12)

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(state.renderedConfig)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    // Без maxHeight текст висит по центру пустой области, а не начинается
                    // сверху слева, как ожидается от файла.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "3proxy.cfg"
        panel.canCreateDirectories = true
        panel.title = "Экспорт конфига 3proxy"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.exportConfig(to: url)
    }
}

/// Live view of the 3proxy log plus the launchd stdout/stderr file.
struct LogView: View {
    var state: AppState

    @State private var source: Source = .proxy

    enum Source: String, CaseIterable, Identifiable {
        case proxy
        case launchd

        var id: String { rawValue }
        var title: String { self == .proxy ? "Лог 3proxy" : "Вывод процесса" }
    }

    private var url: URL? {
        source == .proxy ? state.logURL : state.launchdLogURL
    }

    /// The log file only appears once 3proxy has run, so an empty one is usually not a fault.
    private var emptyLogHint: String {
        switch source {
        case .proxy:
            "\n\n3proxy создаёт файл при первом запуске. Если прокси не стартует, смотрите «Вывод процесса» — туда попадают ошибки разбора конфига."
        case .launchd:
            "\n\nСюда пишутся stdout и stderr самого 3proxy. Файл появляется после первой попытки запуска."
        }
    }

    /// Copies the file, not the on-screen tail: the tailer keeps only the last window of it.
    private func copyWholeLog() {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $source) {
                    ForEach(Source.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)

                Button {
                    state.tailer.reload(force: true)
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                Button {
                    copyWholeLog()
                } label: {
                    Label("Копировать всё", systemImage: "doc.on.doc")
                }
                .help("Скопировать файл целиком, а не только показанный хвост")
                Button {
                    state.tailer.clearScreen()
                } label: {
                    Label("Очистить экран", systemImage: "eraser")
                }
                Button {
                    guard let url else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("В Finder", systemImage: "folder")
                }
                Spacer()
                if state.tailer.isFollowing {
                    Text("следим за файлом")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(12)

            Divider()

            if let message = state.tailer.errorMessage {
                EmptyStateView(title: "Лога пока нет",
                               systemImage: "doc.questionmark",
                               message: message + emptyLogHint)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(state.tailer.lines.enumerated()), id: \.offset) { index, line in
                                Text(line.isEmpty ? " " : line)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                            }
                        }
                        .padding(12)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .onChange(of: state.tailer.lines.count) { _, count in
                        guard count > 0 else { return }
                        proxy.scrollTo(count - 1, anchor: .bottom)
                    }
                }
            }
        }
        .onAppear { follow() }
        .onChange(of: source) { _, _ in follow() }
        .onChange(of: state.selectedProfileID) { _, _ in follow() }
        .onDisappear { state.tailer.stop() }
    }

    private func follow() {
        guard let url else { return }
        state.tailer.follow(url)
    }
}
