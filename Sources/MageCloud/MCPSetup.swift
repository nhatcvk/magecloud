import AppKit
import Foundation
import Observation

/// Where the MariaDB MCP server comes from when the app installs it.
enum MCPSource {
    static let repo = "https://github.com/MariaDB/mcp"
    /// A fixed commit, never a branch: the same code every time, and the one this app is tested with.
    static let commit = "3c533f636c1a0c7459992256cde2f3ee70362bc2"
    static var shortCommit: String { String(commit.prefix(7)) }
    static var archiveURL: URL { URL(string: "\(repo)/archive/\(commit).tar.gz")! }
    static let installGuide = URL(string: "https://docs.astral.sh/uv/getting-started/installation/")!
    /// Python packages of the server (it pulls in PyTorch), roughly.
    static let packagesSize = "about 900 MB"
    static let neededBytes: Int64 = 2_000_000_000
    /// The repository ships no lock file, so the app carries one: the exact package versions (with hashes) it is tested with.
    static var bundledLock: URL? { Bundle.main.url(forResource: "mariadb-mcp.uv", withExtension: "lock") }

    private static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MagentoCloudUI", isDirectory: true)
    }
    /// The folder the Install button fills.
    static var managedDirectory: URL { supportDir.appendingPathComponent("mariadb-mcp", isDirectory: true) }
    fileprivate static var stagingDirectory: URL { supportDir.appendingPathComponent("mariadb-mcp.partial", isDirectory: true) }
}

/// What a server folder is good for right now.
enum MCPFolderState: Equatable {
    case notSet
    /// The folder has no `src/server.py`.
    case notAServer
    /// The code is there, its Python packages are not.
    case needsPackages
    case ready

    static func of(_ path: String) -> MCPFolderState {
        guard !path.isEmpty else { return .notSet }
        let fm = FileManager.default
        guard fm.fileExists(atPath: path + "/src/server.py") else { return .notAServer }
        return fm.fileExists(atPath: path + "/.venv/bin/python") ? .ready : .needsPackages
    }
}

/// One thing the Mac must have before the server can be installed or run.
struct MCPRequirement: Identifiable, Equatable {
    let id: String
    let title: String
    /// What was found (a version, a size); nil when it is missing.
    var found: String?
    /// Why it is needed and what to do, shown only when it is missing.
    var hint: String = ""
    /// A command the user can paste into a terminal to fix it.
    var command: String?
    var guide: URL?
    var ok: Bool { found != nil }

    static func checkAll() async -> [MCPRequirement] {
        var uv = MCPRequirement(id: "uv", title: "uv")
        if let path = Shell.which("uv") {
            let version = (try? await Shell.run(path, ["--version"], env: ["PATH": Shell.searchPath], timeout: 10))
                .flatMap { $0.ok ? $0.stdout.split(separator: "\n").first.map(String.init) : nil }
            uv.found = version ?? (path as NSString).abbreviatingWithTildeInPath
        } else {
            uv.hint = "uv runs the server and downloads Python 3.11 for it. Install it, then check again."
            uv.command = Shell.which("brew") != nil ? "brew install uv" : nil
            uv.guide = MCPSource.installGuide
        }

        var disk = MCPRequirement(id: "disk", title: "Free disk space")
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let freeText = free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        if let free, free < MCPSource.neededBytes {
            disk.hint = "Only \(freeText ?? "a little") is free. The server and its Python packages need about 2 GB."
        } else {
            disk.found = freeText.map { "\($0) free" } ?? "Enough"
        }
        return [uv, disk]
    }
}

/// Installs the MariaDB MCP server into the app's own folder, or the Python packages of a folder the user chose.
@MainActor
@Observable
final class MCPSetup {
    enum Step: Equatable {
        case checking, downloading, unpacking, packages

        var text: String {
            switch self {
            case .checking: return "Checking what is needed…"
            case .downloading: return "Downloading the server…"
            case .unpacking: return "Unpacking…"
            case .packages: return "Installing Python packages (\(MCPSource.packagesSize)). This can take several minutes…"
            }
        }
    }

    /// Nil when nothing is running.
    var step: Step?
    /// Result of the last check; empty before the first one.
    var requirements: [MCPRequirement] = []
    /// One line on why the last attempt stopped, and the tool's own last lines.
    var error: String?
    var errorDetail: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isBusy: Bool { step != nil }
    var missing: [MCPRequirement] { requirements.filter { !$0.ok } }

    func refreshRequirements() async {
        guard !isBusy else { return }
        requirements = await MCPRequirement.checkAll()
    }

    /// Downloads the server into the app's folder (unless it is already there) and installs its packages.
    func install() { start { try await $0.runInstall() } }

