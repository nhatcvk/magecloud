import AppKit
import Foundation
import Observation
import UserNotifications

@Observable
final class LiveTunnel: Identifiable {
    let endpoint: Endpoint
    let accountID: String
    var phase: LinkPhase = .connecting
    var since = Date()
    /// Everything the CLI said before it gave up (several lines, secrets removed). The phase carries the one-line reason.
    var failureDetail: String?
    @ObservationIgnored var process: Process?

    init(endpoint: Endpoint, accountID: String) {
        self.endpoint = endpoint
        self.accountID = accountID
    }
    var id: String { endpoint.id }
}

@Observable
final class LiveMCP: Identifiable {
    let endpointID: String
    let port: Int
    let readOnly: Bool
    /// The server's own log file (written by mariadb-mcp, not by this app).
    let logPath: String
    var phase: LinkPhase = .connecting
    /// When the server began to answer; with the log file's last change, this is how idleness is measured.
    var since = Date()
    /// The last lines the server wrote before it stopped (secrets removed). The phase carries the one-line reason.
    var failureDetail: String?
    @ObservationIgnored var process: Process?

    init(endpointID: String, port: Int, readOnly: Bool, logPath: String) {
        self.endpointID = endpointID
        self.port = port
        self.readOnly = readOnly
        self.logPath = logPath
    }
    var id: String { endpointID }
    var mode: MCPMode { readOnly ? .readOnly : .readWrite }
    var url: String { "http://127.0.0.1:\(port)/mcp" }
}

struct AuditEntry: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

enum SidebarItem: Hashable {
    case project(String)
    case environment(String, String)     // project id, environment id
    case activity
}

