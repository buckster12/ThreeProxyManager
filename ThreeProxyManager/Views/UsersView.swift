import SwiftUI

/// Editor for the `users` directive.
///
/// Deliberately a `ScrollView`, not a `List`: an **empty** `List` inside the split view's detail
/// collapses the whole pane — the tab picker and everything around it disappear, leaving only
/// the placeholder. Reproduced with zero users on macOS 15.
struct UsersView: View {
    @Binding var profile: ProxyProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Пользователи нужны для сервисов с авторизацией strong. Пароли хранятся в открытом виде и в профиле, и в 3proxy.cfg — 3proxy обязан прочитать их обратно.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if profile.users.isEmpty {
                EmptyStateView(title: "Пользователей нет", systemImage: "person.badge.plus",
                               message: "Без них доступен только режим iponly.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach($profile.users) { $user in
                            userRow($user)
                            Divider()
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func userRow(_ user: Binding<ProxyUser>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("", isOn: user.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                TextField("Имя", text: user.username)
                    .frame(maxWidth: 160)
                Picker("", selection: user.kind) {
                    ForEach(CredentialKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 190)
                if user.wrappedValue.kind == .plain {
                    SecureField("Пароль", text: user.secret)
                } else if user.wrappedValue.kind != .system {
                    TextField("Хеш", text: user.secret)
                        .font(.system(.body, design: .monospaced))
                }
                Button {
                    let id = user.wrappedValue.id
                    profile.users.removeAll { $0.id == id }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            Text(user.wrappedValue.configToken.isEmpty ? " " : "users \(user.wrappedValue.configToken)")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .opacity(user.wrappedValue.isEnabled ? 1 : 0.5)
    }
}
