import AppKit
import SwiftUI

/// Right-pane page with everything about one connection: state, address, MCP, and the commands worth copying.
struct ConnectionDetailPage: View {
    @Environment(AppState.self) private var state
    let key: LinkKey

    var body: some View {
        let link = state.link(project: key.projectID, env: key.environmentID, relationship: key.relationship)
        let env = state.envInfo(project: key.projectID, env: key.environmentID)
        let project = state.project(key.projectID)
        let isDatabase = key.relationship.lowercased().hasPrefix("database")
        VStack(spacing: 0) {
            header(link, env: env, project: project)
            Divider().overlay(Palette.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let failure = link.failure {
                        DetailGroup("Last error") {
                            ErrorDetail(text: link.failureDetail ?? failure) {
                                Button("Try Again") { state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: true) }
                                Button("Dismiss") { state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: false) }
                            }
                        }
                    }

                    DetailGroup("Connection") {
                        InfoRow("Address", value: link.port.map { "127.0.0.1:\($0)" } ?? link.endpoint.map { "127.0.0.1:\($0.localPort) when connected" } ?? "Assigned on first connect",
                                mono: true, copy: link.port.map { "127.0.0.1:\($0)" })
                        InfoRow("Project", value: project?.displayName ?? key.projectID)
                        InfoRow("Project ID", value: key.projectID, mono: true, copy: key.projectID)
                        InfoRow("Environment", value: "\(env.title) (\(env.type.isEmpty ? "unknown type" : env.type))", warn: env.isProduction)
                        InfoRow("Environment ID", value: key.environmentID, mono: true, copy: key.environmentID)
                        InfoRow("Service", value: key.relationship, mono: true)
                        InfoRow("Account", value: project.map { state.accountName($0.accountID) } ?? "Unknown")
                        InfoRow("Opened by", value: link.port == nil ? "—" : (link.external != nil ? "Terminal (magento-cloud tunnel:open)" : "This app"), last: true)
                    }

                    if isDatabase { MCPSettingsCard(key: key, link: link, env: env) }

                    DetailGroup("Commands") {
                        let commands = commandList(link, env: env)
                        ForEach(Array(commands.enumerated()), id: \.offset) { index, item in
                            CommandRow(title: item.title, command: item.shown, last: index == commands.count - 1, secret: item.secret)
                        }
                    }

                    if let ep = link.endpoint {
                        DetailGroup("Saved ports") {
                            TunnelPortRow(endpoint: ep, locked: link.phase.map { !$0.isFailed } ?? false || (link.mcp.map { !$0.phase.isFailed } ?? false))
                                .id(ep.id)
                            HStack(spacing: 8) {
                                Text("Forgetting closes this connection. New ports are assigned the next time you connect, so an MCP URL registered in Claude will change.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Button("Forget Saved Ports…", role: .destructive) { forgetPorts(ep) }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                        }
                    }
                }
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 32).padding(.vertical, 24)
                .thinScrollers()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
    }

    private func header(_ link: AppState.LinkState, env: EnvInfo, project: Project?) -> some View {
        HStack(spacing: 14) {
            Button { state.detail = nil } label: {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Back (Esc)")
            .accessibilityLabel("Back")
            IconCircle(symbol: ServiceIcon.symbol(key.relationship), size: 48, tint: env.isProduction ? StatusColor.production : .primary,
                       brand: BrandIcon.forService(key.relationship))
            VStack(alignment: .leading, spacing: 3) {
                Text(key.relationship).font(.system(size: 19, weight: .semibold))
                HStack(spacing: 6) {
                    if env.isProduction { ProdBadge() }
                    (Text(env.title).foregroundStyle(env.isProduction ? StatusColor.production : Color.secondary)
                        + Text(" · " + (project?.displayName ?? key.projectID)).foregroundStyle(.secondary))
                        .font(.system(size: 14)).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if let mode = link.mcpMode { MCPBadge(mode: mode, production: env.isProduction) }
            StatusBadge(link: link)
            if link.port != nil, key.relationship.lowercased().hasPrefix("database") {
                Button { state.openMySQL(key) } label: { Label("MySQL", systemImage: "terminal") }
                    .buttonStyle(OutlineButtonStyle()).frame(width: 110)
                    .help("Open the MySQL client on this database, \(state.terminalPhrase(for: .mysql))")
            }
            connectButton(link, env: env)
        }
        .padding(.leading, 18).padding(.trailing, 32).padding(.top, 26).padding(.bottom, 20)
    }

    @ViewBuilder
    private func connectButton(_ link: AppState.LinkState, env: EnvInfo) -> some View {
        if link.port != nil {
            Button("Disconnect") { state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: false) }
                .buttonStyle(OutlineButtonStyle()).frame(width: 120)
        } else if link.isConnecting {
            Button("Cancel") { state.cancelConnect(key) }
                .buttonStyle(OutlineButtonStyle()).frame(width: 120)
                .help("Stop connecting")
        } else {
            Button(link.phase == .closing ? "Closing…" : (link.failure != nil ? "Try Again" : "Connect")) {
                state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: true)
            }
            .buttonStyle(OutlineButtonStyle(tint: Palette.blue)).frame(width: 120)
            .disabled(link.phase == .closing)
        }
    }

    /// Scoped to this one service, unlike the old sheet, which forgot every saved port of the environment.
    private func forgetPorts(_ ep: Endpoint) {
        if Dialog.confirm(title: "Forget the saved ports of \(state.label(for: ep))?",
                          message: "This connection and its MCP server will be closed. New ports are assigned the next time you connect, so an MCP URL registered in Claude will change.",
                          confirm: "Forget", destructive: true) {
            state.removeEndpoint(ep)
            // The page would reserve new ports for a database straight away; go back instead.
            state.detail = nil
        }
    }

    /// `shown` never contains a password; `secret` builds the real command only at the moment it is copied.
    struct Command {
        let title: String
        let shown: String
        var secret: (() -> String?)? = nil
    }

    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static let dots = "••••••••"

    /// The one "mysql" command of the app. `connected` is false when `port` is only the reserved one.
    static func mysqlCommand(port: Int, connected: Bool) -> Command {
        let who = connected ? TunnelInfo.identity(port: port) : nil
        let hasPassword = connected && (TunnelInfo.credentials(port: port).map { !$0.password.isEmpty } ?? false)
        if let who, hasPassword {
            let build: (String) -> String = { "mysql -h 127.0.0.1 -P \(port) -u \(who.user) -p\($0) \(who.database)".trimmingCharacters(in: .whitespaces) }
            return Command(title: "MySQL client · the password is filled in when you copy", shown: build(dots),
                           secret: { TunnelInfo.credentials(port: port).map { build(quote($0.password)) } })
        }
        return Command(title: connected ? "MySQL client" : "MySQL client · connect to fill in user and password",
                       shown: "mysql -h 127.0.0.1 -P \(port) -u \(who?.user ?? "<user>") -p \(who?.database ?? "")".trimmingCharacters(in: .whitespaces))
    }

    private func commandList(_ link: AppState.LinkState, env: EnvInfo) -> [Command] {
        let cli = state.cliPrefix(project: key.projectID)
        let target = "-p \(key.projectID) -e \(key.environmentID)"
        let app = link.endpoint?.app ?? link.external?.app
        let appArg = app.map { " -A \($0)" } ?? ""
        let rel = key.relationship.lowercased()
        let port = link.port ?? link.endpoint?.localPort
        var list: [Command] = []

        if let port {
            let who = link.port.flatMap { TunnelInfo.identity(port: $0) }
            let hasPassword = link.port.flatMap { TunnelInfo.credentials(port: $0) }.map { !$0.password.isEmpty } ?? false
            let dots = Self.dots
            if rel.hasPrefix("database") {
                list.append(Self.mysqlCommand(port: port, connected: link.port != nil))
            } else if rel.contains("valkey") || rel.contains("redis") {
                let name = ServiceKind.label(key.relationship) + " client"
                if hasPassword {
                    let user = (who?.user).flatMap { $0.isEmpty ? nil : " --user \($0)" } ?? ""
                    let build: (String) -> String = { "redis-cli -h 127.0.0.1 -p \(port)\(user) --pass \($0)" }
                    list.append(Command(title: name + " · the password is filled in when you copy", shown: build(dots),
                                        secret: { TunnelInfo.credentials(port: port).map { build(Self.quote($0.password)) } }))
                } else {
                    list.append(Command(title: name, shown: "redis-cli -h 127.0.0.1 -p \(port)"))
                }
            } else if rel.contains("search") {
                list.append(Command(title: "Cluster health", shown: "curl -s http://127.0.0.1:\(port)/_cluster/health?pretty"))
            }
        }
        if rel.hasPrefix("database"), let ep = link.endpoint {
            list.append(Command(title: "Claude MCP config entry (JSON)",
                                shown: "\"\(state.mcpName(ep))\": { \"type\": \"http\", \"url\": \"http://127.0.0.1:\(ep.mcpPort)/mcp\" }"))
        }
        list.append(Command(title: "Open this tunnel from a terminal", shown: "\(cli) tunnel:single \(target)\(appArg) -r \(key.relationship)" + (port.map { " --port \($0)" } ?? "")))
        list.append(Command(title: "SSH into the environment", shown: "\(cli) ssh \(target)\(appArg)"))
        return list
    }
}

struct StatusBadge: View {
    let link: AppState.LinkState

    var body: some View {
        let (text, color): (String, Color) = {
            if link.port != nil { return ("Connected", StatusColor.success) }
            switch link.phase {
            case .connecting: return ("Connecting", StatusColor.pending)
            case .closing: return ("Closing", StatusColor.pending)
            case .failed: return ("Failed", StatusColor.danger)
            default: return ("Not connected", .secondary)
            }
        }()
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(color == .secondary ? Color.secondary : Color.primary)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// A failure in full: several lines, monospaced, selectable, with a copy button and room for actions.
struct ErrorDetail<Actions: View>: View {
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(StatusColor.danger).accessibilityHidden(true)
                Text(text).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                CopyButton(text: text, help: "Copy error")
            }
            HStack(spacing: 8) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The fixed tunnel port of one service. The MCP port is edited in the MCP card.
struct TunnelPortRow: View {
    @Environment(AppState.self) private var state
    let endpoint: Endpoint
    let locked: Bool
    @State private var port = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Tunnel port").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                TextField("Tunnel port", text: $port)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                    .frame(width: 84).disabled(locked)
                    .onSubmit(save)
                if port != String(endpoint.localPort) && !locked {
                    Button("Save", action: save)
                    Button("Revert") { port = String(endpoint.localPort); error = nil }.buttonStyle(.link)
                }
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(StatusColor.danger).lineLimit(2)
                } else {
                    Text(locked ? "Disconnect to change it." : "Fixed for this service; it never changes on its own.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider().overlay(Palette.border)
        }
        .onAppear { port = String(endpoint.localPort) }
        .onChange(of: endpoint.localPort) { _, new in port = String(new); error = nil }
    }

    private func save() {
        guard !locked else { return }
        error = state.setPorts(endpoint, tunnel: Int(port.trimmingCharacters(in: .whitespaces)), mcp: endpoint.mcpPort)
    }
}

struct DetailGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 11, weight: .medium)).tracking(0.4).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) { content }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var mono = false
    var copy: String? = nil
    var warn = false
    var last = false

    init(_ label: String, value: String, mono: Bool = false, copy: String? = nil, warn: Bool = false, last: Bool = false) {
        self.label = label
        self.value = value
        self.mono = mono
        self.copy = copy
        self.warn = warn
        self.last = last
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                Text(value).font(.system(size: 13, design: mono ? .monospaced : .default))
                    .foregroundStyle(warn ? StatusColor.production : Color.primary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if warn { ProdBadge(compact: true) }
                Spacer(minLength: 4)
                if let copy { CopyButton(text: copy, help: "Copy \(label.lowercased())") }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            if !last { Divider().overlay(Palette.border) }
        }
    }
}

