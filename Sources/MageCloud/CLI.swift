import AppKit
import Foundation

struct CLIResult {
    let status: Int32
    let stdout: String
    let stderr: String
    /// Set when the command was stopped because it ran longer than this many seconds.
    var timedOutAfter: TimeInterval? = nil
    var ok: Bool { status == 0 && timedOutAfter == nil }

    /// Short, secret-free reason for a failure.
    var failureSummary: String {
        if let seconds = timedOutAfter { return "No answer after \(Int(seconds)) seconds." }
        let text = Redact.secrets(stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stdout : stderr)
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let summary = String(lines.prefix(3).joined(separator: " ").prefix(400))
        return summary.isEmpty ? "The CLI stopped without saying why (exit code \(status))." : summary
    }

    /// True only when the output plainly says there is no session. Anything unclear (network, timeout, CLI trouble) is not "signed out".
    var saysSignedOut: Bool {
        guard timedOutAfter == nil, status != 0 else { return false }
        let text = (stderr + "\n" + stdout).lowercased()
        let elsewhere = ["could not resolve", "timed out", "timeout", "connection refused", "connection reset", "failed to connect",
                         "unable to connect", "network is", "curl error", "ssl", "certificate", "proxy", "command not found",
                         "php", "permission denied", "no such file", "service unavailable", "bad gateway", "internal server error"]
        if elsewhere.contains(where: text.contains) { return false }
        let markers = ["not logged in", "log in", "login", "logged out", "authentication is required",
                       "invalid refresh token", "session has expired", "session expired"]
        return markers.contains(where: text.contains)
    }
}

enum CLIError: LocalizedError {
    case notInstalled
    case notAllowed(String)
    case invalidArgument(String)
    /// The CLI ran and reported a failure; the text is already secret-free.
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: return "magento-cloud CLI was not found."
        case .notAllowed(let c): return "Command not allowed: \(c)"
        case .invalidArgument(let a): return "Invalid argument: \(a)"
        case .failed(let reason): return reason
        }
    }
}

/// Turns raw CLI, SSH and server output into one short sentence a person can act on.
/// The raw text stays in the activity log and in the details of a failed connection.
enum Plain {
    private static let known: [(needles: [String], says: String)] = [
        (["invalid refresh token", "session has expired", "session expired", "not logged in", "authentication is required",
          "login required", "loginrequiredexception", "please log in", "logged out"],
         "The session has expired. Sign in again."),
        (["permission denied (publickey", "host key verification failed"],
         "The SSH key was rejected. Sign in again to renew it."),
        (["could not resolve", "name or service not known", "network is unreachable", "no route to host", "network is down"],
         "No network connection, or the server can't be reached."),
        (["timed out", "timeout", "no answer"],
         "The server took too long to answer."),
        (["address already in use"],
         "The port is already in use."),
        (["connection refused"],
         "The connection was refused."),
        (["connection reset", "broken pipe", "connection closed", "closed by remote host", "failed to connect", "unable to connect"],
         "The server closed the connection."),
        (["certificate", "ssl error", "ssl connect", "ssl:"],
         "A secure connection could not be made."),
        (["bad gateway", "service unavailable", "internal server error", "gateway time"],
         "Magento Cloud is having trouble. Try again later."),
        (["project not found", "environment not found", "no environments found", "specified project", "specified environment"],
         "The project or environment was not found."),
        (["not active", "inactive"],
         "The environment is not active."),
        (["forbidden", "access denied", "permission denied", "not authorized", "unauthorized"],
         "This account doesn't have access."),
        (["command not found", "no such file or directory"],
         "A required program or file is missing."),
    ]

    /// True when the text says the account has to sign in again.
    static func sessionExpired(_ raw: String) -> Bool { reason(raw) == known[0].says }

    /// For several lines of output: a known reason anywhere in them wins, otherwise the last line is the one that says why.
    static func reason(lines: [String]) -> String? {
        guard let last = lines.last else { return nil }
        let lower = Redact.secrets(lines.joined(separator: "\n")).lowercased()
        if let hit = known.first(where: { $0.needles.contains(where: lower.contains) }) { return hit.says }
        return reason(last)
    }

