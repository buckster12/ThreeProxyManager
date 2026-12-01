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
                    Label("Копировать всё", systemImage: "doc.on.doc")
                }
                .help("Скопировать конфиг целиком в буфер обмена")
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

            CodeTextView(text: state.renderedConfig)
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

/// Два журнала: что делала программа и что ходило через прокси.
struct LogView: View {
    var state: AppState

    /// Программа — первой: туда попадает ответ на «почему не запустилось», а лог
    /// подключений на работающем прокси за минуты прокручивает любую ошибку за экран.
    @State private var source: Source = .program
    @State private var confirmingClear = false

    enum Source: String, CaseIterable, Identifiable {
        case program
        case connections

        var id: String { rawValue }
        var title: String { self == .program ? "Программа" : "Подключения" }
    }

    private var url: URL? {
        source == .program ? state.programLogURL : state.logURL
    }

    /// The log file only appears once 3proxy has run, so an empty one is usually not a fault.
    private var emptyLogHint: String {
        switch source {
        case .program:
            "\n\nСюда пишутся запуск и остановка, кто занял порт, чем завершился процесс, а также stdout и stderr самого 3proxy — ошибки разбора конфига."
        case .connections:
            "\n\n3proxy создаёт файл при первом запуске и пишет в него каждое подключение."
        }
    }

    /// Copies the file, not the on-screen tail: the tailer keeps only the last window of it.
    private func copyWholeLog() {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func clearLog() {
        do {
            try state.tailer.clearFile()
        } catch {
            state.notice = .init(kind: .failure, text: "Не удалось очистить лог: \(error.localizedDescription)")
        }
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
                    confirmingClear = true
                } label: {
                    Label("Очистить", systemImage: "eraser")
                }
                .help("Стереть содержимое файла — строки не вернутся при следующем обновлении")
                .confirmationDialog("Очистить журнал «\(source.title)»?", isPresented: $confirmingClear) {
                    Button("Очистить", role: .destructive) { clearLog() }
                } message: {
                    Text("Файл будет обрезан до нуля. 3proxy продолжит писать в него с начала.")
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
                CodeTextView(text: state.tailer.lines.joined(separator: "\n"),
                             followsTail: true, colorizesLog: true)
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
