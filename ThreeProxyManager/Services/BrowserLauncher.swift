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

    func launch(_ browser: Browser, service: ProxyService, forceRemoteDNS: Bool) async throws {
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

        let configuration = NSWorkspace.OpenConfiguration()
        // Without this an already-running Brave just gets a new window and drops the flags.
        configuration.createsNewApplicationInstance = true
        configuration.arguments = BrowserLauncher.command(for: service,
                                                          userDataDirectory: directory,
                                                          forceRemoteDNS: forceRemoteDNS)
        do {
            _ = try await NSWorkspace.shared.openApplication(at: application,
                                                            configuration: configuration)
        } catch {
            throw BrowserLaunchError.launchFailed(error.localizedDescription)
        }
    }
}