    static func reason(_ raw: String) -> String {
        let text = Redact.secrets(raw)
        let lower = text.lowercased()
        if let hit = known.first(where: { $0.needles.contains(where: lower.contains) }) { return hit.says }
        // Unknown trouble: the first line that says something, without exception names and prefixes.
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var line = lines.first { $0.rangeOfCharacter(from: .letters) != nil } ?? ""
        line = line.replacingOccurrences(of: "^(\\[[^\\]]*\\]\\s*|(error|fatal|warning)\\s*:\\s*)+", with: "",
                                         options: [.regularExpression, .caseInsensitive])
        if let end = line.range(of: ". ") { line = String(line[..<end.lowerBound]) + "." }
        if line.isEmpty { return "Something went wrong. See the Audit Log for details." }
        return line.count > 110 ? String(line.prefix(109)) + "…" : line
    }
}

enum Redact {
    /// Removes credentials from URLs (scheme://user:pass@host) before anything is shown or logged.
    static func secrets(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "://[^\\s/@]+@", with: "://***@", options: .regularExpression)
        // user:password@ where the password itself holds a slash.
        out = out.replacingOccurrences(of: "://[^\\s/@:]+:[^\\s@]+@", with: "://***@", options: .regularExpression)
        out = out.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        return out
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()
    var data: Data {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Lets a cancelled task (or the timeout) stop the process another thread is waiting for.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var expired = false

    /// Called once the process is running. A cancellation that arrived earlier stops it right away.
    func attach(_ p: Process) {
        lock.lock(); process = p; let stop = cancelled; lock.unlock()
        if stop, p.isRunning { Self.stop(p) }
    }
    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        if let p, p.isRunning { Self.stop(p) }
    }
    func expire() {
        lock.lock(); let p = process; if let p, p.isRunning { expired = true }; lock.unlock()
        if let p, p.isRunning { Self.stop(p) }
    }
    /// The program and everything it started (the CLI's ssh, uv's python), off the caller's thread: it may be the main one.
    private static func stop(_ p: Process) {
        let pid = p.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { Shell.stopTree(pid) }
    }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var isExpired: Bool { lock.lock(); defer { lock.unlock() }; return expired }
}

