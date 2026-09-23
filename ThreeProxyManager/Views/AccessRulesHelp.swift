import SwiftUI

/// What `allow`/`deny` actually mean, with examples.
///
/// Every claim here is from `man 3proxy.cfg` of the version the app builds, not from memory:
/// an empty list behaves as `allow *`, a non-empty one gets an implicit `deny *` at the end,
/// and the list is walked top to bottom.
struct AccessRulesHelp: View {
    @State private var isExpanded = false

    private struct Example: Identifiable {
        let id = UUID()
        var rule: String
        var meaning: String
    }

    private let examples: [Example] = [
        .init(rule: "allow * 127.0.0.1",
              meaning: "только с этой машины — так стоит по умолчанию"),
        .init(rule: "allow * 192.168.1.0/24",
              meaning: "вся домашняя подсеть"),
        .init(rule: "allow * 10.0.0.5,10.0.0.6",
              meaning: "два конкретных адреса; списки пишутся через запятую без пробелов"),
        .init(rule: "allow * * * 80,443",
              meaning: "только веб-порты; диапазон пишется как 1024-65535"),
        .init(rule: "allow * * * * CONNECT,HTTPS",
              meaning: "только HTTPS-туннели, обычный HTTP-запрос не пройдёт"),
        .init(rule: "deny * * *.doubleclick.net",
              meaning: "заблокировать домен — поставьте это правило выше разрешающего"),
    ]

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Правило — это строка `allow` или `deny` с пятью полями подряд: **кто** (пользователи), **откуда** (адрес источника), **куда** (хост назначения), **порты**, **операции**. Звёздочка в поле значит «любой», а хвостовые звёздочки можно не писать.")
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    rule("Порядок важен", "список проверяется сверху вниз, срабатывает первое подходящее правило.")
                    rule("Пустой список", "3proxy считает его за `allow *` — то есть разрешено всё. Это не то, что нужно, если трафик должен ходить только через апстрим.")
                    rule("Непустой список", "в конце неявно дописывается `deny *` — всё, что не разрешили явно, запрещено.")
                    rule("Когда проверяется", "после того как клиент уже запросил ресурс. Чтобы вообще не принимать соединения с чужих адресов, ограничивайте адрес прослушивания сервиса.")
                }

                Divider()

                Text("Примеры")
                    .font(.callout.weight(.semibold))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(examples) { example in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(example.rule)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Text(example.meaning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Как читать правила доступа", systemImage: "questionmark.circle")
                .font(.callout.weight(.medium))
        }
    }

    private func rule(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            Text("**\(title).** \(text)")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
