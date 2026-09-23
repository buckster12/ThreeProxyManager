import AppKit
import Foundation

/// A Chromium-based browser the app can point at one of its own proxy services.
struct Browser: Sendable, Identifiable, Hashable {
    var id: String { bundleIdentifier }
    var name: String
    var bundleIdentifier: String

    static let brave = Browser(name: "Brave", bundleIdentifier: "com.brave.Browser")

    /// Installed location, or nil when the browser is not on this machine.
    var installedURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }
}

enum BrowserLaunchError: LocalizedError {
    case notInstalled(String)
    case noUsableService
    case socksNeedsCredentials(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let name):
            "\(name) не установлен."
        case .noUsableService:
            "В профиле нет включённого HTTP- или SOCKS-сервиса, через который может ходить браузер."
        case .socksNeedsCredentials(let label):
            """
            «\(label)» требует авторизации (auth strong), а Chromium не умеет логин/пароль для SOCKS5 — \
            браузер молча не подключится. Поставьте на этот сервис iponly, либо запускайте браузер через \
            HTTP-прокси: там пароль хотя бы спрашивается окном.
            """
        case .launchFailed(let details):
            "Не удалось запустить браузер — \(details)"
        }
    }
}

/// Launches a browser wired to one of the profile's proxy services.
///
/// Two things make this more than "pass a flag":
///
/// - Chromium applies `--proxy-server` only when it starts a **new** instance. An already
///   running Brave just opens another window and ignores every flag, so the launch gets its
///   own `--user-data-dir`. That also keeps the user's real Brave profile untouched.
/// - Chromium resolves host names locally even when told to use a SOCKS proxy, which leaks
///   DNS around the tunnel. `--host-resolver-rules` is what forces names through it.
struct BrowserLauncher: Sendable {
    let paths: AppPaths

    init(paths: AppPaths = .shared) {
        self.paths = paths
    }

    /// The service a browser can actually use: SOCKS first, then HTTP. Everything else in
    /// `ServiceKind` is a port mapper or an admin page and means nothing to a browser.
    static func preferredService(in profile: ProxyProfile) -> ProxyService? {
        let usable = profile.enabledServices.filter { $0.kind == .socks || $0.kind == .proxy }
        return usable.first { $0.kind == .socks } ?? usable.first
    }

    /// The service the browser should actually be launched through.
    ///
    /// `owner` is the service the upstream list belongs to. It wins whenever a browser can
    /// use it at all: a profile can hold several proxies, only one of them carries the
    /// `parent`, and every other one renders as `deny *`. Choosing independently of the
    /// upstreams is how a browser ends up pointed at a proxy that refuses everything while
    /// the upstream next to it reports itself alive.
    static func launchService(in profile: ProxyProfile, owner: ProxyService?) -> ProxyService? {
        if let owner, owner.isEnabled, proxyServer(for: owner) != nil { return owner }
        return preferredService(in: profile)
    }

    /// `--proxy-server` value, e.g. `socks5://127.0.0.1:1080`.
    static func proxyServer(for service: ProxyService) -> String? {
        let host = service.bindAddress.trimmed.isEmpty ? "127.0.0.1" : service.bindAddress.trimmed
        switch service.kind {
        case .socks: return "socks5://\(host):\(service.port)"
        case .proxy: return "http://\(host):\(service.port)"
        default: return nil
        }
    }

    static func command(for service: ProxyService, userDataDirectory: URL,
                        forceRemoteDNS: Bool) -> [String] {
        guard let server = proxyServer(for: service) else { return [] }
        let host = service.bindAddress.trimmed.isEmpty ? "127.0.0.1" : service.bindAddress.trimmed

        var arguments = [
            "--user-data-dir=\(userDataDirectory.path(percentEncoded: false))",
            "--proxy-server=\(server)",
            "--no-first-run",
            "--no-default-browser-check",
            // WebRTC talks UDP, and `--proxy-server` only covers TCP: a STUN request goes
            // straight out to the provider and hands any page the real address, with the
            // proxy none the wiser. This is the one leak that defeats the whole point of
            // the app, so it is closed always and not offered as a choice. The cost is that
            // video calls stop working in this profile — which is not what it is for.
            //
            // Brave has the same switch in its settings UI, but the profile is wiped on
            // every launch, so only the command line makes it stick.
            "--webrtc-ip-handling-policy=disable_non_proxied_udp",
        ]
        // Only SOCKS needs this. An HTTP proxy is handed the host name in CONNECT, so the
        // browser never resolves it locally in the first place.
        if forceRemoteDNS, service.kind == .socks {
            // The proxy's own address has to stay resolvable, or the browser cannot reach it.
            arguments.append("--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE \(host)")
        }
        return arguments
    }

    /// Human-readable preview of the launch, for a tooltip or the log.
    static func commandDescription(for service: ProxyService, userDataDirectory: URL,
                                   forceRemoteDNS: Bool) -> String {
        command(for: service, userDataDirectory: userDataDirectory, forceRemoteDNS: forceRemoteDNS)
            .joined(separator: " \\\n  ")
    }

