# ThreeProxyManager

Нативное macOS-приложение (SwiftUI) для управления демоном [3proxy](https://github.com/3proxy/3proxy):
редактор профилей → генерация `3proxy.cfg` → запуск/остановка через launchd → просмотр лога.
Подробное описание возможностей — в `README.md`.

Общаться с пользователем по-русски.

## Сборка и тесты

```sh
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager -destination 'platform=macOS' test
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager -configuration Release build
```

Один scheme — `ThreeProxyManager`; таргеты `ThreeProxyManager` и `ThreeProxyManagerTests`.
macOS 14+, Swift 6 (strict concurrency), App Sandbox **выключен** — приложение запускает
внешний бинарь и пишет в `~/Library/LaunchAgents`, в песочнице это невозможно.

Тесты — **Swift Testing** (`@Test` / `@Suite` / `#expect`), не XCTest. Имена тестов на русском.
На момент последнего прогона: 24 теста в 4 сьютах, все зелёные.

## Структура

- `Model/` — `ProxyProfile` (корневой агрегат), `ProxyService`, `ServiceKind`, `AccessRule`,
  `ProxyUser`, `GlobalSettings`. Чистые `Codable`-структуры, без зависимостей на UI.
- `Config/` — `ConfigRenderer` (модель → текст `3proxy.cfg`), `ConfigParser` (текст → модель),
  `ConfigValidator` (предполётные проверки).
- `Services/` — `ProfileStore` (persistence + оркестрация), `DaemonController`,
  `LaunchAgentManager`, `PortProbe`, `LogTailer`, `BinaryLocator`, `AppPaths`, `Shell`.
- `State/AppState.swift` — общее наблюдаемое состояние.
- `Views/` — 11 SwiftUI-вью, включая `MenuBarContentView` (иконка в строке меню).

## Инварианты, которые легко сломать

- **Round-trip конфига.** `ConfigParser` обязан читать обратно то, что написал `ConfigRenderer`,
  без потерь; незнакомые директивы сохраняются (в `extra` профиля или сервиса), а не выбрасываются.
  Это покрыто тестами — при правках рендерера правь и парсер.
- **Область видимости директив.** Директивы внутри блока сервиса (напр. `maxconn`) не должны
  утекать в глобальные настройки. Здесь уже был баг, тест на него есть.
- **Пути только через `AppPaths`.** Никаких абсолютных путей в коде: данные лежат в
  `~/Library/Application Support/ThreeProxyManager/` (`profiles.json` с правами `0600`,
  `configs/`, `logs/`, `run/`).
- **Метка LaunchAgent** — `dev.local.threeproxymanager.<slug профиля>`; slug обязан быть
  пригоден для имени файла. Bundle ID приложения — `dev.local.ThreeProxyManager`.
- Два режима запуска: *LaunchAgent* (переживает закрытие приложения, `RunAtLoad` + `KeepAlive`)
  и *дочерний процесс* (умирает вместе с приложением, в системе ничего не прописывается).
- Статус = launchd-опрос раз в 4 с **плюс** реальный TCP-connect к порту; состояние
  «процесс жив, но порт не слушается» показывается отдельно.

## Чего приложение не делает

Не устанавливает 3proxy — только находит бинарь (`BinaryLocator`) и управляет им.

## Состояние

Репозиторий не инициализирован (`git init` не делали). Проект живёт в
`~/Developer/ThreeProxyManager` — папка вне iCloud и вне TCC-защищённых `~/Documents`/`~/Desktop`
(2026-09-23 переехал туда из `~/ThreeProxyManager`; захардкоженных путей в проекте нет).
