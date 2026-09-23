import Foundation

/// User-level settings that are not part of any profile.
struct Preferences: Codable, Hashable, Sendable {
    /// Explicit path to the 3proxy binary; empty means "search the usual places".
    var binaryPathOverride: String = ""
    /// Profile started by the toolbar/menu-bar toggle.
    var activeProfileID: UUID?
    /// Keep the daemon alive via launchd (`KeepAlive`) and start it at login (`RunAtLoad`).
    var keepAlive: Bool = true
    var startAtLogin: Bool = true
    /// Write the config and restart the daemon as soon as an edit is made.
    var applyAutomatically: Bool = false
    /// Remembered supervision mode. Defaults to the child process: it needs nothing installed
    /// and leaves nothing behind. LaunchAgent is for keeping the proxy up after the app quits.
    var runMode: RunMode = .foreground
    /// Wipe the browser profile before every launch: no cookies, cache or history carried over.
    var clearsBrowserDataOnLaunch: Bool = true
    /// Make the launched browser resolve host names through the proxy instead of locally.
    /// Off means every lookup leaks around the tunnel, so it is on by default.
    var forceRemoteDNS: Bool = true
    /// Show the full 3proxy surface: per-service editor, ACLs, global directives, config
    /// preview. Off — the default — leaves only the upstream list and the log, because the
    /// one scenario this app exists for needs nothing else.
    var isExpertMode: Bool = false
    /// Whether the local proxy card on the upstream tab is open. Closed by default: it is
    /// set once and then only takes room from the list the user actually works in.
    var showsLocalProxyCard: Bool = false
    /// Open a leak-test page in a second tab on every launch. On by default: the whole
    /// promise of the app is «наружу только через апстрим», and this is the one page that
    /// checks it — address, DNS and WebRTC at once.
    var opensLeakTestOnLaunch: Bool = true
    /// Answer 3proxy's name lookups locally instead of letting them out. On by default:
    /// the query leaks every visited hostname and its answer is discarded anyway.
    var keepsDNSLocal: Bool = true
}

/// Reads and writes `profiles.json` / `preferences.json`.
///
/// Both files are written with mode 0600: a profile can hold proxy passwords, and the
/// rendered `3proxy.cfg` holds them in plaintext no matter what we do — 3proxy needs to
/// read them back.
struct ProfileStore: Sendable {
    let paths: AppPaths

    init(paths: AppPaths = .shared) {
        self.paths = paths
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func loadProfiles() throws -> [ProxyProfile] {
        guard let data = try? Data(contentsOf: paths.profilesFile) else { return [] }
        return try Self.decoder.decode([ProxyProfile].self, from: data)
    }

    func saveProfiles(_ profiles: [ProxyProfile]) throws {
        try paths.ensureDirectories()
        let data = try Self.encoder.encode(profiles)
        try writePrivately(data, to: paths.profilesFile)
    }

    func loadPreferences() -> Preferences {
        guard let data = try? Data(contentsOf: paths.preferencesFile),
              let preferences = try? Self.decoder.decode(Preferences.self, from: data)
        else { return Preferences() }
        return preferences
    }

    func savePreferences(_ preferences: Preferences) throws {
        try paths.ensureDirectories()
        let data = try Self.encoder.encode(preferences)
        try writePrivately(data, to: paths.preferencesFile)
    }

    /// Renders the profile and writes its `3proxy.cfg`, returning the path written.
    @discardableResult
    func writeConfig(for profile: ProxyProfile, nameserverOverride: String? = nil) throws -> URL {
        try paths.ensureDirectories()
        let renderer = ConfigRenderer(paths: .init(
            logFile: paths.logFile(for: profile).path(percentEncoded: false),
            pidFile: paths.pidFile(for: profile).path(percentEncoded: false)
        ), nameserverOverride: nameserverOverride)
        let url = paths.configFile(for: profile)
        try writePrivately(Data(renderer.render(profile).utf8), to: url)
        return url
    }

    func renderedConfig(for profile: ProxyProfile, nameserverOverride: String? = nil) -> String {
        ConfigRenderer(paths: .init(
            logFile: paths.logFile(for: profile).path(percentEncoded: false),
            pidFile: paths.pidFile(for: profile).path(percentEncoded: false)
        ), nameserverOverride: nameserverOverride).render(profile)
    }

    private func writePrivately(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
