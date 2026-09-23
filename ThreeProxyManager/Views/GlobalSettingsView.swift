import SwiftUI

/// Directives that apply to the whole config file.
struct GlobalSettingsView: View {
    @Binding var profile: ProxyProfile
    var paths: AppPaths

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Профиль") {
                    Form {
                        TextField("Название", text: $profile.name)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Заметки")
                                .foregroundStyle(.secondary)
                            TextEditor(text: $profile.notes)
                                .frame(minHeight: 44)
                                .font(.body)
                        }
                        LabeledContent("Файл конфига") {
                            Text(paths.configFile(for: profile).path(percentEncoded: false))
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }

                GroupBox("DNS") {
                    Form {
                        NameserverEditor(nameservers: $profile.global.nameservers)
                        Stepper(value: $profile.global.dnsCacheRecords, in: 0...1_000_000, step: 4096) {
                            HStack {
                                Text("Кэш DNS (nscache)")
                                Spacer()
                                Text(profile.global.dnsCacheRecords == 0
                                     ? "выключен"
                                     : "\(profile.global.dnsCacheRecords) записей")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }

                GroupBox("Лимиты") {
                    Form {
                        Stepper(value: $profile.global.maxConnections, in: 0...20_000, step: 50) {
                            HStack {
                                Text("maxconn")
                                Spacer()
                                Text(profile.global.maxConnections == 0
                                     ? "без ограничения"
                                     : "\(profile.global.maxConnections)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        TextField("timeouts", text: $profile.global.timeouts,
                                  prompt: Text("1 5 30 60 180 1800 15 60"))
                            .font(.system(.body, design: .monospaced))
                        Stepper(value: $profile.global.stackSize, in: 0...1_048_576, step: 16_384) {
                            HStack {
                                Text("stacksize")
                                Spacer()
                                Text(profile.global.stackSize == 0 ? "по умолчанию" : "\(profile.global.stackSize) B")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Toggle("daemon (уходить в фон)", isOn: $profile.global.runInBackground)
                        Text("Для запуска через LaunchAgent оставьте выключенным: launchd должен видеть процесс.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }

                GroupBox("Логи") {
                    Form {
                        Picker("Назначение", selection: $profile.global.logDestination) {
                            ForEach(LogDestination.allCases) { destination in
                                Text(destination.displayName).tag(destination)
                            }
                        }
                        if profile.global.logDestination == .file {
                            TextField("Путь", text: $profile.global.logPath,
                                      prompt: Text(paths.logFile(for: profile).path(percentEncoded: false)))
                                .font(.system(.caption, design: .monospaced))
                            Picker("Ротация", selection: $profile.global.logRotation) {
                                ForEach(LogRotation.allCases) { rotation in
                                    Text(rotation.displayName).tag(rotation)
                                }
                            }
                            Stepper(value: $profile.global.rotateCount, in: 0...365) {
                                HStack {
                                    Text("Хранить файлов")
                                    Spacer()
                                    Text(profile.global.rotateCount == 0 ? "без ограничения" : "\(profile.global.rotateCount)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if profile.global.logDestination != .disabled {
                            TextField("logformat", text: $profile.global.logFormat)
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }

                GroupBox("Дополнительные директивы") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $profile.global.extraDirectives)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 70)
                        Text("Строки попадают в начало конфига без изменений.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }
            }
            .padding(16)
        }
    }
}

private struct NameserverEditor: View {
    @Binding var nameservers: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(nameservers.enumerated()), id: \.offset) { index, _ in
                HStack {
                    TextField("nserver", text: Binding(
                        get: { index < nameservers.count ? nameservers[index] : "" },
                        set: { if index < nameservers.count { nameservers[index] = $0 } }
                    ), prompt: Text("1.1.1.1"))
                    Button {
                        guard index < nameservers.count else { return }
                        nameservers.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button {
                nameservers.append("")
            } label: {
                Label("Добавить DNS-сервер", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if nameservers.isEmpty {
                Text("Без nserver 3proxy использует системный резолвер.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
