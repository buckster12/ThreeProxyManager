import Foundation
import Observation

/// Single source of truth for the UI: profiles, preferences, daemon state and the
/// side effects that tie them together (write config → install agent → restart).
@MainActor
@Observable
final class AppState {
    enum Tab: String, CaseIterable, Identifiable, Hashable {
        case upstreams
        case services
        case access
        case global
        case config
        case log

        var id: String { rawValue }

        var title: String {
            switch self {
            case .upstreams: "Parent SOCKS"
            case .services: "Сервисы"
            case .access: "Доступ"
            case .global: "Общие"
            case .config: "Конфиг"
            case .log: "Лог"
            }
        }

        var symbolName: String {
            switch self {
            case .upstreams: "point.3.connected.trianglepath.dotted"
            case .services: "server.rack"
            case .access: "lock.shield"
            case .global: "gearshape"
            case .config: "doc.plaintext"
            case .log: "list.bullet.rectangle"
            }
        }

        /// Hidden unless «экспертный режим» is on: these tabs expose raw 3proxy directives
        /// where a wrong value silently breaks the tunnel. The basics they hide are on the
        /// upstream tab instead — see ``LocalProxyCard``.
        var isExpertOnly: Bool {
            switch self {
            case .upstreams, .log: false
            case .services, .access, .global, .config: true
            }
        }
    }

    /// A transient message shown in the banner under the toolbar.
    struct Notice: Identifiable, Equatable {
        enum Kind: Equatable {
            case info
            case success
            case failure
        }

        let id = UUID()
        var kind: Kind
        var text: String
    }

    // MARK: - Stored state

    var profiles: [ProxyProfile] = []
    var selectedProfileID: UUID?
    var selectedServiceID: UUID?
    var selectedTab: Tab = .upstreams
    var preferences = Preferences()
    var notice: Notice?

    let controller: DaemonController
    let tailer = LogTailer()
    let installer: InstallerModel
    let upstreams = UpstreamsModel()
    let stubResolver = StubResolver()
    let diagnostics = DiagnosticsModel()
    let paths: AppPaths
    private let store: ProfileStore
    private let validator = ConfigValidator()
    private var saveTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    var resolvedBinaryPath: String?
    var binaryVersion: String?

    /// True when nothing on this machine provides 3proxy — the state the install sheet exists for.
    var needsBinary: Bool { resolvedBinaryPath == nil }

    init(paths: AppPaths = .shared) {
        self.paths = paths
        self.store = ProfileStore(paths: paths)
        self.controller = DaemonController(paths: paths)
        self.installer = InstallerModel(paths: paths)
        load()
        installer.onInstalled = { [weak self] path in
            guard let self else { return }
            // The managed build is found by autodetection, so an override left over from a
            // previous manual install would keep shadowing it.
            preferences.binaryPathOverride = ""
            refreshBinary()
            persistNow()
            notice = Notice(kind: .success, text: "3proxy собран и установлен: \(path)")
        }
    }

    // MARK: - Derived

    var selectedProfile: ProxyProfile? {
        guard let selectedProfileID else { return nil }
        return profiles.first { $0.id == selectedProfileID }
    }

    /// Binding-friendly access to the selected profile. Writes go straight back into the
    /// array and schedule a debounced save.
    var selectedProfileBinding: ProxyProfile {
        get { selectedProfile ?? ProxyProfile() }
        set { update(newValue) }
    }

    var selectedService: ProxyService? {
        guard let selectedServiceID else { return nil }
        return selectedProfile?.services.first { $0.id == selectedServiceID }
    }

    /// Bindable proxy for the controller's supervision mode, so the toolbar picker also
    /// persists the choice.
    var runMode: RunMode {
        get { controller.runMode }
        set {
            guard controller.runMode != newValue else { return }
            controller.runMode = newValue
            preferences.runMode = newValue
            persistNow()
            Task { await refreshStatus() }
        }
    }

    /// Tabs the sidebar shows in the current mode.
    var visibleTabs: [Tab] {
        preferences.isExpertMode ? Tab.allCases : Tab.allCases.filter { !$0.isExpertOnly }
    }

