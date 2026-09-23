import SwiftUI

/// The whole local listener, reduced to what the one supported scenario needs: the kind of
/// proxy, the port it answers on, and whether it asks for a password.
///
/// Shown on the upstream tab in normal mode, where it stands in for the entire
/// ``ServiceEditorView``. Everything it leaves out — bind and external address, anonymity,
/// `maxconn`, raw flags, per-service ACLs — keeps its stored value untouched and stays
/// editable in expert mode.
struct LocalProxyCard: View {
    @Binding var profile: ProxyProfile
    /// Index of the service the upstream list belongs to; the card edits the same one.
    var serviceIndex: Int
    /// Kept in preferences rather than `@State`: the card is set once and should stay shut
    /// across tab switches and restarts, not reopen every time the view is rebuilt.
    @Binding var isExpanded: Bool

    /// Kinds worth offering without the full editor: the two that need no destination and
    /// that a browser can actually be pointed at.
    private static let basicKinds: [ServiceKind] = [.proxy, .socks]

    private var service: ProxyService { profile.services[serviceIndex] }

    /// Everything the collapsed header has to say: what a browser would be pointed at.
    private var headline: String {
        let listen = "\(service.bindAddress.trimmed.isEmpty ? "*" : service.bindAddress.trimmed):\(service.port)"
        return "\(service.kind.displayName) · \(listen) · "
            + (service.requiresCredentials ? "логин и пароль" : "без пароля")
    }

    var body: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $isExpanded) {
                form
            } label: {
                HStack(spacing: 8) {
                    Text("Локальный прокси")
                    Text(headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(6)
        }
    }

    private var form: some View {
            Form {
                Picker("Тип", selection: kindBinding) {
                    ForEach(Self.basicKinds) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                    // An imported profile can use a kind the basic list does not offer;
                    // showing it keeps the picker from silently rewriting the service.
                    if !Self.basicKinds.contains(service.kind) {
                        Text(service.kind.displayName).tag(service.kind)
                    }
                }
                PortField(title: "Порт", value: $profile.services[serviceIndex].port)

                Toggle("Требовать логин и пароль", isOn: passwordBinding)
                if service.requiresCredentials {
                    TextField("Логин", text: usernameBinding, prompt: Text("proxy"))
                    SecureField("Пароль", text: secretBinding)
                }

                Text(footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }

    private var footnote: String {
        let listen = service.bindAddress.trimmed.isEmpty
            ? "Прокси слушает на всех интерфейсах"
            : "Прокси слушает на \(service.bindAddress.trimmed)"
        return service.requiresCredentials
            ? "\(listen). Логин и пароль спрашиваются у каждого клиента; они же попадают в конфиг открытым текстом — иначе 3proxy их не прочитает."
            : "\(listen). Без пароля подключиться может кто угодно с разрешённого адреса. Остальные настройки сервиса — в экспертном режиме."
    }

    // MARK: - Bindings

    private var kindBinding: Binding<ServiceKind> {
        Binding(
            get: { service.kind },
            set: { newValue in
                guard newValue != service.kind else { return }
                let wasDefaultPort = service.port == service.kind.defaultPort
                profile.services[serviceIndex].kind = newValue
                // Only follow the kind when the port was never customised, otherwise a
                // deliberate port would vanish on a type change.
                if wasDefaultPort || service.port == 0 {
                    profile.services[serviceIndex].port = newValue.defaultPort
                }
            }
        )
    }

    /// The method and the ACL move together — see ``ProxyProfile/setRequiresCredentials(_:forServiceAt:defaultUsername:)``.
    private var passwordBinding: Binding<Bool> {
        Binding(
            get: { service.requiresCredentials },
            set: { profile.setRequiresCredentials($0, forServiceAt: serviceIndex) }
        )
    }

    private var usernameBinding: Binding<String> {
        Binding(
            get: { profile.users.first?.username ?? "" },
            set: { profile.renameBasicUser(to: $0) }
        )
    }

    private var secretBinding: Binding<String> {
        Binding(
            get: { profile.users.first?.secret ?? "" },
            set: { newValue in
                guard !profile.users.isEmpty else { return }
                profile.users[0].kind = .plain
                profile.users[0].secret = newValue
            }
        )
    }
}
