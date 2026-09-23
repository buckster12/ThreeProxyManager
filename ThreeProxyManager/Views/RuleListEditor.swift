import SwiftUI

/// Editor for a list of `allow`/`deny` lines. Used both for profile-wide rules and for
/// the rules of a single service.
struct RuleListEditor: View {
    @Binding var rules: [AccessRule]
    var knownUsers: [String]
    var footnote: String?

    @State private var selection: AccessRule.ID?

    private var selectedIndex: Int? {
        guard let selection else { return nil }
        return rules.firstIndex { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(selection: $selection) {
                ForEach($rules) { $rule in
                    HStack(spacing: 8) {
                        Text(rule.action.displayName)
                            .font(.system(.caption, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(rule.action == .allow ? Color.green.opacity(0.15) : Color.red.opacity(0.15),
                                        in: RoundedRectangle(cornerRadius: 4))
                        Text(rule.summary)
                            .lineLimit(1)
                            .foregroundStyle(rule.isEmpty ? .secondary : .primary)
                    }
                    .tag(rule.id)
                }
                .onMove { source, destination in
                    rules.move(fromOffsets: source, toOffset: destination)
                }
            }
            .frame(minHeight: 120, maxHeight: 180)
            .overlay {
                if rules.isEmpty {
                    ContentUnavailableView("Правил нет",
                                           systemImage: "lock.open",
                                           description: Text("Без allow-правила 3proxy запретит все запросы (кроме режима auth none)."))
                }
            }

            HStack(spacing: 8) {
                Button {
                    var rule = AccessRule()
                    rule.sources = "127.0.0.1"
                    rules.append(rule)
                    selection = rule.id
                } label: {
                    Label("Разрешить", systemImage: "plus")
                }
                Button {
                    let rule = AccessRule(action: .deny)
                    rules.append(rule)
                    selection = rule.id
                } label: {
                    Label("Запретить", systemImage: "minus.circle")
                }
                Button {
                    guard let index = selectedIndex else { return }
                    rules.remove(at: index)
                    selection = nil
                } label: {
                    Label("Удалить", systemImage: "trash")
                }
                .disabled(selectedIndex == nil)
                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let index = selectedIndex {
                RuleForm(rule: $rules[index], knownUsers: knownUsers)
                    .padding(.top, 4)
            } else if let footnote {
                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The five fields of one ACL line.
private struct RuleForm: View {
    @Binding var rule: AccessRule
    var knownUsers: [String]

    var body: some View {
        Form {
            Picker("Действие", selection: $rule.action) {
                ForEach(RuleAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            .pickerStyle(.segmented)

            TextField("Пользователи", text: $rule.users, prompt: Text("пусто = любой; user1,user2"))
            if !knownUsers.isEmpty {
                HStack {
                    Text("Известные")
                        .foregroundStyle(.secondary)
                    ForEach(knownUsers, id: \.self) { user in
                        Button(user) {
                            let current = rule.users.split(separator: ",").map { String($0).trimmed }
                            guard !current.contains(user) else { return }
                            rule.users = (current.filter { !$0.isEmpty } + [user]).joined(separator: ",")
                        }
                        .buttonStyle(.link)
                    }
                }
                .font(.footnote)
            }
            TextField("Источник", text: $rule.sources, prompt: Text("192.168.1.0/24, 127.0.0.1"))
            TextField("Назначение", text: $rule.targets, prompt: Text("*.example.com, 10.0.0.0/8"))
            TextField("Порты", text: $rule.ports, prompt: Text("80,443,1024-65535"))
            TextField("Операции", text: $rule.operations, prompt: Text("CONNECT,HTTP_GET"))
            HStack {
                Text("Готовые")
                    .foregroundStyle(.secondary)
                ForEach(["CONNECT", "HTTP", "HTTPS", "FTP"], id: \.self) { operation in
                    Button(operation) {
                        let current = rule.operations.split(separator: ",").map { String($0).trimmed }
                        guard !current.contains(operation) else { return }
                        rule.operations = (current.filter { !$0.isEmpty } + [operation]).joined(separator: ",")
                    }
                    .buttonStyle(.link)
                }
            }
            .font(.footnote)
            TextField("Комментарий", text: $rule.comment)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxHeight: 320)
    }
}