enum Shell {
    static var searchPath: String {
        let home = NSHomeDirectory()
        let extra = ["\(home)/.magento-cloud/bin", "/opt/homebrew/bin", "/opt/homebrew/opt/php@8.3/bin",
                     "/usr/local/bin", "\(home)/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (current + extra).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    static func which(_ name: String) -> String? {
        for dir in searchPath.split(separator: ":") {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// Runs a program with an argument array (never through a shell) and collects its output.
    /// Cancelling the calling task stops the program and throws `CancellationError`.
    static func run(_ exe: String, _ args: [String], env: [String: String], cwd: String? = nil,
                    timeout: TimeInterval = 90) async throws -> CLIResult {
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    if box.isCancelled { cont.resume(throwing: CancellationError()); return }
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: exe)
                    p.arguments = args
                    p.environment = env
                    if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
                    let out = Pipe(), err = Pipe()
                    p.standardOutput = out
                    p.standardError = err
                    p.standardInput = FileHandle.nullDevice
                    do { try p.run() } catch { cont.resume(throwing: error); return }
                    box.attach(p)

                    let outBox = DataBox(), errBox = DataBox()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async { outBox.data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                    group.enter()
                    DispatchQueue.global().async { errBox.data = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

                    let killer = DispatchWorkItem { box.expire() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    p.waitUntilExit()
                    killer.cancel()
                    if box.isCancelled { cont.resume(throwing: CancellationError()); return }
                    // A child that outlives the program can keep the pipes open: after a stop, take what has arrived and move on.
                    if box.isExpired { _ = group.wait(timeout: .now() + 2) } else { _ = group.wait(timeout: .now() + 15) }
                    cont.resume(returning: CLIResult(status: p.terminationStatus,
                                                     stdout: String(decoding: outBox.data, as: UTF8.self),
                                                     stderr: String(decoding: errBox.data, as: UTF8.self),
                                                     timedOutAfter: box.isExpired ? timeout : nil))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    static func childPIDs(of pid: Int32) -> [Int32] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(pid)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
    }

    static func commandLine(of pid: Int32) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "command=", "-p", String(pid)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The process and everything it started, children before parents.
    static func treePIDs(of pid: Int32) -> [Int32] {
        childPIDs(of: pid).flatMap(treePIDs(of:)) + [pid]
    }

    /// Stops a process and everything it started (the CLI's ssh child, uv's python child).
    /// Whatever is still there after `killAfter` seconds is killed, so nothing is left hanging on to a port.
    static func stopTree(_ pid: Int32, killAfter: TimeInterval = 4) {
        let pids = treePIDs(of: pid)
        for p in pids { kill(p, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + killAfter) {
            for p in pids where isAlive(p) { kill(p, SIGKILL) }
        }
    }

    /// For the moment the app quits: asks, waits up to `wait` seconds, then kills what is left. Blocks the caller.
    static func stopTreesNow(_ roots: [Int32], wait: TimeInterval = 1.5) {
        let pids = roots.flatMap(treePIDs(of:))
        guard !pids.isEmpty else { return }
        for p in pids { kill(p, SIGTERM) }
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline, pids.contains(where: isAlive) { usleep(50_000) }
        for p in pids where isAlive(p) { kill(p, SIGKILL) }
    }

    /// True when something listens on 127.0.0.1:port. Found by trying to take the port, so no connection is made:
    /// asking a tunnel this way never reaches the database behind it.
    static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var yes: Int32 = 1   // so a port that was closed a moment ago does not count as taken
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result != 0 && errno == EADDRINUSE
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    static func isPortOpen(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }
}

/// Thin wrapper around the unmodified magento-cloud CLI. Only the commands below can be run.
struct MagentoCLI {
    static let allowed: Set<String> = [
        "auth:info", "auth:browser-login", "auth:logout",
        "project:list", "environment:list", "app:list", "environment:relationships",
        "tunnel:single", "tunnel:list",
        "environment:ssh",      // only with --pipe: prints the SSH address, never connects
    ]

    let executable: String

    static func locate() -> MagentoCLI? {
        Shell.which("magento-cloud").map(MagentoCLI.init(executable:))
    }

    func environment(session: String, interactive: Bool = false, keepAlive: Bool = false) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Shell.searchPath
        // A token in the app's own environment would make every account the same one.
        for name in ["MAGENTO_CLOUD_CLI_TOKEN", "MAGENTO_CLOUD_CLI_API_TOKEN"] { env[name] = nil }
        env["MAGENTO_CLOUD_CLI_SESSION_ID"] = session
        env["MAGENTO_CLOUD_CLI_UPDATES_CHECK"] = "0"
        if !interactive { env["MAGENTO_CLOUD_CLI_NO_INTERACTION"] = "1" }
        if keepAlive {
            env["MAGENTO_CLOUD_CLI_SSH_OPTIONS"] = "ServerAliveInterval 30\nServerAliveCountMax 3\nExitOnForwardFailure yes"
        }
        return env
    }

    func check(_ command: String, _ args: [String]) throws {
        guard Self.allowed.contains(command) else { throw CLIError.notAllowed(command) }
        // No option may smuggle in remote exposure of forwarded ports.
        if args.contains("-g") || args.contains("--gateway-ports") { throw CLIError.invalidArgument("gateway-ports") }
        // From inside the app, SSH is only ever asked for its address. The shell itself opens in the user's terminal.
        if command == "environment:ssh", !args.contains("--pipe") { throw CLIError.notAllowed("environment:ssh without --pipe") }
    }

    func run(_ command: String, _ args: [String] = [], session: String, timeout: TimeInterval = 90) async throws -> CLIResult {
        try check(command, args)
        return try await Shell.run(executable, [command] + args, env: environment(session: session), timeout: timeout)
    }

    // MARK: Typed queries
    // Each of these throws `CLIError.failed` with a readable reason when the CLI reports a failure,
    // so an empty answer always means "really empty".

    /// Runs a query and throws unless it succeeded.
    private func query(_ command: String, _ args: [String], session: String, timeout: TimeInterval = 90) async throws -> CLIResult {
        let r = try await run(command, args, session: session, timeout: timeout)
        guard r.ok else { throw CLIError.failed(r.failureSummary) }
        return r
    }

    /// Rows were printed but none could be used: treat it as a failure, never as an empty list.
    private func unreadable(_ command: String, _ r: CLIResult, parsed: Int) throws {
        if parsed == 0, !r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw CLIError.failed("Could not read the output of \(command).")
        }
    }

    /// The signed-in user, or nil when the CLI plainly says there is no session.
    /// Throws when the session could not be checked (network, timeout, CLI trouble): that is not "signed out".
    /// `refresh` asks the server instead of the CLI's short-lived cache: use it when a failure suggests the session is gone.
    func authUser(session: String, refresh: Bool = false) async throws -> String? {
        // --no-auto-login: without a session the CLI prints nothing and exits 0, instead of an error text to interpret.
        let r = try await run("auth:info", ["--no-auto-login", "--format", "csv", "--no-header"] + (refresh ? ["--refresh"] : []),
                              session: session, timeout: 40)
        guard r.ok else {
            if r.saysSignedOut { return nil }
            throw CLIError.failed(r.failureSummary)
        }
        if r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let rows = CSV.parse(r.stdout)
        let dict = Dictionary(rows.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }, uniquingKeysWith: { a, _ in a })
        guard let user = dict["email"] ?? dict["username"] ?? dict["id"], !user.isEmpty else {
            throw CLIError.failed("Could not read the account from auth:info.")
        }
        return user
    }

    func projects(session: String) async throws -> [Project] {
        let r = try await query("project:list", ["--format", "csv", "--no-header", "--columns", "id,title,region", "--count", "0"],
                                session: session)
        let list: [Project] = CSV.parse(r.stdout).compactMap { row in
            guard row.count >= 3, Validate.identifier(row[0]) else { return nil }
            return Project(id: row[0], title: row[1], region: row[2], accountID: session)
        }
        try unreadable("project:list", r, parsed: list.count)
        return list
    }

    func environments(project: String, session: String) async throws -> [EnvInfo] {
        let r = try await query("environment:list", ["-p", project, "--format", "csv", "--no-header",
                                                     "--columns", "id,title,status,type", "--no-inactive"], session: session)
        let list: [EnvInfo] = CSV.parse(r.stdout).compactMap { row in
            guard row.count >= 4, Validate.identifier(row[0]) else { return nil }
            return EnvInfo(id: row[0], title: row[1], status: row[2], type: row[3])
        }
        try unreadable("environment:list", r, parsed: list.count)
        return list
    }

    func apps(project: String, environment: String, session: String) async throws -> [String] {
        let r = try await query("app:list", ["-p", project, "-e", environment, "--format", "csv", "--no-header"], session: session)
        return CSV.parse(r.stdout).compactMap { $0.first }.filter(Validate.identifier)
    }

    /// Relationship names only. The values (which contain passwords) are discarded immediately.
    func relationshipNames(project: String, environment: String, app: String, session: String) async throws -> [String] {
        let r = try await query("environment:relationships", ["-p", project, "-e", environment, "-A", app], session: session)
        return r.stdout.split(separator: "\n").compactMap { line in
            guard let first = line.first, !first.isWhitespace, line.hasSuffix(":") else { return nil }
            let name = String(line.dropLast())
            return Validate.identifier(name) ? name : nil
        }
    }

    /// Instance numbers of the environment's nodes: "1", "2", "3" on a Pro cluster (production, staging), empty when there is a single host.
    func sshInstances(project: String, environment: String, session: String) async throws -> [String] {
        let r = try await query("environment:ssh", ["--pipe", "--all", "-p", project, "-e", environment], session: session, timeout: 40)
        let lines = r.stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("@") }
        guard !lines.isEmpty else { throw CLIError.failed("Could not read the output of environment:ssh.") }
        // A node's address starts with its number: 2.ent-<project>-<environment>-<hash>@ssh.<region>.magento.cloud
        var seen = Set<String>()
        return lines.compactMap { line -> String? in
            guard let dot = line.firstIndex(of: "."), let at = line.firstIndex(of: "@"), dot < at else { return nil }
            let number = String(line[..<dot])
            guard !number.isEmpty, number.count <= 3, number.allSatisfy(\.isNumber), seen.insert(number).inserted else { return nil }
            return number
        }
    }
}

/// The terminal apps an SSH session can be opened in. Only the installed ones are offered.
/// What a terminal is opened for. The app to use is remembered per kind, not per connection.
enum TerminalUse: String, CaseIterable, Identifiable {
    case ssh, mysql

    var id: String { rawValue }
    var title: String { self == .ssh ? "SSH" : "MySQL" }
}

/// One "which terminal app?" question. `retry` runs the action again with the answer.
struct TerminalAsk: Identifiable {
    let id = UUID()
    let use: TerminalUse
    let subject: String
    let apps: [TerminalApp]
    let preselected: TerminalApp
    let retry: (TerminalApp) -> Void
}

enum TerminalApp: String, CaseIterable, Identifiable {
    case terminal = "com.apple.Terminal"
    case iterm = "com.googlecode.iterm2"
    case ghostty = "com.mitchellh.ghostty"
    case kitty = "net.kovidgoyal.kitty"
    case alacritty = "org.alacritty"
    case wezterm = "com.github.wez.wezterm"
    case cmux = "com.cmuxterm.app"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terminal: return "Terminal"
        case .iterm: return "iTerm"
        case .ghostty: return "Ghostty"
        case .kitty: return "kitty"
        case .alacritty: return "Alacritty"
        case .wezterm: return "WezTerm"
        case .cmux: return "cmux"
        }
    }

    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) }

    /// The app's own icon, as Finder shows it.
    var icon: NSImage? { appURL.map { NSWorkspace.shared.icon(forFile: $0.path) } }


    static var installed: [TerminalApp] { allCases.filter { $0.appURL != nil } }

    /// The chosen app if it is still installed, otherwise Terminal (which is always there).
    static func resolve(_ bundleID: String?) -> TerminalApp {
        if let bundleID, let app = TerminalApp(rawValue: bundleID), app.appURL != nil { return app }
        return .terminal
    }

    /// Whether several shells can be put side by side in one window. The other apps get one window per shell.
    var splits: Bool { self == .iterm || self == .cmux }

    /// Runs each executable script in its own shell: side by side in one new window (a new workspace in cmux) when the app can split,
    /// otherwise one window per script. Terminal opens the file, iTerm and cmux are asked over AppleScript, the others take it as the program to start.
    /// The scripts' paths must have no spaces or quotes: iTerm reads one as a command line, cmux types it into a shell.
    func run(scripts: [URL], failed: @escaping @Sendable (String) -> Void) {
        guard let app = appURL else { failed("\(title) is not installed."); return }
        guard !scripts.isEmpty else { return }
        let done: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in
            if let error { failed(error.localizedDescription) }
        }
        let openFiles: @Sendable () -> Void = {
            NSWorkspace.shared.open(scripts, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: done)
        }
        let launch: ([String]) -> Void = { arguments in
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = arguments
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: app, configuration: config, completionHandler: done)
        }
        // Asked over AppleScript the app just runs the scripts; macOS asks once whether this app may control it.
        let ask: ([String], @escaping @Sendable () -> Void) -> Void = { lines, refused in
            let args = lines.flatMap { ["-e", $0] } + ["--"] + scripts.map(\.path)
            Task.detached {
                let r = try? await Shell.run("/usr/bin/osascript", args, env: ProcessInfo.processInfo.environment, timeout: 120)
                if r?.ok != true { refused() }
            }
        }
        switch self {
        case .terminal:
            openFiles()
        case .iterm:
            // iTerm asks "OK to run?" every time a script file is opened with it, so that is only the fallback.
            // Each split halves the newest pane; iTerm has no command to even them out.
            ask(["on run argv", "tell application id \"\(rawValue)\"", "activate",
                 "set w to (create window with default profile command (item 1 of argv))",
                 "set s to current session of w",
                 "repeat with i from 2 to (count of argv)",
                 "tell s to set n to (split vertically with default profile command (item i of argv))",
                 "set s to n",
                 "end repeat", "end tell", "end run"], openFiles)
        case .cmux:
            // cmux's own CLI only answers processes started inside cmux, and it cannot open a script file, so AppleScript is the one way in.
            // The path is typed into the new shell, which stays open after the session ends.
            ask(["on run argv", "tell application id \"\(rawValue)\"", "activate",
                 "set t to (new tab)", "select tab t",
                 "set term to focused terminal of t",
                 "input text ((item 1 of argv) & linefeed) to term",
                 "repeat with i from 2 to (count of argv)",
                 "set term to (split term direction right)",
                 "input text ((item i of argv) & linefeed) to term",
                 "end repeat",
                 "try", "perform action \"equalize_splits\" on term", "end try",
                 "end tell", "end run"]) { failed("cmux did not open the session. Allow MageCloud to control cmux in System Settings › Privacy & Security › Automation.") }
        case .ghostty, .alacritty:
            for script in scripts { launch(["-e", script.path]) }
        case .kitty:
            for script in scripts { launch([script.path]) }
        case .wezterm:
            for script in scripts { launch(["start", "--", script.path]) }
        }
    }
}