    /// Installs only the Python packages, for a folder that already has the code.
    func installPackages(in directory: String) {
        start { setup in
            try await setup.requireEverything()
            try await setup.syncPackages(in: directory)
            AppState.shared.log("Installed the Python packages of the MCP server in \((directory as NSString).abbreviatingWithTildeInPath)")
        }
    }

    func cancel() { task?.cancel() }

    private func start(_ work: @escaping @MainActor (MCPSetup) async throws -> Void) {
        guard task == nil else { return }
        error = nil
        errorDetail = nil
        task = Task {
            do {
                try await work(self)
            } catch is CancellationError {
                // The user stopped it; nothing to report.
            } catch let failure as Failure {
                error = failure.title
                errorDetail = failure.detail
                AppState.shared.log("MCP server install stopped: \(failure.title)")
            } catch let other {
                if !Task.isCancelled && (other as? URLError)?.code != .cancelled {
                    error = "The download failed"
                    errorDetail = other.localizedDescription
                    AppState.shared.log("MCP server install stopped: \(other.localizedDescription)")
                }
            }
            try? FileManager.default.removeItem(at: MCPSource.stagingDirectory)
            step = nil
            task = nil
        }
    }

    private struct Failure: Error {
        let title: String
        var detail: String?
    }

    /// Stops with the list of missing things on screen when something is not there.
    private func requireEverything() async throws {
        step = .checking
        requirements = await MCPRequirement.checkAll()
        try Task.checkCancellation()
        // The list itself is the message; no error line on top of it.
        if !missing.isEmpty { throw CancellationError() }
    }

    private func runInstall() async throws {
        try await requireEverything()
        let fm = FileManager.default
        let target = MCPSource.managedDirectory

        if MCPFolderState.of(target.path) == .notSet || MCPFolderState.of(target.path) == .notAServer {
            step = .downloading
            let (file, response) = try await URLSession.shared.download(from: MCPSource.archiveURL)
            defer { try? fm.removeItem(at: file) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw Failure(title: "The download failed", detail: "GitHub answered \(code) for \(MCPSource.archiveURL.absoluteString)")
            }
            try Task.checkCancellation()

            step = .unpacking
            let staging = MCPSource.stagingDirectory
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // The archive holds one top folder; its contents go straight into the staging folder.
            let unpack = try await Shell.run("/usr/bin/tar", ["-xzf", file.path, "-C", staging.path, "--strip-components", "1"],
                                             env: ["PATH": "/usr/bin:/bin"], timeout: 120)
            guard unpack.ok, fm.fileExists(atPath: staging.path + "/src/server.py") else {
                throw Failure(title: "The download could not be unpacked", detail: unpack.ok ? "src/server.py is not in the archive." : unpack.failureSummary)
            }
            let lock = staging.appendingPathComponent("uv.lock")
            if !fm.fileExists(atPath: lock.path), let bundled = MCPSource.bundledLock { try fm.copyItem(at: bundled, to: lock) }
            // Something else sits where the server goes (a broken earlier attempt): to the Trash, never deleted.
            if fm.fileExists(atPath: target.path) {
                do { try fm.trashItem(at: target, resultingItemURL: nil) } catch {
                    throw Failure(title: "The old folder is in the way", detail: "Move \(target.path) away, then install again.")
                }
            }
            try fm.moveItem(at: staging, to: target)
            AppState.shared.log("Downloaded the MCP server (\(MCPSource.shortCommit)) to \((target.path as NSString).abbreviatingWithTildeInPath)")
        }

        try await syncPackages(in: target.path)
        AppState.shared.registry.settings.mcpDirectory = target.path
        AppState.shared.save()
        AppState.shared.log("MCP server installed in \((target.path as NSString).abbreviatingWithTildeInPath)")
    }

    private func syncPackages(in directory: String) async throws {
        guard let uv = Shell.which("uv") else { throw Failure(title: "uv is not installed") }
        step = .packages
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Shell.searchPath
        env["VIRTUAL_ENV"] = nil
        // --frozen: exactly the versions in the folder's uv.lock, nothing newer. Without a lock file uv picks the versions itself.
        let locked = FileManager.default.fileExists(atPath: directory + "/uv.lock")
        let sync = try await Shell.run(uv, ["sync"] + (locked ? ["--frozen"] : []) + ["--no-progress"], env: env, cwd: directory, timeout: 3600)
        guard sync.ok, MCPFolderState.of(directory) == .ready else {
            let lines = Redact.secrets(sync.stderr).split(separator: "\n").suffix(12).joined(separator: "\n")
            throw Failure(title: "The Python packages could not be installed", detail: lines.isEmpty ? sync.failureSummary : lines)
        }
    }
}