    /// Keeps the sidebar selection on a tab that still exists after the mode changes.
    func normalizeSelectedTab() {
        guard !visibleTabs.contains(selectedTab) else { return }
        selectedTab = .upstreams
    }

    var issues: [ValidationIssue] {
        guard let profile = selectedProfile else { return [] }
        return validator.validate(profile, binaryPath: resolvedBinaryPath)
    }

    var renderedConfig: String {
        guard let profile = selectedProfile else { return "" }
        return store.renderedConfig(for: profile, nameserverOverride: activeNameserverOverride)
    }

    /// Address of the local stub to write as `nserver`, or nil to keep the profile's own.
    ///
    /// Three things have to line up: the user wants it, the listener is up, and every
    /// upstream in use resolves remotely. The last one is not a preference — with a plain
    /// `socks5` parent 3proxy connects to the address it resolved, so a placeholder would
    /// break every request.
    var activeNameserverOverride: String? {
        guard preferences.keepsDNSLocal,
              let profile = selectedProfile,
              profile.upstreamsResolveRemotely
        else { return nil }
        return stubResolver.nameserver
    }

    /// Why the stub is not in use, when the user asked for it — worth saying out loud,
    /// because the difference is invisible in the UI and visible only in a packet capture.
    var dnsLeakWarning: String? {
        guard preferences.keepsDNSLocal, let profile = selectedProfile else { return nil }
        if !profile.upstreamsResolveRemotely {
            return "Апстрим не резолвит имена на своей стороне (тип без «+»), поэтому имена "
                + "приходится резолвить здесь и они уходят в открытый DNS."
        }
        if stubResolver.nameserver == nil {
            return "Локальный резолвер не поднялся"
                + (stubResolver.lastError.map { ": \($0)" } ?? "") + " — имена уходят в открытый DNS."
        }
        return nil
    }

    /// True when the running daemon was given a config that no longer matches the profile.
    ///
    /// 3proxy reads its file once, at startup; every edit after that changes only what the
    /// app shows. Nothing in the UI used to say so, which turned «выбрал другой апстрим и
    /// ничего не изменилось» into an hour of debugging more than once.
    var isConfigStale: Bool {
        guard controller.status.isRunning, let url = configURL else { return false }
        guard let onDisk = try? String(contentsOf: url, encoding: .utf8) else { return true }
        return ConfigRenderer.directives(of: onDisk) != ConfigRenderer.directives(of: renderedConfig)
    }

    var configURL: URL? { selectedProfile.map { paths.configFile(for: $0) } }
    var logURL: URL? { selectedProfile.map { paths.currentLogFile(for: $0) } }
    var programLogURL: URL? { selectedProfile.map { paths.programLogFile(for: $0) } }

    // MARK: - Loading and saving

    func load() {
        do {
            profiles = try store.loadProfiles()
        } catch {
            profiles = []
            notice = Notice(kind: .failure, text: "Не удалось прочитать профили: \(error.localizedDescription)")
        }
        preferences = store.loadPreferences()
        controller.runMode = preferences.runMode
        if profiles.isEmpty {
            profiles = [.starter()]
            persistNow()
        }
        selectedProfileID = preferences.activeProfileID.flatMap { id in
            profiles.contains { $0.id == id } ? id : nil
        } ?? profiles.first?.id
        selectedServiceID = selectedProfile?.services.first?.id
        normalizeSelectedTab()
        stubResolver.start()
        refreshBinary()
    }

    func update(_ profile: ProxyProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var updated = profile
        updated.updatedAt = Date()
        guard profiles[index] != updated else { return }
        profiles[index] = updated
        scheduleSave()
    }

