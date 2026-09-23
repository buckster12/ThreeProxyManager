import SwiftUI

/// Everything about one service: listener, authentication, ACLs and upstream chain.
struct ServiceEditorView: View {
    @Binding var service: ProxyService
    var knownUsers: [String]
    var issues: [ValidationIssue]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !issues.isEmpty {
                    IssueList(issues: issues)
                        .padding(12)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }

                GroupBox("Слушатель") {
                    Form {
                        TextField("Название", text: $service.name, prompt: Text(service.kind.displayName))
                        Picker("Тип", selection: $service.kind) {
                            ForEach(ServiceKind.allCases) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .onChange(of: service.kind) { _, newValue in
                            if service.port == 0 { service.port = newValue.defaultPort }
                            if newValue.needsTarget, service.targetPort == 0 {
                                service.targetPort = newValue.defaultPort
                            }
                        }
                        Text(service.kind.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        PortField(title: "Порт", value: $service.port)
                        TextField("Слушать на адресе", text: $service.bindAddress,
                                  prompt: Text("127.0.0.1 — только локально, пусто — все интерфейсы"))
                        TextField("Исходящий адрес", text: $service.externalAddress,
                                  prompt: Text("пусто — по маршруту по умолчанию"))

                        if service.kind.needsTarget {
                            TextField("Хост назначения", text: $service.targetHost, prompt: Text("example.com"))
                            PortField(title: "Порт назначения", value: $service.targetPort)
                        }

                        if service.kind.supportsAnonymity {
                            Toggle("Анонимный режим (-a)", isOn: $service.isAnonymous)
                            Toggle("Отключить NTLM (-n)", isOn: $service.disableNTLM)
                        }

                        Stepper(value: $service.maxConnections, in: 0...10_000, step: 10) {
                            HStack {
                                Text("maxconn")
                                Spacer()
                                Text(service.maxConnections == 0 ? "как в общих" : "\(service.maxConnections)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        TextField("Доп. флаги", text: $service.extraOptions, prompt: Text("-ol, -46 и т.п."))
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }

                GroupBox("Авторизация") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(AuthMethod.allCases) { method in
                            Toggle(method.displayName, isOn: binding(for: method))
                        }
                        Text("Методы применяются в указанном порядке; none отключает проверки полностью.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("Правила доступа этого сервиса") {
                    RuleListEditor(rules: $service.rules, knownUsers: knownUsers,
                                   footnote: "Правила профиля добавляются к этим в каждый блок конфига.")
                        .padding(8)
                }

                GroupBox("Вышестоящий прокси (parent)") {
                    ParentListEditor(parents: $service.parents)
                        .padding(8)
                }

                GroupBox("Дополнительные директивы") {
                    TextEditor(text: $service.extraDirectives)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 60)
                        .padding(4)
                }
            }
            .padding(16)
        }
    }

    /// `auth none` is exclusive: turning it on clears the other methods and vice versa.
    private func binding(for method: AuthMethod) -> Binding<Bool> {
        Binding(
            get: { service.authMethods.contains(method) },
            set: { isOn in
                var methods = service.authMethods
                if isOn {
                    if method == .none {
                        methods = [.none]
                    } else {
                        methods.removeAll { $0 == .none }
                        if !methods.contains(method) { methods.append(method) }
                    }
                } else {
                    methods.removeAll { $0 == method }
                }
                service.authMethods = methods.isEmpty ? [.none] : methods
            }
        )
    }
}

/// Numeric field that stays usable while the user is mid-typing.
struct PortField: View {
    var title: String
    @Binding var value: Int

    var body: some View {
        TextField(title, value: $value, format: .number.grouping(.never))
            .monospacedDigit()
    }
}

/// Editor for the `parent` chain of one service.
struct ParentListEditor: View {
    @Binding var parents: [ParentProxy]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if parents.isEmpty {
                Text("Прямые подключения. Добавьте родителя, чтобы цеплять запросы к другому прокси.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($parents) { $parent in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Picker("", selection: $parent.kind) {
                            ForEach(ParentProxy.Kind.allCases) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        TextField("Хост", text: $parent.host)
                        TextField("Порт", value: $parent.port, format: .number.grouping(.never))
                            .frame(width: 70)
                            .monospacedDigit()
                        Button {
                            parents.removeAll { $0.id == parent.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    HStack {
                        TextField("Логин", text: $parent.username)
                        SecureField("Пароль", text: $parent.password)
                        TextField("Вес", value: $parent.weight, format: .number.grouping(.never))
                            .frame(width: 70)
                            .monospacedDigit()
                            .help("1000 — использовать всегда; меньшие значения распределяют нагрузку между родителями.")
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            }
            Button {
                parents.append(ParentProxy())
            } label: {
                Label("Добавить родителя", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}
