import SwiftUI

/// Paste-one-line-and-go entry for upstream proxies.
///
/// Providers hand out `user:pass@ip:port`; filling six fields by hand for each one is the slow
/// path. Several lines at once are accepted, and what fails to parse is listed rather than
/// dropped silently.
struct AddUpstreamView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var kind: ParentProxy.Kind = .socks5Plus
    @State private var targetServiceID: UUID?

    private var result: (parsed: [ParentProxy], rejected: [String]) {
        ParentProxy.parseList(text, defaultKind: kind)
    }

    private var services: [ProxyService] {
        state.selectedProfile?.services ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            form
            Divider()
            footer
        }
        .frame(width: 580, height: 460)
        .onAppear {
            targetServiceID = state.upstreamTargetService?.id
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Добавить апстрим-прокси")
                .font(.headline)
            Text("Вставьте строки вида user:pass@ip:port — по одной на строку.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 130)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("user:pass@1.2.3.4:1080\n1.2.3.4:1080:user:pass\nsocks5://1.2.3.4:1080")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))

            HStack {
                Picker("Тип", selection: $kind) {
                    ForEach(ParentProxy.Kind.allCases) { value in
                        Text(value.displayName).tag(value)
                    }
                }
                .frame(width: 210)

                Picker("Сервис", selection: $targetServiceID) {
                    ForEach(services) { service in
                        Text(service.displayName).tag(Optional(service.id))
                    }
                }
            }

            Text("socks5+ резолвит имена на стороне прокси. Обычный socks5 оставляет DNS на этой машине — запросы уйдут мимо туннеля.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            preview
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var preview: some View {
        let outcome = result
        if !outcome.parsed.isEmpty || !outcome.rejected.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(outcome.parsed) { parent in
                        Label("\(parent.kind.displayName) \(parent.lineDescription)",
                              systemImage: "checkmark.circle.fill")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.green)
                    }
                    ForEach(outcome.rejected, id: \.self) { line in
                        Label("не разобрано: \(line)", systemImage: "xmark.octagon.fill")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 110)
        }
    }

    private var footer: some View {
        let outcome = result
        return HStack {
            if !outcome.parsed.isEmpty {
                Text("Готово к добавлению: \(outcome.parsed.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Отмена") { dismiss() }
            Button("Добавить") {
                if let id = targetServiceID {
                    state.addUpstreams(outcome.parsed, to: id)
                }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(outcome.parsed.isEmpty || targetServiceID == nil)
        }
        .padding(16)
    }
}
