import SwiftUI

/// Editor for the `users` directive.
struct UsersView: View {
    @Binding var profile: ProxyProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Пользователи нужны для сервисов с авторизацией strong. Пароли хранятся в открытом виде и в профиле, и в 3proxy.cfg — 3proxy обязан прочитать их обратно.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach($profile.users) { $user in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Toggle("", isOn: $user.isEnabled)
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                            TextField("Имя", text: $user.username)
                                .frame(maxWidth: 160)
                            Picker("", selection: $user.kind) {
                                ForEach(CredentialKind.allCases) { kind in
                                    Text(kind.displayName).tag(kind)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                            if user.kind == .plain {
                                SecureField("Пароль", text: $user.secret)
                            } else if user.kind != .system {
                                TextField("Хеш", text: $user.secret)
                                    .font(.system(.body, design: .monospaced))
                            }
                            Button {
                                profile.users.removeAll { $0.id == user.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        Text(user.configToken.isEmpty ? " " : "users \(user.configToken)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                    .opacity(user.isEnabled ? 1 : 0.5)
                }
            }
            .overlay {
                if profile.users.isEmpty {
                    ContentUnavailableView("Пользователей нет", systemImage: "person.badge.plus",
                                           description: Text("Без них доступен только режим iponly."))
                }
            }

            HStack {
                Button {
                    profile.users.append(ProxyUser(username: "user\(profile.users.count + 1)"))
                } label: {
                    Label("Добавить пользователя", systemImage: "plus")
                }
                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(16)
    }
}
