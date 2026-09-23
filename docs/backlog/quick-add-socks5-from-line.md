---
worth: yes
where: ThreeProxyManager/Views/ServiceEditorView.swift:178
added: 2026-09-23
---
# быстрое добавление апстрим-SOCKS5 строкой user:pass@ip:port

Модель апстрима уже есть и работает целиком: `ParentProxy` (`Model/AccessRule.swift:49`) с типами
включая `socks5` и `socks5+`, рендер в `ConfigRenderer.parentLine`, обратный разбор в
`ConfigParser.makeParent`, редактор `ParentListEditor` в `ServiceEditorView`. Нет одного — быстрого ввода.

Сейчас «Добавить» вставляет пустой `ParentProxy()` и шесть полей заполняются руками. Провайдеры же
выдают одну строку: `user:pass@ip:port` (реже `ip:port:user:pass`). Нужно поле вставки + парсер обоих
форматов, создающий готовый `ParentProxy`. Массовая вставка нескольких строк сразу — туда же.

Заодно: `ParentProxy.kind` по умолчанию `.http`, хотя продукт SOCKS-ориентированный. Дефолт должен быть
`socks5+` — см. [[egress-only-through-upstream-socks]], там же про утечку DNS при обычном `socks5`.

Отложено: парсер тривиален, но он тянет решение про UI (отдельное поле, вставка из буфера, множественный
ввод) и про то, куда попадает вставленное при нескольких сервисах в профиле.
