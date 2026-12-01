# 3proxy Manager

Нативное macOS-приложение (SwiftUI) для управления [3proxy](https://github.com/3proxy/3proxy):
редактор профилей, генератор `3proxy.cfg`, запуск/остановка демона через launchd и
просмотр лога. Иконка в строке меню для быстрого переключения.

## Что умеет

- **Профили.** Несколько независимых наборов настроек; переключение в сайдбаре и в
  строке меню. Хранятся в `~/Library/Application Support/ThreeProxyManager/profiles.json`
  (права `0600`).
- **Сервисы.** `proxy` (HTTP/HTTPS), `socks`, `pop3p`, `ftppr`, `tcppm`, `udppm`,
  `dnspr`, `admin`. Для каждого — порт, интерфейс прослушивания (`-i`), исходящий адрес
  (`-e`), анонимность (`-a`), отключение NTLM (`-n`), `maxconn`, произвольные флаги.
- **Авторизация и ACL.** `auth none/iponly/strong/nbname/cache`, пользователи
  (`CL`/`CR`/`NT`/системные), правила `allow`/`deny` со всеми пятью полями 3proxy —
  отдельно для профиля и для каждого сервиса.
- **Цепочки.** `parent` с типом (`http`, `connect`, `socks4/5`, `tls`, …) и логином
  к вышестоящему прокси. Список апстримов хранится целиком, но в конфиг уходит ровно
  один — активный, выбранный кликом на вкладке «Апстримы»; остальные ждут своей очереди.
- **Общие настройки.** `nserver`, `nscache`, `timeouts`, `maxconn`, `stacksize`,
  `daemon`, логи (файл/syslog/stdout), `rotate`, `logformat`.
- **Генерация конфига.** Предпросмотр файла, запись на диск, копирование, экспорт.
- **Импорт.** Чтение существующего `3proxy.cfg`; незнакомые директивы сохраняются в
  «Дополнительно», а не теряются.
- **Проверка перед запуском.** Конфликты портов, привилегированные порты, `strong` без
  пользователей, открытые `allow`, ссылки на несуществующих пользователей, `daemon`
  вместе с launchd.
- **Запуск.** Два режима:
  - *LaunchAgent* — приложение пишет `~/Library/LaunchAgents/dev.local.threeproxymanager.<профиль>.plist`,
    делает `launchctl bootstrap` и `kickstart -k`. Прокси живёт после закрытия приложения,
    поднимается при входе в систему (`RunAtLoad`) и после падения (`KeepAlive`).
  - *Дочерний процесс* — 3proxy запускается как ребёнок приложения и умирает вместе с ним;
    в системе ничего не прописывается.
- **Статус.** launchd опрашивается каждые 4 секунды, плюс реальная проверка TCP-connect
  к каждому порту: «процесс жив, но порт не слушается» показывается отдельно.
- **Лог.** Хвост `3proxy.log` и отдельно stdout/stderr процесса, с автопрокруткой.

## Сборка

```sh
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager -configuration Release build
xcodebuild -project ThreeProxyManager.xcodeproj -scheme ThreeProxyManager test
```

Или просто открыть `ThreeProxyManager.xcodeproj` в Xcode и нажать ⌘R.
Требования: macOS 14+, Xcode 16+ (проект собран на Xcode 26, Swift 6).

## Сам 3proxy

Приложение не ставит 3proxy — только управляет им. Формулы `3proxy` в homebrew-core
больше нет, так что обычно его собирают из исходников:

```sh
git clone https://github.com/3proxy/3proxy
cd 3proxy && make -f Makefile.Darwin
sudo make -f Makefile.Darwin install   # кладёт бинарь в /usr/local/3proxy/bin/3proxy
```

Путь к бинарю указывается в настройках приложения (⌘,). Автопоиск проверяет
`/opt/homebrew/{bin,sbin}`, `/usr/local/{bin,sbin}`, `/usr/local/3proxy/bin`,
`/opt/3proxy/bin`, `/usr/{bin,sbin}` и `PATH`.

## Где что лежит

| Что | Путь |
| --- | --- |
| Профили и настройки | `~/Library/Application Support/ThreeProxyManager/{profiles,preferences}.json` |
| Сгенерированные конфиги | `~/Library/Application Support/ThreeProxyManager/configs/<профиль>.cfg` |
| Лог подключений (3proxy) | `~/Library/Application Support/ThreeProxyManager/logs/<профиль>.log[.ГГГГ.ММ.ДД]` |
| Журнал программы: запуск/остановка, занятый порт, stdout/stderr 3proxy | `~/Library/Application Support/ThreeProxyManager/logs/<профиль>.program.log` |
| PID-файлы | `~/Library/Application Support/ThreeProxyManager/run/<профиль>.pid` |
| LaunchAgent | `~/Library/LaunchAgents/dev.local.threeproxymanager.<профиль>.plist` |

## Важные ограничения

- **Порты ниже 1024.** LaunchAgent пользователя не может их занять. Для `:80`/`:443`
  нужен LaunchDaemon от root — приложение такого не устанавливает и предупреждает об этом
  при проверке.
- **Пароли в открытом виде.** 3proxy сам читает `users user:CL:password` из конфига,
  поэтому пароли лежат в `3proxy.cfg` и в `profiles.json` как есть; оба файла пишутся с
  правами `0600`. Для хешей есть режимы `CR` и `NT`.
- **Песочница выключена.** Приложению нужно писать в `~/Library/LaunchAgents`, запускать
  сторонний бинарь и читать произвольные пути конфигов. Для распространения через Mac App
  Store это пришлось бы переделывать.
- **Конфиг перезаписывается.** Файл в `configs/` генерируется целиком; ручные правки в нём
  теряются. Всё, что не покрыто UI, вносится через поля «Дополнительные директивы» —
  они попадают в конфиг без изменений.
- **ACL и `flush`.** 3proxy держит список доступа до следующего `flush`, поэтому
  приложение начинает каждый блок сервиса с `flush` и повторяет в нём правила профиля.

## Структура кода

```
ThreeProxyManager/
├── Model/        — ProxyProfile, ProxyService, AccessRule, ProxyUser, GlobalSettings
├── Config/       — ConfigRenderer (модель → cfg), ConfigParser (cfg → модель), ConfigValidator
├── Services/     — AppPaths, BinaryLocator, LaunchAgentManager, DaemonController,
│                   PortProbe, LogTailer, ProfileStore, Shell
├── State/        — AppState: единый источник правды для UI
└── Views/        — MainView, ProfileSidebar, ServicesView, ServiceEditorView,
                    RuleListEditor, UsersView, GlobalSettingsView, ConfigPreviewView,
                    LogView, MenuBarContentView, SettingsView
ThreeProxyManagerTests/ — Swift Testing: рендеринг, разбор, round-trip, валидация, launchd
```