    /// Called from the UI whenever `profiles` is mutated through a binding.
    func markProfilesChanged() {
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            persistNow()
            if preferences.applyAutomatically, controller.status.isRunning {
                await applyAndRestart(silent: true)
            }
        }
    }

    func persistNow() {
        preferences.activeProfileID = selectedProfileID
        do {
            try store.saveProfiles(profiles)
            try store.savePreferences(preferences)
        } catch {
            notice = Notice(kind: .failure, text: "Не удалось сохранить: \(error.localizedDescription)")
        }
    }

    /// Stamps the selected profile so the generated config carries the edit time.
    private func touchTimestamp() {
        guard let index = profiles.firstIndex(where: { $0.id == selectedProfileID }) else { return }
        profiles[index].updatedAt = Date()
    }

    func refreshBinary() {
        resolvedBinaryPath = BinaryLocator.resolve(
            override: preferences.binaryPathOverride.isEmpty ? nil : preferences.binaryPathOverride,
            paths: paths
        )
        guard let path = resolvedBinaryPath else {
            binaryVersion = nil
            return
        }
        Task { [weak self] in
            let version = await BinaryLocator.version(of: path)
            self?.binaryVersion = version
        }
    }

    // MARK: - Profiles

    func addProfile() {
        var profile = ProxyProfile.starter()
        profile.id = UUID()
        profile.name = uniqueName(base: "Новый профиль")
        profile.services = profile.services.map { service in
            var copy = service
            copy.id = UUID()
            return copy
        }
        profiles.append(profile)
        selectedProfileID = profile.id
        selectedServiceID = profile.services.first?.id
        persistNow()
    }

    func duplicateSelectedProfile() {
        guard let source = selectedProfile else { return }
        var copy = source
        copy.id = UUID()
        copy.name = uniqueName(base: source.name + " (копия)")
        copy.services = source.services.map { service in
            var new = service
            new.id = UUID()
            new.rules = service.rules.map { rule in
                var newRule = rule
                newRule.id = UUID()
                return newRule
            }
            return new
        }
        profiles.append(copy)
        selectedProfileID = copy.id
        persistNow()
    }

    func deleteProfile(_ profile: ProxyProfile) {
        Task { await controller.forget(profile: profile) }
        try? FileManager.default.removeItem(at: paths.configFile(for: profile))
        profiles.removeAll { $0.id == profile.id }
        if selectedProfileID == profile.id {
            selectedProfileID = profiles.first?.id
            selectedServiceID = selectedProfile?.services.first?.id
        }
        persistNow()
    }

    private func uniqueName(base: String) -> String {
        var candidate = base
        var counter = 2
        while profiles.contains(where: { $0.name == candidate }) {
            candidate = "\(base) \(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: - Services

    func addService(kind: ServiceKind) {
        guard var profile = selectedProfile else { return }
        var service = ProxyService.makeDefault(kind: kind)
        service.port = firstFreePort(startingAt: kind.defaultPort, in: profile)
        service.name = "\(kind.displayName) :\(service.port)"
        service.authMethods = [.iponly]
        service.rules = [AccessRule(action: .allow, sources: "127.0.0.1")]
        profile.services.append(service)
        update(profile)
        selectedServiceID = service.id
    }

    func deleteService(_ service: ProxyService) {
        guard var profile = selectedProfile else { return }
        profile.services.removeAll { $0.id == service.id }
        update(profile)
        if selectedServiceID == service.id {
            selectedServiceID = profile.services.first?.id
        }
    }

    func duplicateService(_ service: ProxyService) {
        guard var profile = selectedProfile else { return }
        var copy = service
        copy.id = UUID()
        copy.port = firstFreePort(startingAt: service.port + 1, in: profile)
        copy.name = "\(service.displayName) (копия)"
        copy.rules = service.rules.map { rule in
            var newRule = rule
            newRule.id = UUID()
            return newRule
        }
        profile.services.append(copy)
        update(profile)
        selectedServiceID = copy.id
    }

    private func firstFreePort(startingAt port: Int, in profile: ProxyProfile) -> Int {
        var candidate = max(1, min(port, 65_535))
        let used = Set(profile.services.map(\.port))
        while used.contains(candidate), candidate < 65_535 {
            candidate += 1
        }
        return candidate
    }

    // MARK: - Upstream proxies

    /// Where a pasted upstream goes: the selected service, else the first SOCKS service, else
    /// the first enabled one. Upstreams live on a service, so something has to own them.
    var upstreamTargetService: ProxyService? {
        if let selectedService { return selectedService }
        guard let profile = selectedProfile else { return nil }
        return profile.enabledServices.first { $0.kind == .socks } ?? profile.enabledServices.first
    }

    /// Appends pasted upstreams to one service and reports what happened.
    func addUpstreams(_ parents: [ParentProxy], to serviceID: UUID) {
        guard !parents.isEmpty,
              var profile = selectedProfile,
              let index = profile.services.firstIndex(where: { $0.id == serviceID })
        else { return }
        profile.services[index].parents.append(contentsOf: parents)
        // The first upstream a service ever gets becomes the active one: otherwise the list
        // would fill up while the config still had nothing to chain through.
        if profile.services[index].activeParentID == nil {
            profile.services[index].activeParentID = parents.first?.id
        }
        update(profile)
        let label = profile.services[index].displayName
        notice = Notice(kind: .success,
                        text: "Добавлено апстримов: \(parents.count) — в «\(label)».")
    }

    // MARK: - Browser

    /// The service Brave is pointed at, or nil when there is nothing usable.
    ///
    /// It must be the service the upstreams belong to, not merely the first SOCKS in the
    /// profile. The starter profile ships an HTTP proxy *and* a SOCKS, the upstream lands
    /// on whichever one is selected, and picking the browser's target independently sent
    /// Brave to the other one — which, having no `parent`, renders as `deny *` and loads
    /// nothing, while the upstream list stayed green because its probe goes straight to
    /// the proxy and never touches 3proxy.
    var braveLaunchTarget: ProxyService? {
        guard Browser.brave.installedURL != nil, let profile = selectedProfile else { return nil }
        return BrowserLauncher.launchService(in: profile, owner: upstreamTargetService)
    }

    var braveHelp: String {
        guard Browser.brave.installedURL != nil else { return "Brave не установлен." }
        guard let service = braveLaunchTarget else {
            return "Нет включённого HTTP- или SOCKS-сервиса для браузера."
        }
        guard service.activeParent != nil else {
            return "У сервиса «\(service.displayName)» нет апстрима — наружу ничего не пойдёт."
        }
        return "Запустить Brave через \(service.displayName) (\(service.listenDescription)) в отдельном профиле."
    }

    func launchBrowser(_ browser: Browser = .brave) async {
        guard let service = braveLaunchTarget else {
            notice = Notice(kind: .failure, text: BrowserLaunchError.noUsableService.localizedDescription)
            return
        }
        // Without a parent the service renders as `deny *`, so the browser would open onto a
        // proxy that refuses everything. Saying so beats a window that silently loads nothing.
        guard service.activeParent != nil else {
            notice = Notice(kind: .failure,
                            text: "У сервиса «\(service.displayName)» нет апстрима: конфиг для него — только deny *, "
                                + "и браузер ничего не загрузит. Добавьте SOCKS на вкладке «Parent SOCKS».")
            return
        }
        do {
            try await BrowserLauncher(paths: paths).launch(
                browser,
                service: service,
                forceRemoteDNS: preferences.forceRemoteDNS,
                clearsData: preferences.clearsBrowserDataOnLaunch,
                opensLeakTest: preferences.opensLeakTestOnLaunch
            )
            notice = Notice(kind: .success,
                            text: "\(browser.name) запущен через \(service.displayName) (\(service.listenDescription)).")
        } catch {
            notice = Notice(kind: .failure, text: error.localizedDescription)
        }
    }

    // MARK: - Diagnostics

    func runDiagnostics() async {
        // The basic-mode user has no password unless they set one, and the probe needs it to
        // get past `auth strong` exactly as the browser would.
        let credentials = selectedService.map(\.requiresCredentials) == true
            ? selectedProfile?.enabledUsers.first.map { (user: $0.username, password: $0.secret) }
            : nil
        await diagnostics.run(.init(
            binaryPath: resolvedBinaryPath,
            isDaemonRunning: controller.status.isRunning,
            listeningPorts: controller.status.listeningPorts,
            isConfigStale: isConfigStale,
            service: upstreamTargetService,
            proxyCredentials: credentials,
            nameserverIsLocal: activeNameserverOverride != nil,
            dnsWarning: dnsLeakWarning
        ))
    }

    /// Plain-text report, for pasting into a message from the machine where it broke.
    var diagnosticsReport: String {
        var lines = ["ThreeProxyManager — диагностика"]
        if let summary = diagnostics.summary { lines.append(summary) }
        lines.append("")
        for step in diagnostics.steps {
            let mark: String
            switch step.outcome {
            case .ok: mark = "[ок]"
            case .warning: mark = "[!]"
            case .failed: mark = "[×]"
            case .skipped: mark = "[–]"
            }
            lines.append("\(mark) \(step.title): \(step.outcome.detail)")
            if let advice = step.advice { lines.append("      \(advice)") }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Daemon actions

    var canStart: Bool { resolvedBinaryPath != nil && selectedProfile != nil && !issues.hasErrors }

    @discardableResult
    func applyConfig(silent: Bool = false) -> Bool {
        guard let profile = selectedProfile else { return false }
        let found = issues
        if found.hasErrors {
            notice = Notice(kind: .failure, text: DaemonError.configInvalid(found).localizedDescription)
            return false
        }
        do {
            touchTimestamp()
            let url = try store.writeConfig(for: selectedProfile ?? profile,
                                            nameserverOverride: activeNameserverOverride)
            controller.programLog(for: profile).write("Конфиг записан")
            if !silent {
                notice = Notice(kind: .success, text: "Конфиг записан: \(url.path(percentEncoded: false))")
            }
            return true
        } catch {
            notice = Notice(kind: .failure, text: "Не удалось записать конфиг: \(error.localizedDescription)")
            return false
        }
    }

    func start() async {
        guard let profile = selectedProfile, let binary = resolvedBinaryPath else {
            notice = Notice(kind: .failure, text: DaemonError.binaryNotFound.localizedDescription)
            return
        }
        guard applyConfig(silent: true) else { return }
        do {
            try await controller.start(profile: profile, binaryPath: binary, preferences: preferences)
            notice = Notice(kind: .success, text: "Профиль «\(profile.name)» запущен.")
        } catch {
            notice = Notice(kind: .failure, text: error.localizedDescription)
        }
    }

    func stop() async {
        guard let profile = selectedProfile else { return }
        do {
            try await controller.stop(profile: profile)
            notice = Notice(kind: .info, text: "Профиль «\(profile.name)» остановлен.")
        } catch {
            notice = Notice(kind: .failure, text: error.localizedDescription)
        }
    }

    func applyAndRestart(silent: Bool = false) async {
        guard let profile = selectedProfile, let binary = resolvedBinaryPath else { return }
        guard applyConfig(silent: true) else { return }
        do {
            try await controller.restart(profile: profile, binaryPath: binary, preferences: preferences)
            if !silent {
                notice = Notice(kind: .success, text: "Конфиг применён, 3proxy перезапущен.")
            }
        } catch {
            notice = Notice(kind: .failure, text: error.localizedDescription)
        }
    }

    func toggleRunning() async {
        if controller.status.isRunning {
            await stop()
        } else {
            await start()
        }
    }

    func refreshStatus() async {
        guard let profile = selectedProfile, !controller.isTransitioning else { return }
        await controller.refresh(profile: profile)
    }

    /// Polls status while the app is open; 3proxy can die on its own and the UI should notice.
    func startPolling(interval: Duration = .seconds(4)) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - Import and export

    func importConfig(from url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let name = uniqueName(base: url.deletingPathExtension().lastPathComponent)
            let result = ConfigParser().parse(text, name: name)
            profiles.append(result.profile)
            selectedProfileID = result.profile.id
            selectedServiceID = result.profile.services.first?.id
            persistNow()
            if result.warnings.isEmpty {
                notice = Notice(kind: .success, text: "Импортировано сервисов: \(result.profile.services.count).")
            } else {
                notice = Notice(kind: .info, text: "Импорт с замечаниями: " + result.warnings.joined(separator: " "))
            }
        } catch {
            notice = Notice(kind: .failure, text: "Не удалось прочитать файл: \(error.localizedDescription)")
        }
    }

    func exportConfig(to url: URL) {
        do {
            try Data(renderedConfig.utf8).write(to: url, options: .atomic)
            notice = Notice(kind: .success, text: "Конфиг сохранён: \(url.lastPathComponent)")
        } catch {
            notice = Notice(kind: .failure, text: "Не удалось сохранить: \(error.localizedDescription)")
        }
    }

    func followLog() {
        guard let logURL else { return }
        tailer.follow(logURL)
    }
}