/// A command with what it does above it, shown in full (it wraps). Click anywhere on the row to copy.
struct CommandRow: View {
    let title: String
    let command: String
    var last = false
    var secret: (() -> String?)? = nil
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                if let real = secret?() { Dialog.copySecret(real) } else { Dialog.copy(command) }
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(command).font(.system(size: 12.5, design: .monospaced)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copied ? StatusColor.success : Color.secondary)
                        .opacity(hovering || copied ? 1 : 0.55)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(hovering ? Palette.chip.opacity(0.6) : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            // `command` is the shown form: a password in it is already dots.
            .help(command)
            .accessibilityLabel("Copy command: \(title)")
            .accessibilityValue(command)
            if !last { Divider().overlay(Palette.border) }
        }
    }
}

/// MCP for one database: the settings come first and stay editable until the server is started.
struct MCPSettingsCard: View {
    @Environment(AppState.self) private var state
    let key: LinkKey
    let link: AppState.LinkState
    let env: EnvInfo
    @State private var port = ""
    @State private var error: String?
    @State private var preparing = false

    var body: some View {
        let mcp = link.mcp
        // A crashed server's record is not a running server: the settings unlock and Start works again.
        let running = mcp.map { !$0.phase.isFailed } ?? false
        DetailGroup("MariaDB MCP") {
            if let ep = link.endpoint {
                row("Port") {
                    TextField("Port", text: $port)
                        .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                        .frame(width: 84).disabled(running)
                        .onSubmit { savePort(ep) }
                    if port != String(ep.mcpPort) && !running {
                        Button("Save") { savePort(ep) }
                        Button("Revert") { port = String(ep.mcpPort); error = nil }.buttonStyle(.link)
                    }
                    if let error {
                        Text(error).font(.system(size: 12)).foregroundStyle(StatusColor.danger).lineLimit(1)
                    } else {
                        Text(running ? "Stop MCP to change it." : "Fixed for this environment; it never changes on its own.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                row("Access") {
                    Picker("Access", selection: Binding(get: { ep.mcpWritable }, set: { state.setWritable(ep, $0) })) {
                        Text("Read-only").tag(false)
                        Text("Read & write").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if ep.isProduction && ep.mcpWritable {
                        Label("Writes allowed on PRODUCTION", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(StatusColor.production).lineLimit(1)
                    } else if running {
                        Text("Changing it restarts the server.").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if ep.isProduction {
                        Text("Read-only is the default on production.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                InfoRow("Name", value: state.mcpName(ep), mono: true, copy: state.mcpName(ep))
                InfoRow("URL", value: "http://127.0.0.1:\(ep.mcpPort)/mcp", mono: true, copy: "http://127.0.0.1:\(ep.mcpPort)/mcp")
                CommandRow(title: "Add to Claude Code (run once in the project folder)", command: state.claudeAddCommand(ep))

                if let failure = link.mcpFailure {
                    ErrorDetail(text: link.mcpFailureDetail ?? failure) {
                        if let log = revealable(link.mcpLogPath) {
                            Button("Reveal Log") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                                .help("Show the server's log file in Finder")
                        }
                        Button("Dismiss") { state.setMCP(project: key.projectID, env: env, relationship: key.relationship, on: false) }
                    }
                    Divider().overlay(Palette.border)
                }
                HStack(spacing: 10) {
                    Circle().fill(mcp?.phase == .open ? Color.green : (isFailure ? Color.red : Color.secondary.opacity(0.4))).frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(status).font(.system(size: 13)).foregroundStyle(isFailure ? StatusColor.danger : Color.primary).lineLimit(2)
                    if let mode = link.mcpMode { MCPBadge(mode: mode, production: ep.isProduction) }
                    Spacer()
                    if mcp?.phase == .connecting { ProgressView().controlSize(.small) }
                    if !isFailure, let log = revealable(link.mcpLogPath) {
                        Button("Reveal Log") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                            .buttonStyle(.link).help("Show the server's log file in Finder")
                    }
                    if running {
                        Button("Stop MCP") { state.setMCP(project: key.projectID, env: env, relationship: key.relationship, on: false) }
                            .buttonStyle(OutlineButtonStyle()).frame(width: 130)
                            .disabled(mcp?.phase == .closing)
                    } else {
                        Button(isFailure ? "Try Again" : "Start MCP") {
                            if port != String(ep.mcpPort) { savePort(ep); if error != nil { return } }
                            state.setMCP(project: key.projectID, env: env, relationship: key.relationship, on: true)
                        }
                        .buttonStyle(OutlineButtonStyle(tint: Palette.blue)).frame(width: 130)
                        .disabled(link.port == nil)
                        .help(link.port == nil ? "Connect the database first" : "")
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(mcp?.phase == .open ? Color.green.opacity(0.06) : Color.clear)
                .onAppear { port = String(ep.mcpPort) }
                .onChange(of: ep.mcpPort) { _, new in port = String(new) }
            } else {
                HStack(spacing: 8) {
                    if preparing { ProgressView().controlSize(.small) }
                    Text(preparing ? "Preparing MCP settings…" : "Could not prepare MCP settings for this database.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    Spacer()
                    if !preparing { Button("Try Again") { Task { await prepare() } } }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
        }
        .task { if link.endpoint == nil { await prepare() } }
    }

    private var isFailure: Bool { if case .failed = link.mcp?.phase { return true } else { return false } }

    private var status: String {
        switch link.mcp?.phase {
        case .open: return "Running · \(link.mcp?.readOnly == true ? "read-only" : "read & write")"
        case .connecting: return "Starting…"
        case .failed: return link.port == nil ? "Stopped with an error · connect the database to try again" : "Stopped with an error"
        case .closing: return "Stopping…"
        case nil: return link.port == nil ? "Stopped · connect the database to start it" : "Stopped"
        }
    }

    /// The log file if it exists, else its folder, else nothing to show.
    private func revealable(_ path: String?) -> URL? {
        guard let path else { return nil }
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        let folder = (path as NSString).deletingLastPathComponent
        return FileManager.default.fileExists(atPath: folder) ? URL(fileURLWithPath: folder) : nil
    }

    /// Settings are saved the first time the page is opened, so the port can be put into Claude before anything runs.
    private func prepare() async {
        preparing = true
        _ = await state.endpoint(project: key.projectID, env: env, relationship: key.relationship)
        preparing = false
    }

    private func savePort(_ ep: Endpoint) {
        error = state.setMCPPort(ep, Int(port.trimmingCharacters(in: .whitespaces)))
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                content()
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider().overlay(Palette.border)
        }
    }
}