@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    var registry = Registry()
    var cli: MagentoCLI?
    var status: [String: AccountStatus] = [:]
    var tunnels: [String: LiveTunnel] = [:]
    var mcps: [String: LiveMCP] = [:]
    var external: [ExternalTunnel] = []
    /// Processes of our own tunnels that were told to stop. The CLI's tunnel list still names them for a moment,
    /// and without this a card would go back to "Connected" between "Closing…" and "Not connected".
    private var stoppedPIDs: Set<Int32> = []
    /// "project/env" -> service names. Kept in the registry so pages fill in without asking the server again.
    var relationships: [String: [String]] {
        get { registry.services ?? [:] }
        set { registry.services = newValue; save() }
    }
    var busy: Set<String> = []
    var audit: [AuditEntry] = []
    /// Choosing anything in the sidebar leaves the connection details.
    var selection: SidebarItem? {
        didSet {
            detail = nil
            // Remembered, so the next launch opens on the same project.
            var id: String?
            switch selection {
            case .project(let p), .environment(let p, _): id = p
            default: break
            }
            if let id, registry.settings.lastProject != id { registry.settings.lastProject = id; save() }
        }
    }

    /// A project to show when none is chosen: the one open last, else the first in the sidebar.
    private var homeProject: String? {
        let listed = registry.accounts.flatMap { sidebarProjects(of: $0.id) }.map(\.id)
        if let last = registry.settings.lastProject, listed.contains(last) { return last }
        return listed.first
    }
    /// Message shown at the top of the main window. Set it through `report`; setting nil dismisses it.
    var banner: String? { didSet { if banner == nil { bannerAction = nil; bannerDetail = nil } } }
    /// What to do about the banner's message, or why it happened. One short sentence.
    var bannerDetail: String?
    /// Button offered with the banner, if any. Cleared together with it.
    var bannerAction: BannerAction?
    /// Account id -> why its project list could not be refreshed. The cached projects are kept.
    var refreshErrors: [String: String] = [:]
    /// "env:<project>" or "rel:<project>/<env>" -> why that list could not be loaded. No entry means the list is what the server said.
    var loadErrors: [String: String] = [:]
    /// Link id -> why a connection could not even be prepared (no saved endpoint exists yet).
    var linkErrors: [String: String] = [:]
    var isRefreshingAll = false
    /// Connection shown in the right pane instead of the selected page.
    var detail: LinkKey?
    /// Account whose "Add Projects" sheet is open.
    var addingProjects: String?
    /// The "which terminal app?" question that is on screen, and what to do once it has closed with an answer.
    var terminalAsk: TerminalAsk?
    @ObservationIgnored private var terminalAnswer: (() -> Void)?
    @ObservationIgnored var openMainWindow: (() -> Void)?
    @ObservationIgnored var openSettingsWindow: (() -> Void)?
    var settingsTab = "general"
    /// Installer of the MariaDB MCP server, shown in Settings.
    let mcpSetup = MCPSetup()
    var settingsAccount: String?

    // Login sheet
    var loginSession: String?
    var loginOutput = ""
    /// Why the sheet opened by itself, e.g. after an expired session.
    var loginNote: String?
    var loginOpened = false
    /// Why the last sign-in attempt ended without success. The sheet stays open to show it.
    var loginError: String?
    var chromeProfiles: [ChromeProfile] = []
    /// Chrome profile directory chosen in the sheet; "" means the default browser.
    var loginProfile = ""
    /// This account has a saved choice that still exists: the sign-in page opens there without asking.
    var loginRemembered = false
    /// Where the sign-in page was last opened in this attempt; nil until it is opened.
    var loginOpenedProfile: String?
    /// Name of the default browser, for the "Default browser" row.
    var loginDefaultBrowser = ""
    var loginURL: URL? {
        guard let r = loginOutput.range(of: "http://127\\.0\\.0\\.1:[0-9]+", options: .regularExpression) else { return nil }
        return URL(string: String(loginOutput[r]))
    }
    @ObservationIgnored private var loginProcess: Process?
    /// What to do again once the sign-in succeeds (the connection that found the session expired).
    @ObservationIgnored private var afterLogin: [@MainActor () async -> Void] = []
    /// Connection attempts in flight, by link id, so they can be cancelled.
    @ObservationIgnored private var connectTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var endpointError: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    /// Watches this app from outside and closes what it left behind if it dies without quitting.
    @ObservationIgnored private var watchdog: Process?
    @ObservationIgnored private var signalSources: [DispatchSourceSignal] = []
    /// MCP endpoint id -> checks in a row that found no open tunnel under it.
    @ObservationIgnored private var mcpWithoutTunnel: [String: Int] = [:]

    // MARK: Storage

    private var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MagentoCloudUI", isDirectory: true)
    }
    private var registryURL: URL { supportDir.appendingPathComponent("registry.json") }
    private var auditURL: URL { supportDir.appendingPathComponent("audit.log") }
    private var runtimeURL: URL { supportDir.appendingPathComponent("runtime.json") }
    /// The same list in a form a shell script can read, for the watchdog.
    private var watchURL: URL { supportDir.appendingPathComponent("watch.pids") }

    private func load() {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let data = try? Data(contentsOf: registryURL), let reg = try? JSONDecoder().decode(Registry.self, from: data) {
            registry = reg
        }
        // Registries from before projects were chosen for the sidebar: keep the ones already in use, leave the rest to "Add Project…".
        if !registry.projects.isEmpty, registry.projects.allSatisfy({ $0.inSidebar == nil }) {
            let used = Set(registry.endpoints.map(\.projectID))
            for i in registry.projects.indices {
                registry.projects[i].inSidebar = used.contains(registry.projects[i].id) || !registry.projects[i].alias.isEmpty
            }
        }
        if registry.settings.mcpDirectory.isEmpty {
            // A server this app installed earlier.
            let guesses = [MCPSource.managedDirectory.path]
            if let found = guesses.first(where: { MCPFolderState.of($0) == .ready }) { registry.settings.mcpDirectory = found }
        }
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(registry) else { return }
        try? data.write(to: registryURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registryURL.path)
    }

    func log(_ text: String) {
        let clean = Redact.secrets(text)
        let entry = AuditEntry(date: Date(), text: clean)
        audit.insert(entry, at: 0)
        if audit.count > 300 { audit.removeLast(audit.count - 300) }
        let line = ISO8601DateFormatter().string(from: entry.date) + "  " + clean + "\n"
        if let handle = try? FileHandle(forWritingTo: auditURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: auditURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: auditURL.path)
        }
    }

    // MARK: Messages

    /// True while the main window is on screen, i.e. while the banner can be seen.
    var mainWindowVisible: Bool {
        NSApp.windows.contains {
            $0.isVisible && $0.canBecomeMain && $0.frame.width > 400
                && !($0.identifier?.rawValue ?? "").lowercased().contains("settings")
        }
    }

    func showMainWindow() {
        if !mainWindowVisible { openMainWindow?() }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Shows a message in the banner, with an optional button. When the main window is closed it also goes out as a system notification.
    /// `title` says what happened in a few words; `detail` is one short sentence on why or what to do. Raw CLI output belongs in the log.
    func report(_ title: String, _ detail: String? = nil, action: BannerAction? = nil) {
        let clean = Redact.secrets(title)
        let more = detail.map(Redact.secrets)
        banner = clean
        bannerDetail = more
        bannerAction = action
        notifyIfHidden(clean, more ?? "", action: action)
    }

    /// `action` is where a click on the notification leads; without one the click shows the main window.
    private func notifyIfHidden(_ title: String, _ body: String, action: BannerAction? = nil) {
        if !mainWindowVisible { SystemNotice.post(title: title, body: body, action: action) }
    }

    /// A system notification was clicked: bring the app up and go where the message points.
    func open(_ action: BannerAction?) {
        showMainWindow()
        guard let action else { return }
        // The account or connection may have been removed since the notification was posted.
        switch action {
        case .signIn(let account), .refreshAccount(let account), .signInAndConnect(let account, _):
            guard self.account(account) != nil else { return }
        default: break
        }
        // Signed in again since then: there is nothing left to ask for.
        if case .signIn(let account) = action, status[account]?.isSignedIn == true { return }
        perform(action)
        if case .openSettings = action { openSettingsWindow?() }
    }

    /// Sign in again when that is what the trouble was, otherwise ask the CLI again.
    private func accountAction(_ id: String, reason: String) -> BannerAction {
        Plain.sessionExpired(reason) ? .signIn(account: id) : .refreshAccount(id)
    }

    /// Runs a banner button and dismisses the banner.
    /// `.openSettings` only selects the tab here: the view also has to call its `openSettings` environment action.
    func perform(_ action: BannerAction) {
        banner = nil
        switch action {
        case .openSettings(let tab): settingsTab = tab
        case .signIn(let account): beginLogin(account)
        case .refreshAccount(let account): Task { await refreshAccount(account) }
        case .recheckCLI: recheckCLI()
        case .showDetail(let key): detail = key
        case .signInAndConnect(let account, let key):
            detail = key
            let ep = registry.endpoints.first {
                $0.projectID == key.projectID && $0.environmentID == key.environmentID && $0.relationship == key.relationship
            }
            if status[account]?.isSignedIn == true {
                // Already signed in again elsewhere: only the connection is left to do.
                if let ep { Task { await connect(ep) } }
            } else {
                beginLogin(account, note: expiredNote(account)) { [weak self] in
                    if let ep { await self?.connect(ep) }
                }
            }
        }
    }

    // MARK: Lifecycle

    /// Looks for the CLI again, e.g. after it was installed while the app is running. True when it is there.
    @discardableResult
    func recheckCLI() -> Bool {
        let found = MagentoCLI.locate()
        let changed = found?.executable != cli?.executable
        cli = found
        if let found, changed {
            log("Using the magento-cloud CLI at \(found.executable)")
            Task { await refreshAllAccounts() }
        }
        return found != nil
    }

    func start() {
        guard !started else { return }
        started = true
        load()
        if selection == nil { selection = homeProject.map { .project($0) } }
        SystemNotice.prepare()
        cli = MagentoCLI.locate()
        reapOrphans()
        startWatchdog()
        quitOnSignals()
        discoverSessions()
        refreshExternal()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            Task { @MainActor in AppState.shared.refreshExternal() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let s = AppState.shared
                if s.registry.settings.closeOnSleep, !s.tunnels.isEmpty {
                    s.log("Mac going to sleep: closing all connections")
                    s.closeAllManaged()
                }
            }
        }
        Task {
            await refreshAllAccounts()
            await runLaunchArguments()
        }
    }

    /// `--project <id>` opens a project; `--connect <env>` also connects its database; `--mcp` then starts MCP.
    /// Production still asks for confirmation.
    private func runLaunchArguments() async {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        // `--sign-in <account>` opens the sign-in sheet for that account.
        if let id = value("--sign-in"), account(id) != nil { beginLogin(id) }
        // `--settings <tab>` opens Settings on that tab ("general", "mcp", "accounts").
        if let tab = value("--settings") {
            settingsTab = tab
            openSettingsWindow?()
        }
        guard let pid = value("--project"), project(pid) != nil else { return }
        addToSidebar([pid])
        selection = value("--env").map { .environment(pid, $0) } ?? .project(pid)
        if let envID = value("--detail") { detail = LinkKey(projectID: pid, environmentID: envID, relationship: "database") }
        guard let envID = value("--connect") else { return }
        await loadEnvironments(pid)
        guard let env = registry.environments[pid]?.first(where: { $0.id == envID }) else { return }
        await connect(project: pid, env: env)
        if args.contains("--mcp"), let ep = endpoints(project: pid, environment: envID).first(where: { $0.relationship == "database" }) {
            await startMCP(ep)
        }
    }

    /// Called on quit. Synchronous so nothing it means to stop outlives the app.
    /// MCP servers and a sign-in in progress always stop. Open tunnels stop too unless the user chose to keep them:
    /// those stay in the CLI's own list and show up at the next launch like tunnels opened from a terminal.
    func shutdown() {
        let keepTunnels = !registry.settings.closesOnExit
        var roots: [Int32] = []
        if let p = loginProcess, p.isRunning { roots.append(p.processIdentifier) }
        loginProcess = nil
        for m in mcps.values { if let p = m.process, p.isRunning { roots.append(p.processIdentifier) } }
        var kept = 0
        for t in tunnels.values {
            guard let p = t.process, p.isRunning else { continue }
            if keepTunnels, t.phase == .open { kept += 1 } else { roots.append(p.processIdentifier) }
        }
        Shell.stopTreesNow(roots)
        if kept > 0 { log("Quit: \(kept) open tunnel\(kept == 1 ? "" : "s") left running, as chosen in Settings") }
        mcps.removeAll()
        tunnels.removeAll()
        writeRuntime()
    }

    /// `kill`, a closing terminal or a logout that does not go through the menu: quit the normal way, so `shutdown` runs.
    private func quitOnSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            // An empty handler, not SIG_IGN: an ignored signal is inherited by every program the app starts, and they must still stop on SIGTERM.
            signal(sig) { _ in }
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { AppDelegate.quitsWithoutAsking = true; NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    /// A force-quit or a crash runs none of this app's code. A small shell process waits for the app to disappear,
    /// then stops what `watch.pids` lists: MCP servers always, tunnels when Settings says so. After a normal quit the list is gone.
    private func startWatchdog() {
        let script = """
        app="$1"; list="$2"
        while kill -0 "$app" 2>/dev/null; do sleep 2; done
        [ -f "$list" ] || exit 0
        tree() { for c in $(/usr/bin/pgrep -P "$1"); do tree "$c"; done; echo "$1"; }
        all=""
        while read -r pid port mark; do
          case "$pid$port" in ""|*[!0-9]*) continue;; esac
          cmd=$(/bin/ps -o command= -p "$pid" 2>/dev/null) || continue
          case "$cmd" in *"$mark"*"$port"*) all="$all $(tree "$pid")";; esac
        done < "$list"
        [ -n "$all" ] && kill -TERM $all 2>/dev/null
        sleep 3
        for p in $all; do kill -KILL "$p" 2>/dev/null; done
        rm -f "$list"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "mcui-watchdog", String(ProcessInfo.processInfo.processIdentifier), watchURL.path]
        p.environment = ["PATH": "/usr/bin:/bin"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { watchdog = p } else { log("The crash watchdog could not be started") }
    }

    private func discoverSessions() {
        let dir = NSHomeDirectory() + "/.magento-cloud/.session"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        let hidden = Set(registry.hiddenSessions ?? [])
        for name in names where name.hasPrefix("sess-cli-") {
            let id = String(name.dropFirst("sess-cli-".count))
            guard Validate.sessionID(id), !hidden.contains(id), !registry.accounts.contains(where: { $0.id == id }) else { continue }
            registry.accounts.append(Account(id: id, label: ""))
        }
        save()
    }

    // MARK: Runtime bookkeeping (so a crash never leaves tunnels behind)

    /// `kind` is "tunnel" or "mcp"; nil in files written before it existed.
    private struct RuntimeRecord: Codable {
        var pid: Int32; var port: Int; var kind: String?
        /// What the command line of the process must say for it to be the one this app started.
        var marker: String { kind == "mcp" ? "server.py" : "tunnel:single" }
    }

    /// Writes down what is running, for the next launch (`reapOrphans`) and for the watchdog. Call it again when the exit setting changes.
    func writeRuntime() {
        var records: [RuntimeRecord] = []
        for t in tunnels.values { if let p = t.process, p.isRunning { records.append(.init(pid: p.processIdentifier, port: t.endpoint.localPort, kind: "tunnel")) } }
        for m in mcps.values { if let p = m.process, p.isRunning { records.append(.init(pid: p.processIdentifier, port: m.port, kind: "mcp")) } }
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: runtimeURL, options: .atomic) }
        // What the watchdog stops if the app dies: MCP servers always, tunnels only when they are to close on exit.
        let closeTunnels = registry.settings.closesOnExit
        let lines = records.filter { $0.kind == "mcp" || closeTunnels }.map { "\($0.pid) \($0.port) \($0.marker)\n" }
        if lines.isEmpty {
            try? FileManager.default.removeItem(at: watchURL)
        } else {
            try? Data(lines.joined().utf8).write(to: watchURL, options: .atomic)
        }
    }

    /// What a previous run left behind (it crashed and the watchdog did not get to it). Tunnels the user chose to keep are left alone.
    private func reapOrphans() {
        defer {
            try? FileManager.default.removeItem(at: runtimeURL)
            try? FileManager.default.removeItem(at: watchURL)
        }
        guard let data = try? Data(contentsOf: runtimeURL),
              let records = try? JSONDecoder().decode([RuntimeRecord].self, from: data) else { return }
        for r in records where Shell.isAlive(r.pid) {
            if r.kind == "tunnel", !registry.settings.closesOnExit { continue }
            // Only stop it if it is still the process we started: its command line names our command and our port.
            let command = Shell.commandLine(of: r.pid)
            if command.contains(String(r.port)), r.kind == nil || command.contains(r.marker) {
                Shell.stopTree(r.pid)
                log("Cleaned up a leftover process on port \(r.port) from a previous run")
            }
        }
    }

    // MARK: Lookups

    func account(_ id: String) -> Account? { registry.accounts.first { $0.id == id } }
    func accountName(_ id: String) -> String { account(id)?.displayName ?? id }

    /// Services to show for an environment: what the server reported, plus anything saved or open, plus the database.
    func services(project: String, env: String) -> [String] {
        var names = Set(relationships["\(project)/\(env)"] ?? [])
        names.insert("database")
        for ep in registry.endpoints where ep.projectID == project && ep.environmentID == env { names.insert(ep.relationship) }
        for t in external where t.projectID == project && t.environmentID == env { names.insert(t.relationship) }
        let order: [ServiceKind] = [.database, .cache, .search, .other]
        return names.sorted {
            let a = order.firstIndex(of: ServiceKind($0)) ?? 9, b = order.firstIndex(of: ServiceKind($1)) ?? 9
            return a != b ? a < b : $0 < $1
        }
    }

    func servicesLoaded(project: String, env: String) -> Bool { relationships["\(project)/\(env)"] != nil }

    func envInfo(project: String, env: String) -> EnvInfo {
        registry.environments[project]?.first { $0.id == env }
            ?? EnvInfo(id: env, title: env, status: "", type: environmentType(project: project, env: env))
    }

    func cliPrefix(project: String) -> String {
        let session = self.project(project)?.accountID ?? "default"
        return session == "default" ? "magento-cloud" : "MAGENTO_CLOUD_CLI_SESSION_ID=\(session) magento-cloud"
    }

    func claudeAddCommand(_ ep: Endpoint) -> String {
        "claude mcp add --transport http --scope local \(mcpName(ep)) http://127.0.0.1:\(ep.mcpPort)/mcp"
    }

    /// Everything the UI needs to know about one service of one environment.
    struct LinkState {
        var endpoint: Endpoint?
        var phase: LinkPhase?
        var port: Int?
        var external: ExternalTunnel?
        var mcp: LiveMCP?
        /// The full reason of a failed tunnel (may be several lines); `failure` is its one-line form.
        var failureDetail: String? = nil
        /// The MCP server's own log file, when this is a database with a known mariadb-mcp folder.
        var mcpLogPath: String? = nil

        var isOn: Bool { phase == .open || phase == .connecting }
        /// Still being opened: `cancelConnect` applies.
        var isConnecting: Bool { phase == .connecting }
        var failure: String? { if case .failed(let r) = phase { return r }; return nil }
        /// Access mode of the MCP server while it is running or starting; nil when there is none.
        var mcpMode: MCPMode? {
            guard let mcp, mcp.phase == .open || mcp.phase == .connecting else { return nil }
            return mcp.mode
        }
        /// A running MCP server accepts writes: draw the "RW" badge.
        var mcpIsWritable: Bool { mcpMode == .readWrite }
        /// One-line reason of a crashed or unstartable MCP server.
        var mcpFailure: String? { if case .failed(let r) = mcp?.phase { return r }; return nil }
        /// The last lines the MCP server wrote before it stopped.
        var mcpFailureDetail: String? { mcpFailure == nil ? nil : (mcp?.failureDetail ?? mcpFailure) }
    }

    func link(project: String, env: String, relationship: String) -> LinkState {
        let ep = registry.endpoints.first { $0.projectID == project && $0.environmentID == env && $0.relationship == relationship }
        let log = ep.flatMap { mcpLogPath($0) }
        let ext = external.first { $0.projectID == project && $0.environmentID == env && $0.relationship == relationship }
        // A failed attempt of ours does not hide a tunnel that was since opened from a terminal.
        if let ep, let t = tunnels[ep.id], !(t.phase.isFailed && ext != nil) {
            return LinkState(endpoint: ep, phase: t.phase, port: t.phase == .open ? ep.localPort : nil, external: nil, mcp: mcps[ep.id],
                             failureDetail: t.phase.isFailed ? t.failureDetail : nil, mcpLogPath: log)
        }
        if let ext {
            return LinkState(endpoint: ep, phase: .open, port: ext.localPort, external: ext, mcp: ep.flatMap { mcps[$0.id] }, mcpLogPath: log)
        }
        let linkID = "\(project)/\(env)/\(relationship)"
        if busy.contains("connect:" + linkID) {
            return LinkState(endpoint: ep, phase: .connecting, port: nil, external: nil, mcp: nil, mcpLogPath: log)
        }
        if let reason = linkErrors[linkID] {
            let line = reason.split(separator: "\n").first.map(String.init) ?? reason
            return LinkState(endpoint: ep, phase: .failed(line), port: nil, external: nil, mcp: nil, failureDetail: reason, mcpLogPath: log)
        }
        return LinkState(endpoint: ep, phase: nil, port: nil, external: nil, mcp: nil, mcpLogPath: log)
    }

    /// Access mode of the MCP server of an endpoint while it is running or starting; nil when there is none.
    func mcpMode(_ endpointID: String) -> MCPMode? {
        guard let mcp = mcps[endpointID], mcp.phase == .open || mcp.phase == .connecting else { return nil }
        return mcp.mode
    }

    /// Where the MCP server of this endpoint writes its log; nil when the mariadb-mcp folder is not set or it is not a database.
    func mcpLogPath(_ ep: Endpoint) -> String? {
        let dir = registry.settings.mcpDirectory
        guard ep.isDatabase, !dir.isEmpty else { return nil }
        return dir + "/" + mcpLogFile(ep)
    }

    private func mcpLogFile(_ ep: Endpoint) -> String {
        "logs/mcui-" + ep.id.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression) + ".log"
    }

    /// Tunnels and MCP servers that stopped with an error, for a Retry list.
    var failedLinks: [FailedLink] {
        var out: [FailedLink] = []
        for t in tunnels.values {
            if case .failed(let reason) = t.phase, externalMatch(t.endpoint) == nil {
                out.append(FailedLink(kind: .tunnel, endpoint: t.endpoint, reason: reason, label: label(for: t.endpoint)))
            }
        }
        for m in mcps.values {
            if case .failed(let reason) = m.phase, let ep = registry.endpoints.first(where: { $0.id == m.endpointID }) {
                out.append(FailedLink(kind: .mcp, endpoint: ep, reason: reason, label: label(for: ep)))
            }
        }
        return out.sorted { $0.label != $1.label ? $0.label < $1.label : $0.id > $1.id }
    }

    /// Tries a failed tunnel or MCP server again. Production still asks for confirmation.
    func retry(_ failed: FailedLink) {
        let ep = registry.endpoints.first { $0.id == failed.endpoint.id } ?? failed.endpoint
        Task {
            switch failed.kind {
            case .tunnel: await connect(ep)
            case .mcp: await startMCP(ep)
            }
        }
    }

    /// Forgets a failure without trying again.
    func dismissFailure(_ failed: FailedLink) {
        switch failed.kind {
        case .tunnel: if tunnels[failed.endpoint.id]?.phase.isFailed == true { tunnels[failed.endpoint.id] = nil }
        case .mcp: if mcps[failed.endpoint.id]?.phase.isFailed == true { mcps[failed.endpoint.id] = nil }
        }
    }

    func setTunnel(project: String, env: EnvInfo, relationship: String, on: Bool) {
        let current = link(project: project, env: env.id, relationship: relationship)
        if on {
            Task { await connect(project: project, env: env, relationship: relationship) }
        } else if let ext = current.external {
            if let ep = current.endpoint { stopMCP(ep.id) }
            closeExternal(ext)
        } else if let ep = current.endpoint {
            disconnect(ep)
        }
        if !on { linkErrors["\(project)/\(env.id)/\(relationship)"] = nil }
    }

    func setMCP(project: String, env: EnvInfo, relationship: String, on: Bool) {
        Task {
            guard let ep = await endpoint(project: project, env: env, relationship: relationship) else { return }
            if on { await startMCP(ep) } else { stopMCP(ep.id) }
        }
    }

    func environmentType(project: String, env: String) -> String {
        if let t = registry.environments[project]?.first(where: { $0.id == env })?.type { return t }
        if let t = registry.endpoints.first(where: { $0.projectID == project && $0.environmentID == env })?.environmentType { return t }
        return env.lowercased().hasPrefix("prod") ? "production" : ""
    }

    func renameAccount(_ id: String, to name: String) {
        guard let i = registry.accounts.firstIndex(where: { $0.id == id }) else { return }
        registry.accounts[i].label = name.trimmingCharacters(in: .whitespaces)
        save()
    }

    func renameProject(_ id: String, to name: String) {
        guard let i = registry.projects.firstIndex(where: { $0.id == id }) else { return }
        registry.projects[i].alias = name.trimmingCharacters(in: .whitespaces)
        save()
    }
    func project(_ id: String) -> Project? { registry.projects.first { $0.id == id } }
    func projects(of account: String) -> [Project] {
        registry.projects.filter { $0.accountID == account }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
    /// The projects the user chose to list in the sidebar.
    func sidebarProjects(of account: String) -> [Project] { projects(of: account).filter { $0.inSidebar == true } }

    func addToSidebar(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for i in registry.projects.indices where ids.contains(registry.projects[i].id) { registry.projects[i].inSidebar = true }
        save()
    }

    /// Only takes the project out of the list: its saved ports and open connections stay, and it can be added again.
    func removeFromSidebar(_ id: String) {
        guard let i = registry.projects.firstIndex(where: { $0.id == id }) else { return }
        registry.projects[i].inSidebar = false
        save()
        switch selection {
        case .project(id), .environment(id, _): selection = homeProject.map { .project($0) }
        default: break
        }
    }

    func endpoints(project: String, environment: String) -> [Endpoint] {
        registry.endpoints.filter { $0.projectID == project && $0.environmentID == environment }.sorted { $0.relationship < $1.relationship }
    }
    func externalMatch(_ ep: Endpoint) -> ExternalTunnel? {
        if let t = tunnels[ep.id], !t.phase.isFailed { return nil }
        return external.first { $0.id == ep.id }
    }
    /// The port an endpoint is reachable on right now, if any.
    func activePort(_ ep: Endpoint) -> Int? {
        if let t = tunnels[ep.id], t.phase == .open { return t.endpoint.localPort }
        return externalMatch(ep)?.localPort
    }
    var unmanagedExternal: [ExternalTunnel] {
        external.filter { tunnels[$0.id]?.phase.isFailed ?? true }
    }
    var openCount: Int { tunnels.values.filter { $0.phase == .open }.count + unmanagedExternal.count }
    /// Any open tunnel to production, whether this app or a terminal opened it.
    var hasProductionOpen: Bool {
        tunnels.values.contains { $0.phase == .open && $0.endpoint.isProduction }
            || unmanagedExternal.contains { environmentType(project: $0.projectID, env: $0.environmentID).lowercased() == "production" }
    }
    /// An MCP server is running read-write against production.
    var hasProductionWrite: Bool {
        mcps.values.contains { m in
            (m.phase == .open || m.phase == .connecting) && !m.readOnly
                && registry.endpoints.contains { $0.id == m.endpointID && $0.isProduction }
        }
    }

    func label(for ep: Endpoint) -> String {
        "\(project(ep.projectID)?.displayName ?? ep.projectID) · \(ep.environmentID) · \(ep.relationship)"
    }

    // MARK: Accounts

    func isRefreshing(_ account: String) -> Bool { busy.contains("account:" + account) }

    func refreshAllAccounts() async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer { isRefreshingAll = false }
        for a in registry.accounts { await refreshAccount(a.id) }
    }

    func refreshAccount(_ id: String) async {
        guard let cli else { status[id] = .error("CLI not found"); return }
        let key = "account:" + id
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        let before = status[id] ?? .unknown
        status[id] = .checking
        let user: String
        do {
            guard let found = try await cli.authUser(session: id) else {
                status[id] = .signedOut
                refreshErrors[id] = nil
                return
            }
            user = found
        } catch is CancellationError {
            status[id] = before
            return
        } catch CLIError.failed(let reason) {
            // Could not ask. The account may well still be signed in, so nothing cached is touched.
            status[id] = .unreachable(reason)
            log("Could not check the session of \(accountName(id)): \(reason)")
            return
        } catch {
            status[id] = .error(Redact.secrets(error.localizedDescription))
            return
        }
        status[id] = .signedIn(user: user)
        if let i = registry.accounts.firstIndex(where: { $0.id == id }) {
            registry.accounts[i].user = user
            if registry.accounts[i].label == user { registry.accounts[i].label = "" }   // older registries stored the e-mail here
        }
        do {
            let fresh = try await cli.projects(session: id)
            for var p in fresh {
                if let i = registry.projects.firstIndex(where: { $0.id == p.id }) {
                    p.alias = registry.projects[i].alias
                    p.inSidebar = registry.projects[i].inSidebar
                    registry.projects[i] = p
                } else {
                    p.inSidebar = false     // the user adds it with "Add Project…"
                    registry.projects.append(p)
                }
            }
            // Only a list the server really returned may remove projects.
            let freshIDs = Set(fresh.map(\.id))
            registry.projects.removeAll { $0.accountID == id && !freshIDs.contains($0.id) }
            refreshErrors[id] = nil
            save()
        } catch is CancellationError {
            save()
        } catch {
            // The cached projects stay: a failed listing says nothing about what exists.
            let reason = Redact.secrets(error.localizedDescription)
            refreshErrors[id] = reason
            save()
            log("Could not refresh the projects of \(accountName(id)): \(reason)")
            report("Couldn't load the projects of \(accountName(id))", Plain.reason(reason), action: accountAction(id, reason: reason))
        }
    }

    /// True when the account is signed in. Otherwise says why not, or starts the sign-in when the session is plainly gone.
    private func ensureSignedIn(_ id: String, afterLogin: Bool, note: String, retry: @escaping @MainActor () async -> Void) async -> Bool {
        if (status[id] ?? .unknown) == .unknown { await refreshAccount(id) }
        // A refresh in flight says nothing yet; wait for its answer instead of refusing.
        var waited = 0
        while status[id] == .checking, waited < 225, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        if Task.isCancelled { return false }
        switch status[id] ?? .unknown {
        case .signedIn:
            return true
        case .signedOut where !afterLogin:
            beginLogin(id, note: note, then: retry)
        case .unreachable(let reason), .error(let reason):
            report("Couldn't reach \(accountName(id))", Plain.reason(reason), action: accountAction(id, reason: reason))
        case .checking:
            report("Still checking \(accountName(id))", "Try again in a moment.")
        default:
            report("Sign in to \(accountName(id)) to continue", action: .signIn(account: id))
        }
        return false
    }

    func addAccount(session: String) {
        guard Validate.sessionID(session), account(session) == nil else { return }
        registry.hiddenSessions?.removeAll { $0 == session }
        registry.accounts.append(Account(id: session, label: session))
        save()
        beginLogin(session)
    }

    func removeAccount(_ id: String) {
        closeEverything(of: id)   // before the projects go: the terminal-opened tunnels are found through them
        registry.accounts.removeAll { $0.id == id }
        let gone = Set(registry.projects.filter { $0.accountID == id }.map(\.id))
        registry.projects.removeAll { $0.accountID == id }
        registry.endpoints.removeAll { gone.contains($0.projectID) }
        status[id] = nil
        // Its CLI session is still on disk; without this it would be listed again at the next launch.
        registry.hiddenSessions = Array(Set(registry.hiddenSessions ?? []).union([id])).sorted()
        save()
        log("Removed account \(id) from the app (CLI session untouched)")
    }

    /// Browser login. The CLI needs a terminal, so it runs under a pseudo-terminal via /usr/bin/script.
    /// The CLI does not open a browser itself (`--browser 0`): the sheet opens the link, in the Chrome profile the user picks.
    /// `then` runs after a successful sign-in.
    func beginLogin(_ session: String, note: String? = nil, then action: (@MainActor () async -> Void)? = nil) {
        guard cli != nil else {
            report("magento-cloud CLI not found", "Install it, then check again.", action: .recheckCLI)
            return
        }
        if loginProcess != nil {
            if loginSession == session {
                if let action { afterLogin.append(action) }
            } else {
                report("Another sign-in is in progress",
                       "Finish or cancel the sign-in to \(loginSession.map(accountName) ?? "the other account") first.")
            }
            return
        }
        afterLogin = action.map { [$0] } ?? []
        loginSession = session
        loginNote = note
        if !mainWindowVisible { openMainWindow?() }   // the sheet lives in the main window
        launchLogin(session)
    }

    /// Starts the sign-in again after it failed, keeping what was waiting for it.
    func retryLogin() {
        guard let session = loginSession, loginProcess == nil else { return }
        launchLogin(session)
    }

    private func launchLogin(_ session: String) {
        guard let cli else { return }
        loginOutput = ""
        loginError = nil
        loginOpened = false
        chromeProfiles = Chrome.profiles()
        loginOpenedProfile = nil
        loginDefaultBrowser = Chrome.defaultBrowserName ?? ""
        // The account's own choice wins and opens by itself; an account never signed in here starts on the last choice made for any account.
        let exists: (String) -> Bool = { [chromeProfiles] id in id.isEmpty || chromeProfiles.contains { $0.id == id } }
        if let saved = account(session)?.chromeProfile, exists(saved) {
            loginProfile = saved
            loginRemembered = !chromeProfiles.isEmpty
        } else {
            loginRemembered = false
            let last = registry.settings.lastChromeProfile ?? ""
            loginProfile = exists(last) ? last : ""
        }
        var args = ["-q", "/dev/null", cli.executable, "auth:browser-login", "--browser", "0"]
        // Without --force the CLI may keep a session it still believes in, although the server no longer accepts it.
        if status[session]?.isSignedIn != true { args.append("--force") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        p.arguments = args
        p.environment = cli.environment(session: session, interactive: true)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            guard !text.isEmpty else { return }
            Task { @MainActor in
                let s = AppState.shared
                guard s.loginProcess === p else { return }   // cancelled or replaced meanwhile
                s.loginOutput += Redact.secrets(text).replacingOccurrences(of: "\u{04}", with: "").replacingOccurrences(of: "^D", with: "")
                // Nothing to choose from, or already chosen for this account earlier: open straight away.
                if s.chromeProfiles.isEmpty || s.loginRemembered, !s.loginOpened, s.loginURL != nil { s.openLoginPage() }
            }
        }
        p.terminationHandler = { proc in
            let code = proc.terminationStatus
            Task { @MainActor in
                let s = AppState.shared
                pipe.fileHandleForReading.readabilityHandler = nil
                // Cancelled or replaced meanwhile: the sheet no longer belongs to this attempt.
                guard s.loginProcess === proc else {
                    await s.refreshAccount(session)
                    return
                }
                s.loginProcess = nil
                if code == 0 {
                    s.log("Signed in to account \(session)")
                    s.loginSession = nil
                    s.loginError = nil
                    let pending = s.afterLogin
                    s.afterLogin = []
                    await s.refreshAccount(session)
                    if s.status[session]?.isSignedIn == true {
                        for action in pending { await action() }
                    }
                } else {
                    // The sheet stays open and shows this; `retryLogin` or `cancelLogin` ends it.
                    let reason = s.loginFailure(code)
                    s.loginError = reason
                    s.notifyIfHidden("Sign-in to \(s.accountName(session)) failed", reason)
                    await s.refreshAccount(session)
                }
            }
        }
        do {
            try p.run()
            loginProcess = p
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            let reason = Redact.secrets(error.localizedDescription)
            loginError = "Could not start the CLI: \(reason)"
            log("Sign-in for \(session) could not start: \(reason)")
        }
    }

    private func loginFailure(_ code: Int32) -> String {
        // loginOutput is already redacted.
        let lines = loginOutput.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("http://127.0.0.1") }
        log("Sign-in for \(loginSession ?? "?") ended without success (exit code \(code)): \(lines.last.map { String($0.prefix(300)) } ?? "no output")")
        if let last = lines.last { return Plain.reason(last) }
        return "The sign-in ended before it finished. Try again."
    }

    /// Ends the sign-in, running or failed, and closes the sheet. A new `beginLogin` works right away.
    func cancelLogin() {
        if let p = loginProcess {
            loginProcess = nil
            if p.isRunning { Shell.stopTree(p.processIdentifier) }
            if let session = loginSession { log("Sign-in for \(session) cancelled") }
        }
        loginSession = nil
        loginError = nil
        afterLogin = []
    }

    /// Opens the sign-in link in the chosen Chrome profile (or the default browser) and remembers the choice for this account.
    func openLoginPage() {
        guard let url = loginURL, let session = loginSession else { return }
        loginOpened = true
        let profile = chromeProfiles.contains { $0.id == loginProfile } ? loginProfile : ""
        loginOpenedProfile = profile
        if !chromeProfiles.isEmpty {
            var changed = false
            if let i = registry.accounts.firstIndex(where: { $0.id == session }), registry.accounts[i].chromeProfile != profile {
                registry.accounts[i].chromeProfile = profile
                changed = true
            }
            if registry.settings.lastChromeProfile != profile {
                registry.settings.lastChromeProfile = profile
                changed = true
            }
            if changed { save() }
        }
        if profile.isEmpty || !Chrome.open(url, profile: profile) { NSWorkspace.shared.open(url) }
    }

    /// Asks the CLI whether this account's session still works; marks the account signed out when it does not.
    private func sessionLost(_ id: String) async -> Bool {
        guard let cli else { return false }
        do {
            guard try await cli.authUser(session: id, refresh: true) == nil else { return false }
            status[id] = .signedOut
            return true
        } catch {
            return false   // could not ask: unknown, not lost
        }
    }

    private func expiredNote(_ id: String) -> String {
        "The session of \(accountName(id)) has expired. After you sign in, the connection is opened again."
    }

    /// Tunnels to this account's projects that were opened from a terminal (or kept open by an earlier run of the app).
    func outsideTunnels(of account: String) -> [ExternalTunnel] {
        unmanagedExternal.filter { project($0.projectID)?.accountID == account }
    }

    /// Sign out: MCP servers first, then tunnels (whoever opened them), then the CLI session.
    func logout(_ id: String) async {
        guard let cli else { return }
        closeEverything(of: id)
        status[id] = .checking
        do {
            let r = try await cli.run("auth:logout", session: id, timeout: 40)
            guard r.ok else { throw CLIError.failed(r.failureSummary) }
            status[id] = .signedOut
            log("Signed out of account \(id); its connections were closed first")
        } catch {
            // Do not claim "signed out" on the CLI's failure: ask it what the session is now.
            let reason = Redact.secrets(error.localizedDescription)
            status[id] = .unknown
            log("Sign-out of account \(id) failed: \(reason)")
            await refreshAccount(id)
            report("Couldn't sign out of \(accountName(id))", Plain.reason(reason))
        }
    }

    // MARK: Project data

    /// Why the environments of a project could not be loaded; nil when the list shown is what the server said.
    func environmentsError(project: String) -> String? { loadErrors["env:" + project] }
    /// Why the services of an environment could not be loaded; nil when the list shown is what the server said.
    func servicesError(project: String, env: String) -> String? { loadErrors["rel:\(project)/\(env)"] }

    func loadEnvironments(_ projectID: String, force: Bool = false, afterLogin: Bool = false) async {
        guard let cli, let p = project(projectID) else { return }
        if !force, registry.environments[projectID] != nil { return }
        let key = "env:" + projectID
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            let envs = try await cli.environments(project: projectID, session: p.accountID)
            // Stored even when empty: the server said so, which is not the same as "could not ask".
            registry.environments[projectID] = envs.sorted { rank($0) < rank($1) || (rank($0) == rank($1) && $0.id < $1.id) }
            loadErrors[key] = nil
            save()
        } catch is CancellationError {
        } catch {
            let reason = Redact.secrets(error.localizedDescription)
            loadErrors[key] = reason
            log("Could not load the environments of \(p.displayName): \(reason)")
            if !afterLogin, Plain.sessionExpired(reason) {
                signInAgain(p.accountID, note: "The session of \(accountName(p.accountID)) has expired. After you sign in, the environments are loaded again.") { [weak self] in
                    await self?.reloadProject(projectID, afterLogin: true)
                }
            }
        }
    }

    private func rank(_ e: EnvInfo) -> Int {
        switch e.type.lowercased() { case "production": return 0; case "staging": return 1; default: return 2 }
    }

    private func appName(_ projectID: String, env: String, session: String) async throws -> String {
        if let cached = registry.apps[projectID]?.first { return cached }
        guard let cli else { throw CLIError.notInstalled }
        let apps = try await cli.apps(project: projectID, environment: env, session: session)
        guard let first = apps.first else { throw CLIError.failed("The environment lists no apps.") }
        registry.apps[projectID] = apps
        save()
        return first
    }

    /// `afterLogin` marks the retry that follows a sign-in, so a session that still fails does not ask to sign in again.
    func loadRelationships(project projectID: String, env: EnvInfo, afterLogin: Bool = false) async {
        guard let cli, let p = project(projectID) else { return }
        let key = "\(projectID)/\(env.id)"
        guard !busy.contains("rel:" + key) else { return }
        busy.insert("rel:" + key)
        defer { busy.remove("rel:" + key) }
        do {
            let app = try await appName(projectID, env: env.id, session: p.accountID)
            relationships[key] = try await cli.relationshipNames(project: projectID, environment: env.id, app: app, session: p.accountID)
            loadErrors["rel:" + key] = nil
        } catch is CancellationError {
        } catch {
            let reason = Redact.secrets(error.localizedDescription)
            loadErrors["rel:" + key] = reason
            log("Could not load the services of \(p.displayName) · \(env.id): \(reason)")
            // The error stays on the page; when the session is what failed, the sign-in opens over it and the list loads again afterwards.
            if !afterLogin, Plain.sessionExpired(reason) {
                signInAgain(p.accountID, note: "The session of \(accountName(p.accountID)) has expired. After you sign in, the services are loaded again.") { [weak self] in
                    await self?.loadRelationships(project: projectID, env: env, afterLogin: true)
                }
            }
        }
    }

    /// The server refused the account's session while loading: the account shows as signed out and the sign-in opens.
    /// While another account is signing in, only the state changes; the notice on the page offers the sign-in.
    private func signInAgain(_ account: String, note: String, then retry: @escaping @MainActor () async -> Void) {
        status[account] = .signedOut
        if loginSession != nil, loginSession != account { return }
        beginLogin(account, note: note, then: retry)
    }

    /// Sign-in started from a load error on a project's page; the page is loaded again afterwards.
    func signInAndReload(project projectID: String, environment: String? = nil) {
        guard let account = project(projectID)?.accountID else { return }
        beginLogin(account, note: "The session of \(accountName(account)) has expired. After you sign in, this page is loaded again.") { [weak self] in
            await self?.reloadProject(projectID, environment: environment, afterLogin: true)
        }
    }

    var isReloading: Bool { busy.contains("reload") }

    /// Reload for the page in view (⌘R): the project or environment being looked at, or the accounts when none is.
    func reloadCurrent() async {
        guard !busy.contains("reload") else { return }
        busy.insert("reload")
        defer { busy.remove("reload") }
        var target: (project: String, env: String?)?
        if let d = detail {
            target = (d.projectID, d.environmentID)
        } else if case .project(let id) = selection {
            target = (id, nil)
        } else if case .environment(let id, let env) = selection {
            target = (id, env)
        }
        if let target, project(target.project) != nil {
            await reloadProject(target.project, environment: target.env)
        } else {
            await refreshAllAccounts()
        }
    }

    /// Asks the server again for a project's environments and for services/relationships:
    /// of the given environment, or of every environment whose services were loaded (or failed to load) before.
    func reloadProject(_ projectID: String, environment: String? = nil, afterLogin: Bool = false) async {
        await loadEnvironments(projectID, force: true, afterLogin: afterLogin)
        let known = registry.environments[projectID] ?? []
        let targets: [EnvInfo]
        if let environment {
            targets = [known.first { $0.id == environment } ?? envInfo(project: projectID, env: environment)]
        } else {
            targets = known.filter { servicesLoaded(project: projectID, env: $0.id) || servicesError(project: projectID, env: $0.id) != nil }
        }
        for env in targets {
            if Task.isCancelled { return }
            await loadRelationships(project: projectID, env: env, afterLogin: afterLogin)
        }
    }

    // MARK: Endpoints

    private func nextPort(from base: Int, used: [Int]) -> Int {
        var port = base
        while used.contains(port) || Shell.isPortOpen(port) { port += 1 }
        return port
    }

    /// Finds or creates the saved endpoint; its ports are assigned once and never change.
    func endpoint(project projectID: String, env: EnvInfo, relationship: String) async -> Endpoint? {
        if let existing = registry.endpoints.first(where: { $0.projectID == projectID && $0.environmentID == env.id && $0.relationship == relationship }) {
            return existing
        }
        guard let p = project(projectID), Validate.identifier(relationship) else { return nil }
        endpointError = nil
        let app: String
        do {
            app = try await appName(projectID, env: env.id, session: p.accountID)
        } catch is CancellationError {
            return nil
        } catch {
            let raw = Redact.secrets(error.localizedDescription)
            let reason = Plain.reason(raw)
            // First line for the card, the rest for the details.
            endpointError = reason == raw ? reason : "\(reason)\n\(raw)"
            log("Could not read the app name for \(p.displayName): \(raw)")
            report("Couldn't connect to \(p.displayName)", reason, action: Plain.sessionExpired(raw) ? .signIn(account: p.accountID) : nil)
            return nil
        }
        // Someone else may have created it while the CLI was answering.
        if let existing = registry.endpoints.first(where: { $0.projectID == projectID && $0.environmentID == env.id && $0.relationship == relationship }) {
            return existing
        }
        let ep = Endpoint(projectID: projectID, environmentID: env.id, environmentType: env.type, app: app, relationship: relationship,
                          localPort: nextPort(from: Ports.tunnelBase, used: registry.endpoints.flatMap { [$0.localPort, $0.mcpPort] }),
                          mcpPort: nextPort(from: Ports.mcpBase, used: registry.endpoints.flatMap { [$0.localPort, $0.mcpPort] }))
        registry.endpoints.append(ep)
        save()
        return ep
    }

    /// Assigns the fixed ports without opening a tunnel, so they can be put into Claude settings ahead of time.
    func reservePorts(project projectID: String, env: EnvInfo) async {
        let key = "reserve:\(projectID)/\(env.id)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        _ = await endpoint(project: projectID, env: env, relationship: "database")
    }

    /// Changes only the MCP port; allowed while the tunnel is open, as long as MCP itself is stopped.
    func setMCPPort(_ ep: Endpoint, _ port: Int?) -> String? {
        guard let port, (1024...65535).contains(port) else { return "Use a number between 1024 and 65535." }
        guard mcps[ep.id]?.phase.isFailed ?? true else { return "Stop MCP first." }
        guard port != ep.localPort else { return "That is this database's tunnel port." }
        if (30000...30999).contains(port) { return "30000–30999 is where the CLI puts its own tunnels." }
        let others = registry.endpoints.filter { $0.id != ep.id }
        if let owner = others.first(where: { $0.localPort == port || $0.mcpPort == port }) {
            return "Port \(port) already belongs to \(label(for: owner))."
        }
        guard let i = registry.endpoints.firstIndex(where: { $0.id == ep.id }) else { return "Endpoint not found." }
        registry.endpoints[i].mcpPort = port
        save()
        log("MCP port of \(label(for: ep)) set to \(port)")
        return nil
    }

    /// Changes an endpoint's ports. Returns a message when the values cannot be used.
    func setPorts(_ ep: Endpoint, tunnel: Int?, mcp: Int?) -> String? {
        guard let tunnel, let mcp, (1024...65535).contains(tunnel), (1024...65535).contains(mcp) else {
            return "Use numbers between 1024 and 65535."
        }
        guard tunnel != mcp else { return "The two ports must differ." }
        guard tunnels[ep.id]?.phase.isFailed ?? true, mcps[ep.id]?.phase.isFailed ?? true else { return "Disconnect first." }
        let others = registry.endpoints.filter { $0.id != ep.id }
        let taken = Set(others.map(\.localPort) + others.map(\.mcpPort))
        if let clash = [tunnel, mcp].first(where: taken.contains) {
            let owner = others.first { $0.localPort == clash || $0.mcpPort == clash }.map(label(for:)) ?? "another environment"
            return "Port \(clash) already belongs to \(owner)."
        }
        if (30000...30999).contains(tunnel) || (30000...30999).contains(mcp) {
            return "30000–30999 is where the CLI puts its own tunnels; pick another range."
        }
        guard let i = registry.endpoints.firstIndex(where: { $0.id == ep.id }) else { return "Endpoint not found." }
        registry.endpoints[i].localPort = tunnel
        registry.endpoints[i].mcpPort = mcp
        save()
        log("Ports of \(label(for: ep)) set to tunnel \(tunnel), MCP \(mcp)")
        return nil
    }

    func removeEndpoint(_ ep: Endpoint) {
        disconnect(ep)
        registry.endpoints.removeAll { $0.id == ep.id }
        save()
    }

    func setWritable(_ ep: Endpoint, _ writable: Bool) {
        guard let i = registry.endpoints.firstIndex(where: { $0.id == ep.id }) else { return }
        if writable, ep.isProduction {
            guard Dialog.confirm(title: "Allow writes on the PRODUCTION database?",
                                 message: "\(label(for: ep))\n\nAny Claude session connected to this MCP server will be able to run INSERT, UPDATE, DELETE and DDL statements against live production data. The setting is kept until you switch it back to read-only, and every later start of the server asks again.",
                                 confirm: "Allow Writes on Production", destructive: true, critical: true) else { return }
        } else if writable, !Dialog.confirm(title: "Allow writes on \(label(for: ep))?",
                                     message: "The MCP server for this database will accept INSERT, UPDATE, DELETE and DDL statements.",
                                     confirm: "Allow Writes", destructive: true) { return }
        registry.endpoints[i].mcpWritable = writable
        save()
        log("MCP for \(label(for: ep)) set to \(writable ? "read-write" : "read-only")")
        if let running = mcps[ep.id], running.phase == .open || running.phase == .connecting {
            stopMCP(ep.id)
            let updated = registry.endpoints[i]
            // Production was confirmed a moment ago; do not ask the same question twice.
            Task { await startMCP(updated, confirmed: ep.isProduction) }
        }
    }

    // MARK: Tunnels

    func connect(project projectID: String, env: EnvInfo, relationship: String = "database", confirmed: Bool = false, afterLogin: Bool = false) async {
        let linkID = LinkKey(projectID: projectID, environmentID: env.id, relationship: relationship).id
        let key = "connect:" + linkID
        guard !busy.contains(key) else { return }
        busy.insert(key)
        linkErrors[linkID] = nil
        // Its own task, so `cancelConnect` can stop this attempt whoever started it.
        let task = Task {
            guard let ep = await endpoint(project: projectID, env: env, relationship: relationship) else {
                guard !Task.isCancelled else { return }
                // The app name could not be read; an expired session is the usual reason.
                if !afterLogin, let account = project(projectID)?.accountID, await sessionLost(account) {
                    banner = nil
                    beginLogin(account, note: expiredNote(account)) { [self] in
                        await connect(project: projectID, env: env, relationship: relationship, confirmed: confirmed, afterLogin: true)
                    }
                } else if !Task.isCancelled, let reason = endpointError {
                    linkErrors[linkID] = reason
                }
                return
            }
            guard !Task.isCancelled else { return }
            await connect(ep, confirmed: confirmed, afterLogin: afterLogin)
        }
        connectTasks[linkID] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        connectTasks[linkID] = nil
        busy.remove(key)
    }

    /// Keeps a failed attempt on the link, so the page can show why and offer to try again.
    private func fail(_ live: LiveTunnel, _ reason: String, detail: String? = nil) {
        live.phase = .failed(reason)
        live.failureDetail = detail ?? reason
        log("Tunnel failed: \(label(for: live.endpoint)): \(reason)")
    }

    /// `confirmed` skips the production question when the caller has already asked it.
    /// `afterLogin` marks the attempt made right after a sign-in, which never asks to sign in again.
    func connect(_ ep: Endpoint, confirmed: Bool = false, afterLogin: Bool = false) async {
        guard let cli, let p = project(ep.projectID) else { return }
        if let t = tunnels[ep.id], t.phase == .open || t.phase == .connecting { return }
        if externalMatch(ep) != nil { return }   // already open from a terminal; the UI shows it
        let signedIn = await ensureSignedIn(p.accountID, afterLogin: afterLogin,
                                            note: "Sign in to \(accountName(p.accountID)) to open this connection.") { [self] in
            await connect(ep, confirmed: confirmed, afterLogin: true)
        }
        guard signedIn, !Task.isCancelled else { return }
        // The check above may have waited; look again.
        if let t = tunnels[ep.id], t.phase == .open || t.phase == .connecting { return }
        if externalMatch(ep) != nil { return }
        if ep.isProduction, !confirmed, !Dialog.confirm(title: "Connect to PRODUCTION?",
                                            message: "\(label(for: ep))\n\nA tunnel to the live production service will be opened on 127.0.0.1:\(ep.localPort).",
                                            confirm: "Connect to Production", destructive: true, critical: true) { return }
        if let t = tunnels[ep.id], t.phase == .open || t.phase == .connecting { return }
        if registry.settings.exclusiveAccounts {
            let others = Set(tunnels.values.map(\.accountID)).subtracting([p.accountID])
            for other in others {
                log("Exclusive mode: closing connections of \(accountName(other))")
                closeAccount(other)
            }
        }
        // A tunnel that is just being closed needs a moment to let go of the port.
        var waited = 0
        while tunnels[ep.id]?.phase == .closing, waited < 15, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        if Task.isCancelled { return }
        if let t = tunnels[ep.id], t.phase == .open || t.phase == .connecting { return }
        let key = LinkKey(projectID: ep.projectID, environmentID: ep.environmentID, relationship: ep.relationship)
        let name = label(for: ep)
        let live = LiveTunnel(endpoint: ep, accountID: p.accountID)
        tunnels[ep.id] = live
        if Shell.isListening(ep.localPort) || Shell.isPortOpen(ep.localPort) {
            fail(live, "Port \(ep.localPort) is already in use")
            report("Port \(ep.localPort) is already in use", "Close the program that uses it, then try again.", action: .showDetail(key))
            return
        }

        let args = ["-p", ep.projectID, "-e", ep.environmentID, "-A", ep.app, "-r", ep.relationship,
                    "--port", String(ep.localPort), "--yes"]
        do { try cli.check("tunnel:single", args) } catch {
            fail(live, error.localizedDescription)
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cli.executable)
        proc.arguments = ["tunnel:single"] + args
        proc.environment = cli.environment(session: p.accountID, keepAlive: true)
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardError = errPipe
        // The CLI prints a URL that includes the database password: the box redacts before keeping anything.
        let said = TailBox(limit: 12) { $0.hasPrefix("Quitting") }
        errPipe.fileHandleForReading.readabilityHandler = { handle in said.append(handle.availableData) }
        proc.terminationHandler = { _ in
            Task { @MainActor in
                let s = AppState.shared
                try? await Task.sleep(nanoseconds: 150_000_000)   // let the last lines of stderr arrive
                errPipe.fileHandleForReading.readabilityHandler = nil
                guard let current = s.tunnels[ep.id], current === live else { return }
                if live.phase == .closing {
                    s.tunnels[ep.id] = nil
                } else if !live.phase.isFailed {   // a timeout has already said why
                    let wasOpen = live.phase == .open
                    let lines = said.lines
                    let why = Plain.reason(lines: lines)
                    let reason = wasOpen ? "Connection dropped" : (why ?? "Couldn't connect")
                    live.phase = .failed(reason)
                    live.failureDetail = lines.isEmpty ? reason : ((wasOpen ? ["Connection dropped"] : []) + lines).joined(separator: "\n")
                    s.log("\(wasOpen ? "Tunnel dropped" : "Tunnel failed"): \(name): \(lines.last ?? reason)")
                    s.stopMCP(ep.id)
                    // Never opened: if the session expired, sign in again and retry once. Production was already confirmed.
                    if !wasOpen, !afterLogin, await s.sessionLost(live.accountID) {
                        if s.tunnels[ep.id] === live { s.tunnels[ep.id] = nil }
                        s.beginLogin(live.accountID, note: s.expiredNote(live.accountID)) {
                            await s.connect(ep, confirmed: true, afterLogin: true)
                        }
                    } else if wasOpen, await s.sessionLost(live.accountID) {
                        SystemNotice.post(title: "Session expired", body: "\(name)\nSign in to \(s.accountName(live.accountID)) again to reconnect.",
                                          action: .signInAndConnect(account: live.accountID, key))
                    } else if wasOpen {
                        SystemNotice.post(title: "Connection dropped", body: [name, why].compactMap { $0 }.joined(separator: "\n"),
                                          action: .showDetail(key))
                    } else {
                        s.notifyIfHidden("Couldn't connect", [name, why].compactMap { $0 }.joined(separator: "\n"), action: .showDetail(key))
                    }
                }
                s.writeRuntime()
            }
        }
        do { try proc.run() } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            fail(live, Redact.secrets(error.localizedDescription))
            return
        }
        live.process = proc
        writeRuntime()

        let deadline = Date().addingTimeInterval(75)
        while proc.isRunning, Date() < deadline, live.phase == .connecting, !Task.isCancelled {
            // Asked by trying to take the port: a test connection would go through the tunnel and knock on the database.
            if await Task.detached(operation: { Shell.isListening(ep.localPort) }).value { break }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        guard live.phase == .connecting else { return }
        if Task.isCancelled {
            stopConnecting(live)
        } else if proc.isRunning, Shell.isListening(ep.localPort) {
            live.phase = .open
            live.since = Date()
            TunnelInfo.tightenPermissions()
            log("Tunnel opened: \(name) on 127.0.0.1:\(ep.localPort) [account \(accountName(p.accountID))]")
        } else if proc.isRunning {
            let lines = said.lines
            fail(live, "No answer after 75 seconds", detail: (["Timed out opening the tunnel: no answer after 75 seconds."] + lines).joined(separator: "\n"))
            Shell.stopTree(proc.processIdentifier)
            pruneTunnelInfo(session: p.accountID)
            report("Connection timed out", "\(name) did not answer within 75 seconds.", action: .showDetail(key))
        }
    }

    /// Stops a connection that is still being opened and puts the link back to idle. Not an error, so nothing is reported.
    func cancelConnect(project: String, env: String, relationship: String) {
        let linkID = LinkKey(projectID: project, environmentID: env, relationship: relationship).id
        connectTasks[linkID]?.cancel()
        linkErrors[linkID] = nil
        if let ep = registry.endpoints.first(where: { $0.projectID == project && $0.environmentID == env && $0.relationship == relationship }),
           let live = tunnels[ep.id], live.phase == .connecting {
            stopConnecting(live)
        }
    }

    func cancelConnect(_ key: LinkKey) {
        cancelConnect(project: key.projectID, env: key.environmentID, relationship: key.relationship)
    }

    func cancelConnect(_ ep: Endpoint) {
        cancelConnect(project: ep.projectID, env: ep.environmentID, relationship: ep.relationship)
    }

    private func stopConnecting(_ live: LiveTunnel) {
        guard live.phase == .connecting, tunnels[live.id] === live else { return }
        if let p = live.process, p.isRunning {
            live.phase = .closing   // the termination handler removes it
            forgetExternal(of: p.processIdentifier)
            Shell.stopTree(p.processIdentifier)
            pruneTunnelInfo(session: live.accountID)
        } else {
            tunnels[live.id] = nil
        }
        log("Connecting cancelled: \(label(for: live.endpoint))")
    }

    func disconnect(_ ep: Endpoint) {
        stopMCP(ep.id)
        guard let live = tunnels[ep.id] else { return }
        if let p = live.process, p.isRunning {
            live.phase = .closing
            forgetExternal(of: p.processIdentifier)
            Shell.stopTree(p.processIdentifier)
            log("Tunnel closed: \(label(for: ep))")
            pruneTunnelInfo(session: live.accountID)
        } else {
            tunnels[ep.id] = nil
        }
    }

    /// Call just before stopping a tunnel of ours: its entry in the CLI's tunnel list no longer counts as an open tunnel.
    private func forgetExternal(of pid: Int32) {
        stoppedPIDs.formUnion(Shell.treePIDs(of: pid))
        external.removeAll { stoppedPIDs.contains($0.pid) }
    }

    /// Lets the CLI drop dead entries (and their stored passwords) from tunnel-info.json.
    private func pruneTunnelInfo(session: String) {
        guard let cli else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            _ = try? await cli.run("tunnel:list", ["--all"], session: session, timeout: 30)
            TunnelInfo.tightenPermissions()
            refreshExternal()
        }
    }

    func closeAccount(_ id: String) {
        for t in tunnels.values where t.accountID == id { disconnect(t.endpoint) }
    }

    /// Sign out and Remove: MCP servers first, then every tunnel of the account, whoever opened it.
    func closeEverything(of id: String) {
        closeAccount(id)
        for t in outsideTunnels(of: id) {
            if let ep = link(project: t.projectID, env: t.environmentID, relationship: t.relationship).endpoint { stopMCP(ep.id) }
            closeExternal(t)
        }
    }

    func closeAllManaged() {
        for t in Array(tunnels.values) { disconnect(t.endpoint) }
    }

    /// Closes a tunnel that was opened outside the app (e.g. `magento-cloud tunnel:open` in a terminal).
    func closeExternal(_ t: ExternalTunnel) {
        let cmd = Shell.commandLine(of: t.pid)
        guard cmd.contains("ssh"), cmd.contains("\(t.localPort):") else {
            report("Tunnel not closed", "Process \(t.pid) doesn't look like an SSH tunnel, so it was left running.")
            return
        }
        forgetExternal(of: t.pid)   // the card stops saying "Connected" now, not at the next look at the CLI's list
        Shell.stopTree(t.pid)       // and what ignores the request is killed, so that is true
        log("Closed terminal-opened tunnel \(t.projectID) · \(t.environmentID) · \(t.relationship) (port \(t.localPort))")
        let session = project(t.projectID)?.accountID ?? registry.accounts.first?.id ?? "default"
        pruneTunnelInfo(session: session)
    }

    // MARK: SSH in a terminal

    /// The nodes of an environment as last read from the CLI. Nil = never asked; empty = a single host.
    func sshNodes(project: String, env: String) -> [String]? { registry.sshNodes?["\(project)/\(env)"] }

    func isLoadingSSH(project: String, env: String) -> Bool { busy.contains("ssh:\(project)/\(env)") }

    /// Asks the CLI which nodes the environment has and remembers the answer. Nil when it could not be read (the banner says why).
    /// A signed-out account is asked to sign in first; the shell (or the node list, for a cluster) then opens by itself.
    func loadSSHNodes(project projectID: String, env: EnvInfo, afterLogin: Bool = false) async -> [String]? {
        guard let cli, let p = project(projectID) else { return nil }
        let key = "\(projectID)/\(env.id)"
        guard !busy.contains("ssh:" + key) else { return nil }
        let note = "Sign in to \(accountName(p.accountID)) to open SSH. The shell opens after you sign in."
        let retry: @MainActor () async -> Void = { [weak self] in
            guard let self, let nodes = await self.loadSSHNodes(project: projectID, env: env, afterLogin: true) else { return }
            // A cluster needs a choice of node: the SSH button shows it at the next press.
            if nodes.count <= 1 { self.openSSH(project: projectID, env: env, instance: nodes.first) }
        }
        guard await ensureSignedIn(p.accountID, afterLogin: afterLogin, note: note, retry: retry), !busy.contains("ssh:" + key) else { return nil }
        busy.insert("ssh:" + key)
        defer { busy.remove("ssh:" + key) }
        do {
            let nodes = try await cli.sshInstances(project: projectID, environment: env.id, session: p.accountID)
            var all = registry.sshNodes ?? [:]
            all[key] = nodes
            registry.sshNodes = all
            save()
            return nodes
        } catch is CancellationError {
            return nil
        } catch {
            let raw = Redact.secrets(error.localizedDescription)
            log("Could not read the SSH address of \(p.displayName) · \(env.id): \(raw)")
            if Plain.sessionExpired(raw), !afterLogin {
                // The app still thought the account was signed in; the server says otherwise.
                signInAgain(p.accountID, note: note, then: retry)
            } else if Plain.sessionExpired(raw) {
                report("SSH not opened", Plain.reason(raw), action: .signIn(account: p.accountID))
            } else {
                report("SSH not opened", Plain.reason(raw))
            }
            return nil
        }
    }

    /// The command that opens the shell, as it can be pasted into a terminal.
    func sshCommand(project: String, env: String, instance: String?) -> String {
        "\(cliPrefix(project: project)) ssh -p \(project) -e \(env)" + (instance.map { " -I \($0)" } ?? "")
    }

    private static func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Which terminal app

    /// The app fixed for this kind of session, if the user said not to ask again and it is still installed.
    func fixedTerminal(for use: TerminalUse) -> TerminalApp? {
        guard let id = registry.settings.terminalFor?[use.rawValue], let app = TerminalApp(rawValue: id), app.appURL != nil else { return nil }
        return app
    }

    /// "in iTerm" when the app is fixed, "in a terminal app" when it will be asked. For tooltips and menu titles.
    func terminalPhrase(for use: TerminalUse) -> String {
        fixedTerminal(for: use).map { "in \($0.title)" } ?? "in a terminal app"
    }

    /// The app to open this kind of session in, when no question is needed: one is fixed, or only one is installed.
    /// Otherwise shows the picker and returns nil; `retry` is called with the answer once the picker has closed.
    /// "Don't ask again" fixes the answer for the kind (all SSH sessions, all MySQL sessions); Settings can undo it.
    private func terminal(for use: TerminalUse, subject: String, retry: @escaping (TerminalApp) -> Void) -> TerminalApp? {
        if let fixed = fixedTerminal(for: use) { return fixed }
        let apps = TerminalApp.installed
        guard apps.count > 1 else { return apps.first ?? .terminal }
        terminalAsk = TerminalAsk(use: use, subject: subject, apps: apps,
                                  preselected: TerminalApp.resolve(registry.settings.terminalApp), retry: retry)
        return nil
    }

    /// The picker's "Open". What was asked for continues after the sheet is gone, so a production warning does not fight it for the window.
    func answerTerminalAsk(_ ask: TerminalAsk, app: TerminalApp, dontAskAgain: Bool) {
        registry.settings.terminalApp = app.rawValue
        if dontAskAgain {
            var fixed = registry.settings.terminalFor ?? [:]
            fixed[ask.use.rawValue] = app.rawValue
            registry.settings.terminalFor = fixed
        }
        save()
        terminalAnswer = { ask.retry(app) }
        terminalAsk = nil
    }

    /// Called when the picker has finished closing, whichever way it was closed.
    func terminalAskClosed() {
        let next = terminalAnswer
        terminalAnswer = nil
        next?()
    }

    // MARK: MySQL in a terminal

    /// Opens the MySQL client on a connected database, in the terminal app chosen in Settings. The tunnel has to be open already.
    /// The password goes to the client through its environment, never on a command line; the start script that carries it deletes itself as it starts.
    func openMySQL(_ key: LinkKey, in chosen: TerminalApp? = nil) {
        let link = link(project: key.projectID, env: key.environmentID, relationship: key.relationship)
        let env = envInfo(project: key.projectID, env: key.environmentID)
        guard let port = link.port else { report("MySQL not opened", "Connect to the database first."); return }
        guard let creds = TunnelInfo.credentials(port: port) else {
            report("MySQL not opened", "The user and password of this connection could not be read. Disconnect and connect again.")
            return
        }
        guard let client = Shell.which("mysql") ?? Shell.which("mariadb") else {
            report("MySQL not opened", "No MySQL client was found on this Mac. Install one, for example with “brew install mysql-client”.")
            return
        }
        let name = "\(project(key.projectID)?.displayName ?? key.projectID) · \(env.title) · \(key.relationship)"
        guard let terminal = chosen ?? terminal(for: .mysql, subject: name, retry: { [weak self] in self?.openMySQL(key, in: $0) }) else { return }
        if env.isProduction {
            guard Dialog.confirm(title: "Open MySQL on PRODUCTION?",
                                 message: "\(name)\n\nStatements typed there run on the live database. The client opens in \(terminal.title).",
                                 confirm: "Open MySQL", critical: true) else { return }
        }
        // Same private folder as the SSH scripts; a random name, because this one must not be replaced while a terminal is about to read it.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MagentoCloudUI-ssh", isDirectory: true)
        let script = dir.appendingPathComponent("mysql-\(port)-\(UUID().uuidString.prefix(8)).command")
        let label = String(("MySQL · " + name).unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        let warning = env.isProduction ? "printf '\\033[1;31m%s\\033[0m\\n' 'PRODUCTION: statements run on the live database.'\n" : ""
        let q = Self.shellQuoted
        let database = creds.database.isEmpty ? "" : " " + q(creds.database)
        let body = """
        #!/bin/sh
        # Written by MageCloud.app to open one MySQL session. Holds the database password, so it deletes itself first.
        rm -f -- "$0"
        export PATH=\(q(Shell.searchPath))
        export MYSQL_PWD=\(q(creds.password))
        printf '\\033]0;%s\\007' \(q(label))
        printf '%s\\n' \(q(label))
        # MariaDB's client warns that it cannot check the certificate when the password comes from the environment. The connection is inside the SSH tunnel anyway.
        quiet=
        case "$(\(q(client)) --version 2>/dev/null)" in *MariaDB*) quiet=--skip-ssl-verify-server-cert ;; esac
        # -A: no reading of every table name for completion first. On a Magento database that takes most of a minute through the tunnel.
        \(warning)exec \(q(client)) $quiet -A -h 127.0.0.1 -P \(port) -u \(q(creds.username))\(database)

        """
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Created owner-only from the first byte.
            guard FileManager.default.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o700]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            report("MySQL not opened", "The start script could not be written: \(error.localizedDescription)")
            return
        }
        // If the terminal never runs it (not started, or its question left unanswered), the password does not stay on disk.
        let path = script.path
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { try? FileManager.default.removeItem(atPath: path) }
        log("Opened MySQL on \(name) (port \(port)) in \(terminal.title)")
        terminal.run(scripts: [script]) { reason in
            try? FileManager.default.removeItem(atPath: path)
            Task { @MainActor in
                AppState.shared.log("\(terminal.title) could not open MySQL on \(name): \(reason)")
                AppState.shared.report("MySQL not opened", terminal == .cmux ? "\(reason) Or choose another terminal app in Settings."
                                                                            : "\(terminal.title) could not be started. Choose another terminal app in Settings.",
                                       action: .openSettings(tab: "general"))
            }
        }
    }

    /// Opens a shell on the environment (on one node of a cluster) in the terminal app chosen in Settings.
    /// The session runs in that terminal, through the unmodified CLI; this app only starts it.
    func openSSH(project projectID: String, env: EnvInfo, instance: String?) {
        openSSH(project: projectID, env: env, instances: [instance])
    }

    /// Opens a shell on every node of a cluster at once: side by side in one window where the terminal app can split, otherwise a window each.
    func openSSH(project projectID: String, env: EnvInfo, nodes: [String]) {
        openSSH(project: projectID, env: env, instances: nodes)
    }

    private func openSSH(project projectID: String, env: EnvInfo, instances: [String?], in chosen: TerminalApp? = nil) {
        guard let cli, let p = project(projectID), !instances.isEmpty else { return }
        // Signed out: the CLI would ask to log in inside the terminal, and this app would never learn of that session.
        // Sign in here first, then open the shell.
        if status[p.accountID]?.isSignedIn != true {
            Task {
                let signedIn = await ensureSignedIn(p.accountID, afterLogin: false,
                                                    note: "Sign in to \(accountName(p.accountID)) to open SSH. The shell opens after you sign in.") { [weak self] in
                    guard let self, self.status[p.accountID]?.isSignedIn == true else { return }
                    self.openSSH(project: projectID, env: env, instances: instances, in: chosen)
                }
                // It was only unchecked or still being checked, and turned out to be signed in.
                if signedIn { openSSH(project: projectID, env: env, instances: instances, in: chosen) }
            }
            return
        }
        guard Validate.identifier(projectID), Validate.identifier(env.id), Validate.sessionID(p.accountID),
              instances.allSatisfy({ $0.map({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isNumber) }) ?? true }) else {
            report("SSH not opened", "The project, environment or node name is not valid.")
            return
        }
        let all = instances.compactMap { $0 }
        let node = all.isEmpty ? "" : all.count == 1 ? " · node \(all[0])" : " · nodes \(all.joined(separator: ", "))"
        let name = "\(p.displayName) · \(env.title)\(node)"
        guard let terminal = chosen ?? terminal(for: .ssh, subject: name, retry: { [weak self] in
            self?.openSSH(project: projectID, env: env, instances: instances, in: $0)
        }) else { return }
        if env.isProduction {
            let shells = instances.count > 1 ? "\(instances.count) shells open" : "The shell opens"
            guard Dialog.confirm(title: instances.count > 1 ? "Open \(instances.count) shells on PRODUCTION?" : "Open a shell on PRODUCTION?",
                                 message: "\(name)\n\nCommands typed there run on the live store. \(shells) in \(terminal.title).",
                                 confirm: instances.count > 1 ? "Open Shells" : "Open Shell", critical: true) else { return }
        }
        // In the user's own temporary folder: private to the account, and its path has no spaces (iTerm reads it as a command line).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MagentoCloudUI-ssh", isDirectory: true)
        let warning = env.isProduction ? "printf '\\033[1;31m%s\\033[0m\\n' 'PRODUCTION: commands run on the live store.'\n" : ""
        let q = Self.shellQuoted
        var scripts: [URL] = []
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for instance in instances {
                let safe = "\(projectID)-\(env.id)\(instance.map { "-" + $0 } ?? "")"
                    .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "-", options: .regularExpression)
                let script = dir.appendingPathComponent(safe + ".command")
                // Shown in the window title and as the first line, so the node is never in doubt. No control characters, whatever the project is called.
                let one = "SSH · \(p.displayName) · \(env.title)\(instance.map { " · node \($0)" } ?? "")"
                let label = String(one.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
                let body = """
                #!/bin/sh
                # Written by MageCloud.app each time an SSH session is opened. Holds no secret.
                export PATH=\(q(Shell.searchPath))
                export MAGENTO_CLOUD_CLI_SESSION_ID=\(q(p.accountID))
                printf '\\033]0;%s\\007' \(q(label))
                printf '%s\\n' \(q(label))
                \(warning)exec \(q(cli.executable)) ssh -p \(q(projectID)) -e \(q(env.id))\(instance.map { " -I " + q($0) } ?? "")

                """
                try body.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
                scripts.append(script)
            }
        } catch {
            report("SSH not opened", "The start script could not be written: \(error.localizedDescription)")
            return
        }
        log("Opened SSH to \(name) in \(terminal.title)")
        terminal.run(scripts: scripts) { reason in
            Task { @MainActor in
                AppState.shared.log("\(terminal.title) could not open SSH to \(name): \(reason)")
                // cmux says what to allow; for the others the system's reason is only worth the log.
                AppState.shared.report("SSH not opened", terminal == .cmux ? "\(reason) Or choose another terminal app in Settings."
                                                                          : "\(terminal.title) could not be started. Choose another terminal app in Settings.",
                                       action: .openSettings(tab: "general"))
            }
        }
    }

    // MARK: One environment at a time

    func isOpeningAll(project: String, env: String) -> Bool { busy.contains("openall:\(project)/\(env)") }

    /// Opens every known service of one environment, one after another. Production is confirmed once for the whole batch.
    func openAll(project projectID: String, env: EnvInfo) async {
        let key = "openall:\(projectID)/\(env.id)"
        guard !busy.contains(key), let p = project(projectID) else { return }
        let signedIn = await ensureSignedIn(p.accountID, afterLogin: false,
                                            note: "Sign in to \(accountName(p.accountID)) to open these connections.") { [self] in
            guard status[p.accountID]?.isSignedIn == true else { return }
            await openAll(project: projectID, env: env)
        }
        guard signedIn, !busy.contains(key) else { return }
        let names = services(project: projectID, env: env.id).filter { !link(project: projectID, env: env.id, relationship: $0).isOn }
        guard !names.isEmpty else { return }
        if env.isProduction, !Dialog.confirm(title: "Open \(names.count) connection\(names.count == 1 ? "" : "s") to PRODUCTION?",
                                             message: "\(p.displayName) · \(env.title)\n\n\(names.joined(separator: ", "))\n\nTunnels to the live production services will be opened on this Mac.",
                                             confirm: "Open on Production", destructive: true, critical: true) { return }
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        for name in names {
            guard busy.contains(key) else { return }   // Close All was pressed meanwhile
            await connect(project: projectID, env: env, relationship: name, confirmed: true)
        }
    }

    /// Closes every tunnel and MCP server of one environment, and nothing of any other environment.
    func confirmCloseAll(project projectID: String, env: EnvInfo) {
        let managed = tunnels.values.filter { $0.endpoint.projectID == projectID && $0.endpoint.environmentID == env.id }
        let outside = unmanagedExternal.filter { $0.projectID == projectID && $0.environmentID == env.id }
        let count = managed.filter { !$0.phase.isFailed }.count + outside.count
        let fromTerminal = outside.isEmpty ? "" : "\n\n\(outside.count) of them \(outside.count == 1 ? "was" : "were") opened from a terminal."
        guard Dialog.confirm(title: "Close all connections of \(env.title)?",
                             message: "\(count) connection\(count == 1 ? "" : "s") of \(project(projectID)?.displayName ?? projectID) · \(env.title) and their MCP servers will be closed. Other environments are not touched.\(fromTerminal)",
                             confirm: "Close All", destructive: true) else { return }
        busy.remove("openall:\(projectID)/\(env.id)")
        for t in managed { disconnect(t.endpoint) }
        for t in outside {
            if let ep = link(project: projectID, env: env.id, relationship: t.relationship).endpoint { stopMCP(ep.id) }
            closeExternal(t)
        }
    }

    func closeEverything() {
        closeAllManaged()
        for t in unmanagedExternal { closeExternal(t) }
    }

    func refreshExternal() {
        Task {
            let found = await Task.detached { TunnelInfo.list() }.value
            stoppedPIDs = stoppedPIDs.filter { Shell.isAlive($0) }   // gone for good: a reused number is a new process
            let list = found.filter { !stoppedPIDs.contains($0.pid) }
            if list != external { external = list }
            superviseMCP()
        }
    }

    /// Runs with the periodic check. An MCP server has no password of its own, so it is not left running without a reason:
    /// it stops when the tunnel under it is gone, and after the idle time set in Settings.
    private func superviseMCP() {
        let idle = TimeInterval(registry.settings.mcpIdleLimit * 60)
        for m in Array(mcps.values) where m.phase == .open {
            guard let ep = registry.endpoints.first(where: { $0.id == m.endpointID }) else { continue }
            if activePort(ep) == nil {
                // Twice in a row: the CLI's tunnel list may be caught half-written once.
                mcpWithoutTunnel[m.endpointID, default: 0] += 1
                if mcpWithoutTunnel[m.endpointID, default: 0] >= 2 {
                    mcpWithoutTunnel[m.endpointID] = nil
                    log("MCP stopped: \(label(for: ep)): its tunnel is no longer open")
                    stopMCP(m.endpointID)
                }
                continue
            }
            mcpWithoutTunnel[m.endpointID] = nil
            guard idle > 0 else { continue }
            // The server writes every request to its log file, so the file's last change is the last time it was used.
            let touched = (try? FileManager.default.attributesOfItem(atPath: m.logPath))?[.modificationDate] as? Date
            let last = max(m.since, touched ?? m.since)
            if Date().timeIntervalSince(last) > idle {
                let minutes = registry.settings.mcpIdleLimit
                log("MCP stopped: \(label(for: ep)): no request for \(minutes) minutes")
                stopMCP(m.endpointID)
                let key = LinkKey(projectID: ep.projectID, environmentID: ep.environmentID, relationship: ep.relationship)
                SystemNotice.post(title: "MCP server stopped", body: "\(label(for: ep))\nNo request for \(minutes) minutes. Start it again when you need it.",
                                  action: .showDetail(key))
            }
        }
    }

    // MARK: MCP

    func toggleMCP(_ ep: Endpoint) async {
        // A crashed server's record counts as "not running": toggling starts it again.
        if let live = mcps[ep.id], !live.phase.isFailed { stopMCP(ep.id) } else { await startMCP(ep) }
    }

    /// Starts the MCP server of a database whose tunnel is open. A crashed server's record is cleared first, so this is also "try again".
    /// Every start on production asks for confirmation, read-only or not; `confirmed` skips that when the caller has just asked.
    func startMCP(_ given: Endpoint, confirmed: Bool = false) async {
        // The caller may hold an older copy; the saved one decides read-only or read-write.
        let ep = registry.endpoints.first { $0.id == given.id } ?? given
        guard ep.isDatabase else { return }
        let key = LinkKey(projectID: ep.projectID, environmentID: ep.environmentID, relationship: ep.relationship)
        // A server that is just being stopped (e.g. to change its access) needs a moment to go away.
        var waited = 0
        while mcps[ep.id]?.phase == .closing, waited < 25 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        if let old = mcps[ep.id] {
            // A crashed server leaves its record so the reason stays visible; starting again replaces it.
            guard old.phase.isFailed else { return }
            mcps[ep.id] = nil
        }
        guard let dbPort = activePort(ep) else { report("Connect the database first", "The MCP server needs an open connection.", action: .showDetail(key)); return }
        let dir = registry.settings.mcpDirectory
        switch MCPFolderState.of(dir) {
        case .notSet, .notAServer:
            report("MCP server not installed", "Install it in Settings, or choose the folder that has it.", action: .openSettings(tab: "mcp"))
            return
        case .needsPackages:
            // The server starts with --no-sync, so without its packages it would only die with a Python error.
            report("MCP server packages not installed", "Install them in Settings to start MCP servers.", action: .openSettings(tab: "mcp"))
            return
        case .ready: break
        }
        guard let uv = Shell.which("uv") else {
            report("uv is not installed", "The MCP server needs uv to run. Settings shows how to install it.", action: .openSettings(tab: "mcp"))
            return
        }
        if Shell.isPortOpen(ep.mcpPort) { report("MCP port \(ep.mcpPort) is already in use", "Close the program that uses it, then try again.", action: .showDetail(key)); return }
        guard let creds = TunnelInfo.credentials(port: dbPort) else {
            report("Couldn't read the database credentials", "Reconnect the database, then start MCP again.")
            return
        }

        let name = label(for: ep)
        let readOnly = !ep.mcpWritable
        if ep.isProduction, !confirmed {
            let minutes = registry.settings.mcpIdleLimit
            let open = "The MCP address has no password: while the server runs, any program on this Mac can reach this database through it."
                + (minutes > 0 ? " It stops by itself after \(minutes) minutes without a request." : "")
            if readOnly {
                // A replica keeps heavy or locking queries off the primary.
                let replica = services(project: ep.projectID, env: ep.environmentID).first {
                    $0 != ep.relationship && ServiceKind($0) == .database && ($0.lowercased().contains("slave") || $0.lowercased().contains("replica"))
                }
                let onReplica = ep.relationship.lowercased().contains("slave") || ep.relationship.lowercased().contains("replica")
                let filter = onReplica ? "" : "\n\nRead-only is a filter on the SQL text, not a database permission: a heavy or locking SELECT still runs on the live database."
                    + (replica.map { " This environment also has “\($0)”; an MCP server there keeps such queries off the primary." } ?? "")
                guard Dialog.confirm(title: "Start an MCP server on PRODUCTION?",
                                     message: "\(name)\n\n\(open)\(filter)",
                                     confirm: "Start on Production", destructive: true, critical: true) else { return }
            } else {
                guard Dialog.confirm(title: "Start a READ-WRITE MCP server on PRODUCTION?",
                                     message: "\(name)\n\nThis server will be READ-WRITE on real production data: any Claude session connected to it can run INSERT, UPDATE, DELETE and DDL statements. Switch MCP access to read-only if you only need to look.\n\n\(open)",
                                     confirm: "Start Read-Write on Production", destructive: true, critical: true) else { return }
            }
            // Things may have moved while the question was open.
            guard mcps[ep.id] == nil, activePort(ep) == dbPort else { return }
        }
        let live = LiveMCP(endpointID: ep.id, port: ep.mcpPort, readOnly: readOnly, logPath: dir + "/" + mcpLogFile(ep))
        mcps[ep.id] = live

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Shell.searchPath
        // Real environment variables win over the folder's .env file, so nothing is written to disk.
        env["DB_HOST"] = "127.0.0.1"
        env["DB_PORT"] = String(dbPort)
        env["DB_USER"] = creds.username
        env["DB_PASSWORD"] = creds.password
        env["DB_NAME"] = creds.database
        env["MCP_READ_ONLY"] = readOnly ? "true" : "false"
        env["ALLOWED_ORIGINS"] = "http://localhost,http://127.0.0.1"
        env["ALLOWED_HOSTS"] = "localhost,127.0.0.1"
        env["LOG_FILE"] = mcpLogFile(ep)
        // Requests must reach the log file: its last change is how an idle server is recognised.
        env["LOG_LEVEL"] = "INFO"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: uv)
        // --no-sync: never install or update packages from inside the app.
        proc.arguments = ["run", "--no-sync", "src/server.py", "--transport", "http", "--host", "127.0.0.1",
                          "--port", String(ep.mcpPort), "--path", "/mcp"]
        proc.currentDirectoryURL = URL(fileURLWithPath: dir)
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        // Only the last lines of stderr are kept, as the reason if the server dies. The password never stays in them.
        let errPipe = Pipe()
        proc.standardError = errPipe
        let said = TailBox(limit: 20, secrets: [creds.password])
        errPipe.fileHandleForReading.readabilityHandler = { handle in said.append(handle.availableData) }
        proc.terminationHandler = { _ in
            Task { @MainActor in
                let s = AppState.shared
                try? await Task.sleep(nanoseconds: 150_000_000)   // let the last lines of stderr arrive
                errPipe.fileHandleForReading.readabilityHandler = nil
                guard let current = s.mcps[ep.id], current === live else { return }
                if live.phase == .closing {
                    s.mcps[ep.id] = nil
                } else if !live.phase.isFailed {   // a timeout has already said why
                    let wasOpen = live.phase == .open
                    let lines = said.lines
                    let why = Plain.reason(lines: lines)
                    let reason = why ?? (wasOpen ? "MCP server stopped" : "MCP server couldn't start")
                    live.phase = .failed(reason)
                    live.failureDetail = lines.isEmpty ? reason : lines.joined(separator: "\n")
                    s.log("\(wasOpen ? "MCP stopped unexpectedly" : "MCP failed to start"): \(name): \(lines.last.map { String($0.prefix(240)) } ?? reason)")
                    let body = [name, why].compactMap { $0 }.joined(separator: "\n")
                    if wasOpen {
                        SystemNotice.post(title: "MCP server stopped", body: body, action: .showDetail(key))
                    } else {
                        s.notifyIfHidden("MCP server couldn't start", body, action: .showDetail(key))
                    }
                }
                s.writeRuntime()
            }
        }
        do { try proc.run() } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            mcps[ep.id] = nil
            let reason = Redact.secrets(error.localizedDescription)
            log("MCP failed to start: \(name): \(reason)")
            report("MCP server couldn't start", Plain.reason(reason))
            return
        }
        live.process = proc
        writeRuntime()

        let deadline = Date().addingTimeInterval(40)
        while proc.isRunning, Date() < deadline, live.phase == .connecting {
            if await Task.detached(operation: { Shell.isPortOpen(ep.mcpPort) }).value { break }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        guard live.phase == .connecting else { return }
        if proc.isRunning, Shell.isPortOpen(ep.mcpPort) {
            live.phase = .open
            live.since = Date()
            log("MCP started: \(name) at \(live.url) (\(readOnly ? "read-only" : "READ-WRITE"))")
        } else if proc.isRunning {
            let lines = said.lines
            live.phase = .failed("No answer after 40 seconds")
            live.failureDetail = (["The MCP server did not start within 40 seconds."] + lines).joined(separator: "\n")
            Shell.stopTree(proc.processIdentifier)
            log("MCP failed to start: \(name): no answer on port \(ep.mcpPort) after 40 seconds")
            report("MCP server didn't start", "No answer after 40 seconds.", action: .showDetail(key))
        }
    }

    func stopMCP(_ endpointID: String) {
        guard let live = mcps[endpointID] else { return }
        if let p = live.process, p.isRunning {
            live.phase = .closing
            Shell.stopTree(p.processIdentifier)
            log("MCP stopped: \(endpointID)")
        } else {
            mcps[endpointID] = nil
        }
    }

    func mcpName(_ ep: Endpoint) -> String {
        let base = (project(ep.projectID)?.displayName ?? ep.projectID).lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let rel = ep.relationship == "database" ? "" : "-" + ep.relationship
        return "mariadb-\(base)-\(ep.environmentID)\(rel)"
    }
}

/// Keeps the last lines a child process wrote to stderr, with secrets removed, as the reason if it dies.
final class TailBox: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    private var partial = ""
    private let limit: Int
    private let secrets: [String]
    private let skip: (String) -> Bool

    /// `secrets` are replaced wherever they appear; lines for which `skip` is true are dropped.
    init(limit: Int, secrets: [String] = [], skip: @escaping (String) -> Bool = { _ in false }) {
        self.limit = limit
        self.secrets = secrets.filter { $0.count >= 4 }
        self.skip = skip
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        // Lines are cleaned whole, so a URL split across two reads is still redacted.
        var parts = (partial + String(decoding: data, as: UTF8.self)).components(separatedBy: "\n")
        partial = String(parts.removeLast().suffix(2000))
        for part in parts { if let line = clean(part) { kept.append(line) } }
        if kept.count > limit { kept.removeFirst(kept.count - limit) }
    }

    private func clean(_ raw: String) -> String? {
        var out = Redact.secrets(raw)
        for secret in secrets { out = out.replacingOccurrences(of: secret, with: "***") }
        out = String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        return out.isEmpty || skip(out) ? nil : out
    }

    /// Oldest first.
    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        return kept + (clean(partial).map { [$0] } ?? [])
    }
}

/// System notifications, for trouble that happens while the main window is closed and for connections that drop.
enum SystemNotice {
    private static let delegate = NoticeDelegate()

    /// A bare binary from `swift build` has no bundle, and UserNotifications crashes without one.
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func prepare() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// Asks for permission the first time; says nothing when it was not given.
    /// `action` is carried in the notification and run when it is clicked.
    static func post(title: String, body: String, action: BannerAction? = nil) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                add(title, body, action)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { add(title, body, action) }
                }
            default:
                break
            }
        }
    }

    private static func add(_ title: String, _ body: String, _ action: BannerAction?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = Redact.secrets(body)
        if let action { content.userInfo = action.userInfo }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

private final class NoticeDelegate: NSObject, UNUserNotificationCenterDelegate {
    /// Shown even while the app is in front: the main window may still be closed.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    /// Clicking a notification brings up the main window and goes where the message points.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        var info: [String: String] = [:]
        for (key, value) in response.notification.request.content.userInfo {
            if let key = key as? String, let value = value as? String { info[key] = value }
        }
        Task { @MainActor in AppState.shared.open(BannerAction(userInfo: info)) }
        completionHandler()
    }
}

@MainActor
enum Dialog {
    /// Esc always cancels. A plain question is confirmed with Return.
    /// A `destructive` one is not: Return does nothing there and the confirming button answers to ⌘Return.
    /// `critical` adds the caution icon; keep it for production and for writes on live data.
    static func confirm(title: String, message: String, confirm: String, destructive: Bool = false, critical: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = critical ? .critical : (destructive ? .warning : .informational)
        let ok = alert.addButton(withTitle: confirm)
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1B}"
        cancel.keyEquivalentModifierMask = []
        ok.keyEquivalent = "\r"
        ok.keyEquivalentModifierMask = destructive ? [.command] : []
        ok.hasDestructiveAction = destructive
        if destructive {
            // No default button at all, so neither Return nor Enter can confirm.
            alert.layout()
            alert.window.defaultButtonCell = nil
        }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Copies text that contains a password; clipboard managers that honour the convention will not keep it in history.
    static func copySecret(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        // Taken off the clipboard again after a minute, unless something else was copied meanwhile.
        let mine = NSPasteboard.general.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if NSPasteboard.general.changeCount == mine { NSPasteboard.general.clearContents() }
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
