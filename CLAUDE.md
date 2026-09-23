# ThreeProxyManager

Нативное macOS-приложение (SwiftUI) для управления демоном [3proxy](https://github.com/3proxy/3proxy):
редактор профилей → генерация `3proxy.cfg` → запуск/остановка через launchd → просмотр лога.
Подробное описание возможностей — в `README.md`.

Общаться с пользователем по-русски.

## Сборка и тесты

```sh
# Таймаут обязателен: сетевые тесты на машине с файрволом подвисают на запросе разрешения.
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager -destination 'platform=macOS' \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60 test
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager -configuration Release build
./Scripts/make-dmg.sh   # Release + DMG в dist/, версия датой, номер сборки = число коммитов
```

Один scheme — `ThreeProxyManager`; таргеты `ThreeProxyManager` и `ThreeProxyManagerTests`.
macOS 14+, Swift 6 (strict concurrency), App Sandbox **выключен** — приложение запускает
внешний бинарь и пишет в `~/Library/LaunchAgents`, в песочнице это невозможно.

Тесты — **Swift Testing** (`@Test` / `@Suite` / `#expect`), не XCTest. Имена тестов на русском.
На момент последнего прогона: 87 тестов в 16 сьютах, все зелёные.
Тестов с живыми сокетами нет намеренно — см. комментарий в `UpstreamHealthTests`.

## Структура

- `Model/` — `ProxyProfile` (корневой агрегат), `ProxyService`, `ServiceKind`, `AccessRule`,
  `ProxyUser`, `GlobalSettings`. Чистые `Codable`-структуры, без зависимостей на UI.
- `Config/` — `ConfigRenderer` (модель → текст `3proxy.cfg`), `ConfigParser` (текст → модель),
  `ConfigValidator` (предполётные проверки).
- `Services/` — `ProfileStore` (persistence + оркестрация), `DaemonController`,
  `LaunchAgentManager`, `PortProbe`, `LogTailer`, `BinaryLocator`, `AppPaths`, `Shell`,
  `ThreeProxyInstaller` (+`ProcessStream`), `BrowserLauncher`, `UpstreamProbe`, `GeoLookup`.
- `State/AppState.swift` — общее наблюдаемое состояние.
- `Views/` — 12 SwiftUI-вью, включая `MenuBarContentView` (иконка в строке меню)
  и `LocalProxyCard` (настройки сервиса в обычном режиме).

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

## Главная гарантия

Наружу — **только** через апстрим-SOCKS. Если у сервиса нет ни одного `parent`,
`ConfigRenderer` не пишет ни одного `allow` — только `deny *`. Иначе нельзя: `parent`
в 3proxy лишь расширяет последнее `allow`, поэтому «разрешить, но только через прокси»
одной директивой не выражается. По той же причине `auth none` не пишется никогда —
при нём не работают ни ACL, ни `parent`. Это покрыто `FailClosedTests`; ломать нельзя.

И ровно **один** `parent` на сервис — тот, на который указывает `ProxyService.activeParentID`
(при `nil` или ссылке на удалённый апстрим — первый пригодный в списке), всегда с весом 1000.
Несколько `parent` одного веса 3proxy считает группой и выбирает из неё случайно, то есть
трафик шёл бы через произвольный прокси вместо выбранного. Покрыто `ActiveUpstreamTests`.

## Два режима интерфейса

`Preferences.isExpertMode` (по умолчанию **выключен**) решает, какие разделы видны:
обычный — только «Parent SOCKS» и «Лог», экспертный добавляет «Сервисы», «Доступ»,
«Общие» и «Конфиг». Список строит `AppState.visibleTabs`; при смене режима обязателен
`normalizeSelectedTab()`, иначе выбор останется на исчезнувшем разделе.

В обычном режиме у сервиса нет своей вкладки — минимум (тип, порт, логин/пароль) живёт
в `LocalProxyCard` наверху вкладки апстримов. Всё, что карточка не показывает, сохраняет
своё значение и правится в экспертном режиме.

**Метод авторизации и ACL двигаются только вместе** — `ProxyProfile.setRequiresCredentials`.
`strong` сверяет имя пользователя, `iponly` — адрес; правило, написанное под один метод,
под другим не срабатывает никогда, так что переключить одно без другого — это либо прокси
без проверки, либо прокси, отказывающий всем. Покрыто `BasicModeTests`.

## Ровно один сервис

`ProxyProfile.starter()` создаёт **один** сервис — HTTP на 3128. Второй никогда не получал
апстрим, а значит рендерился как `deny *`: прокси, который выглядит настроенным и
отказывает во всём. Именно на этом ломался браузер — апстрим ложился на один сервис, Brave
уходил на другой, а проверка апстрима оставалась зелёной, потому что ходит к прокси
напрямую, мимо 3proxy.

HTTP, а не SOCKS, потому что единственный клиент здесь — Chromium: логин и пароль для
SOCKS5 он не умеет вовсе, а имена через SOCKS резолвит локально, и это приходится подпирать
`--host-resolver-rules`. HTTP-прокси получает хост в `CONNECT`. Наружу всё равно идёт
`parent ... socks5 ...`, так что на сам выход локальный протокол не влияет.

Браузер обязан идти через тот сервис, которому принадлежат апстримы —
`BrowserLauncher.launchService(in:owner:)`, не `preferredService`. Покрыто
`BrowserLauncherTests`. Профилям, где сервисов уже несколько, `LocalProxyCard` предлагает
убрать лишние: вкладки «Сервисы» в обычном режиме нет.

## Чего приложение не делает

Профилей в интерфейсе нет: сценарий один — локальный прокси с апстримом. Модель профиля
осталась, на ней держатся пути, метка LaunchAgent и round-trip конфига.

## Состояние

Репозиторий на GitHub: `buckster12/ThreeProxyManager`, ветка `main`. Коммитим по фичам.
Отложенное — в `docs/backlog/` (формат скилла backlog: закрытие задачи = `git rm` файла
в том же коммите, что и фикс).

Проект живёт в
`~/Developer/ThreeProxyManager` — папка вне iCloud и вне TCC-защищённых `~/Documents`/`~/Desktop`
(2026-09-23 переехал туда из `~/ThreeProxyManager`; захардкоженных путей в проекте нет).