    /// Files the app puts there itself; everything else is browsing data.
    private static let ownedEntries: Set<String> = ["theme", "start.html"]

    /// Wipes the browser profile so each launch starts with no cookies, cache or history.
    ///
    /// Chromium keeps all of it inside the user-data directory and reuses it on the next
    /// launch, so "clean every time" means deleting the directory — not clearing anything
    /// through the browser. The app's own theme and start page are kept.
    static func resetBrowsingData(in directory: URL) {
        let manager = FileManager.default
        let entries = (try? manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for entry in entries where !ownedEntries.contains(entry) {
            try? manager.removeItem(at: directory.appending(path: entry))
        }
    }

    /// Names and tints the browser profile so the window does not look like the user's normal one.
    ///
    /// Best effort: these are Chromium's own preference keys and Brave may ignore the colour,
    /// which is why the start page below exists. Written only when the profile is new, so it
    /// never overwrites anything the user changed later.
    static func seedProfile(at directory: URL) {
        let profile = directory.appending(path: "Default", directoryHint: .isDirectory)
        let preferences = profile.appending(path: "Preferences")
        guard !FileManager.default.fileExists(atPath: preferences.path(percentEncoded: false)) else { return }
        try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)

        // 0xFF5EEAD4 as a signed 32-bit ARGB value — the teal from the app icon.
        let seed: [String: Any] = [
            "profile": ["name": "ThreeProxy"],
            "browser": ["theme": ["user_color": -10557228]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: seed) else { return }
        try? data.write(to: preferences)
    }

    /// Writes the page the browser opens on, naming the route this window takes.
    ///
    /// This is the marker that always shows: a themed window depends on Chromium internals,
    /// a first tab does not.
    static func writeStartPage(in directory: URL, service: ProxyService, remoteDNS: Bool) -> URL? {
        let server = proxyServer(for: service) ?? "—"
        let dns = remoteDNS
            ? "через прокси (socks5+) — имена резолвит апстрим"
            : "локально — запросы идут мимо туннеля"
        let html = """
        <!doctype html><html lang="ru"><head><meta charset="utf-8">
        <title>Brave через ThreeProxyManager</title><style>
        body{font:15px/1.6 -apple-system,system-ui,sans-serif;margin:0;min-height:100vh;
        display:flex;align-items:center;justify-content:center;background:#11132e;color:#e7e9f5}
        .card{max-width:34rem;padding:2rem 2.25rem;border-radius:14px;background:#1b1f4a;
        border:1px solid #2e3570}
        h1{margin:0 0 .5rem;font-size:1.25rem;color:#5eead4}
        p{margin:.35rem 0;color:#b9bfe0}
        code{font-family:ui-monospace,SFMono-Regular,monospace;color:#e7e9f5}
        </style></head><body><div class="card">
        <h1>Это окно идёт через ThreeProxyManager</h1>
        <p>Прокси: <code>\(server)</code></p>
        <p>Сервис: <code>\(service.displayName)</code></p>
        <p>DNS: \(dns)</p>
        <p>Профиль браузера отдельный — обычный Brave не затронут.</p>
        </div></body></html>
        """
        let url = directory.appending(path: "start.html")
        guard let data = html.data(using: .utf8), (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    /// Page opened alongside the start page to verify the tunnel: it reports the visible
    /// address, the DNS servers the request arrived with, and what WebRTC gives away — the
    /// three things this app claims to control.
    static let leakTestURL = "https://ipleak.net/"

    func launch(_ browser: Browser, service: ProxyService, forceRemoteDNS: Bool,
                clearsData: Bool, opensLeakTest: Bool = false) async throws {
        guard let application = browser.installedURL else {
            throw BrowserLaunchError.notInstalled(browser.name)
        }
        guard BrowserLauncher.proxyServer(for: service) != nil else {
            throw BrowserLaunchError.noUsableService
        }
        if service.kind == .socks, service.requiresCredentials {
            throw BrowserLaunchError.socksNeedsCredentials(service.displayName)
        }

        let directory = paths.browserProfile(for: browser.bundleIdentifier)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if clearsData {
            Self.resetBrowsingData(in: directory)
        }
        Self.seedProfile(at: directory)

        var arguments = BrowserLauncher.command(for: service,
                                                userDataDirectory: directory,
                                                forceRemoteDNS: forceRemoteDNS)
        if let start = Self.writeStartPage(in: directory, service: service,
                                           remoteDNS: forceRemoteDNS && service.kind == .socks) {
            arguments.append(start.absoluteString)
        }
        // Second tab, not the first: the start page is the marker that says which route this
        // window takes, and losing it would make a proxied window indistinguishable.
        if opensLeakTest {
            arguments.append(Self.leakTestURL)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        // Without this an already-running Brave just gets a new window and drops the flags.
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        do {
            _ = try await NSWorkspace.shared.openApplication(at: application,
                                                            configuration: configuration)
        } catch {
            throw BrowserLaunchError.launchFailed(error.localizedDescription)
        }
    }
}