enum CSV {
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var chars = text.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? chars.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let next = chars.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" { row.append(field); field = ""; if row != [""] { rows.append(row) }; row = [] }
            else if c != "\r" { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

/// Google Chrome profiles, so the sign-in page can be opened where the right Adobe account is signed in.
enum Chrome {
    static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") }

    /// Empty when Chrome is not installed or its profile list cannot be read.
    static func profiles() -> [ChromeProfile] {
        guard appURL != nil,
              let data = FileManager.default.contents(atPath: NSHomeDirectory() + "/Library/Application Support/Google/Chrome/Local State"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        let order = profile["profiles_order"] as? [String] ?? []
        return cache.map { dir, info in
            ChromeProfile(id: dir, name: info["name"] as? String ?? dir, email: info["user_name"] as? String ?? "")
        }.sorted { a, b in
            let ia = order.firstIndex(of: a.id) ?? Int.max, ib = order.firstIndex(of: b.id) ?? Int.max
            return ia != ib ? ia < ib : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Display name of the browser that opens web links by default, e.g. "Safari".
    static var defaultBrowserName: String? {
        guard let probe = URL(string: "https://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return nil }
        return app.deletingPathExtension().lastPathComponent
    }

    /// Opens the URL in one profile. A new instance is requested so the arguments are passed on; Chrome hands them to the one already running.
    static func open(_ url: URL, profile: String) -> Bool {
        guard let app = appURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--profile-directory=\(profile)", url.absoluteString]
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config)
        return true
    }
}

/// Reads the CLI's own tunnel-info.json (shared by all sessions).
enum TunnelInfo {
    struct Credentials { let username: String; let password: String; let database: String }

    static var path: String { NSHomeDirectory() + "/.magento-cloud/tunnel-info.json" }

    private static func entries() -> [[String: Any]] {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let list = json as? [[String: Any]] { return list }
        if let dict = json as? [String: Any] { return dict.values.compactMap { $0 as? [String: Any] } }
        return []
    }

    /// Entries whose tunnel is still running. A dead one may name the same port with another database's credentials.
    private static func live() -> [[String: Any]] {
        entries().filter { e in int(e["pid"]).map { Shell.isAlive(Int32($0)) } ?? false }
    }

    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func list() -> [ExternalTunnel] {
        entries().compactMap { e in
            guard let p = e["projectId"] as? String, let env = e["environmentId"] as? String,
                  let app = e["appName"] as? String, let rel = e["relationship"] as? String,
                  let port = int(e["localPort"]), let pid = int(e["pid"]), Shell.isAlive(Int32(pid)) else { return nil }
            return ExternalTunnel(projectID: p, environmentID: env, app: app, relationship: rel, localPort: port, pid: Int32(pid))
        }.sorted { $0.localPort < $1.localPort }
    }

    /// Looked up at the moment an MCP server starts; the result is handed to the child process and dropped.
    static func credentials(port: Int) -> Credentials? {
        for e in live() where int(e["localPort"]) == port {
            guard let s = e["service"] as? [String: Any], let user = s["username"] as? String,
                  let pass = s["password"] as? String else { continue }
            return Credentials(username: user, password: pass, database: (s["path"] as? String) ?? "")
        }
        return nil
    }

    /// User and database name only (no password), for building copyable commands.
    static func identity(port: Int) -> (user: String, database: String)? {
        for e in live() where int(e["localPort"]) == port {
            guard let s = e["service"] as? [String: Any], let user = s["username"] as? String else { continue }
            return (user, (s["path"] as? String) ?? "")
        }
        return nil
    }

    /// The CLI writes this file world-readable although it holds database passwords.
    static func tightenPermissions() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}
