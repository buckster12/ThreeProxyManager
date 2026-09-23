import SwiftUI

/// Sheet that builds 3proxy from source.
///
/// It says what it is about to fetch and that it will compile it locally *before* the user
/// starts it — the app is asking to run a C compiler over code it downloaded, and that should
/// not be a surprise hidden behind a friendly button.
struct InstallerView: View {
    @Bindable var model: InstallerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if model.log.isEmpty && !model.isRunning {
                intro
            } else {
                progress
            }
            Divider()
            footer
        }
        .frame(width: 640, height: 480)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Сборка 3proxy \(model.source.version)")
                    .font(.headline)
                Text(model.source.originDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            if model.isRunning {
                ProgressView().controlSize(.small)
            }
        }
        .padding(16)
    }

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label {
                    Text("Homebrew больше не поставляет формулу 3proxy, а готовых сборок под macOS апстрим не публикует. Единственный путь — собрать из исходников на этой машине.")
                } icon: {
                    Image(systemName: "info.circle")
                }

                GroupBox("Что произойдёт") {
                    VStack(alignment: .leading, spacing: 6) {
                        step(1, "Проверка clang и make (нужны Command Line Tools).")
                        step(2, "Загрузка архива исходников по закреплённой ссылке.")
                        step(3, "Сверка SHA-256 с суммой, зашитой в приложение. Не совпала — установка прерывается.")
                        step(4, "Компиляция во временном каталоге.")
                        step(5, "Установка в \(model.installer.paths.toolVersionDirectory(model.source.version).path(percentEncoded: false)).")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                Text(model.source.archiveURL.absoluteString)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                Toggle("Установить и плагины (*.ld.so)", isOn: $model.includePlugins)
                Text("Плагины нужны, только если в конфиге есть директива plugin. По умолчанию не ставятся — это лишний исполняемый код, привязанный к конкретной сборке.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let existing = model.existingInstall {
                    Label("Эта версия уже собрана: \(existing). Повторная сборка заменит её.",
                          systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                ForEach(InstallPhase.allCases) { phase in
                    Label(phase.title, systemImage: symbol(for: phase))
                        .font(.caption)
                        .foregroundStyle(color(for: phase))
                        .labelStyle(.iconOnly)
                        .help(phase.title)
                }
                if let phase = model.currentPhase {
                    Text(phase.title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(model.log.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: model.log.count) { _, count in
                    withAnimation { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func symbol(for phase: InstallPhase) -> String {
        if model.finishedPhases.contains(phase) { return "checkmark.circle.fill" }
        if model.currentPhase == phase { return "circle.dotted" }
        return "circle"
    }

    private func color(for phase: InstallPhase) -> Color {
        if model.failure != nil, model.currentPhase == phase { return .red }
        if model.finishedPhases.contains(phase) { return .green }
        if model.currentPhase == phase { return .accentColor }
        return .secondary
    }

    private var footer: some View {
        HStack {
            if let failure = model.failure {
                Label(failure, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                    .lineLimit(3)
                    .textSelection(.enabled)
            } else if let path = model.installedPath {
                Label("Готово: \(path)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                    .textSelection(.enabled)
            }
            Spacer()
            if model.isRunning {
                Button("Отменить") { model.cancel() }
            } else {
                Button("Закрыть") { dismiss() }
                Button(model.installedPath == nil ? "Собрать" : "Собрать заново") { model.start() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}
