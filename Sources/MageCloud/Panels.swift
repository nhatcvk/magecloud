import AppKit
import SwiftUI

// MARK: Menu bar (a standard menu, so connecting does not require opening the window)

struct MenuBarContent: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let managed = state.tunnels.values.filter { $0.phase == .open || $0.phase == .connecting }.sorted { $0.since < $1.since }
        let outside = state.unmanagedExternal

        let failed = state.failedLinks

        if managed.isEmpty && outside.isEmpty {
            Text("No Connections")
        }
        ForEach(managed) { t in
            let mcp = state.mcps[t.id]
            Menu(title(t)) {
                Button("Copy Address") { Dialog.copy("127.0.0.1:\(t.endpoint.localPort)") }
                if t.endpoint.isDatabase {
                    if let mcp, mcp.phase == .open {
                        Text(mcpLine(mcp.mode, production: t.endpoint.isProduction))
                        Button("Copy MCP URL") { Dialog.copy(mcp.url) }
                        Button("Stop MCP") { state.stopMCP(t.id) }
                    } else if let mcp, mcp.phase == .connecting || mcp.phase == .closing {
                        Text(mcp.phase == .connecting ? "MCP server is starting…" : "MCP server is stopping…")
                    } else {
                        Button(mcp == nil ? "Start MCP" : "Start MCP Again") { Task { await state.startMCP(t.endpoint) } }.disabled(t.phase != .open)
                    }
                }
                Button("Show Details") { show(LinkKey(projectID: t.endpoint.projectID, environmentID: t.endpoint.environmentID, relationship: t.endpoint.relationship)) }
                Divider()
                if t.phase == .connecting {
                    Button("Cancel Connecting") { state.cancelConnect(t.endpoint) }
                } else {
                    Button("Disconnect") { state.disconnect(t.endpoint) }
                }
            }
        }
        if !outside.isEmpty {
            Section("Opened from a Terminal") {
                ForEach(outside) { t in
                    let production = state.environmentType(project: t.projectID, env: t.environmentID).lowercased() == "production"
                    Menu("\(production ? Self.prodPrefix : "")\(state.project(t.projectID)?.displayName ?? t.projectID) · \(t.environmentID) · \(t.relationship)  —  :\(String(t.localPort))") {
                        Button("Copy Address") { Dialog.copy("127.0.0.1:\(t.localPort)") }
                        Button("Show Details") { show(LinkKey(projectID: t.projectID, environmentID: t.environmentID, relationship: t.relationship)) }
                    }
                }
            }
        }

        if !failed.isEmpty {
            Section("Failed") {
                ForEach(failed) { item in
                    Menu("\(item.endpoint.isProduction ? Self.prodPrefix : "")\(item.kind == .mcp ? "MCP · " : "")\(item.label)  —  failed") {
                        Text(Self.short(item.reason))
                        Button("Try Again") { state.retry(item) }
                        Button("Show Details") { show(item.key) }
                        Button("Dismiss") { state.dismissFailure(item) }
                    }
                }
            }
        }

        Divider()

        let idle = state.registry.endpoints.filter { state.link(project: $0.projectID, env: $0.environmentID, relationship: $0.relationship).phase == nil }
        Menu("Connect") {
            ForEach(state.registry.accounts) { account in
                let items = idle.filter { state.project($0.projectID)?.accountID == account.id }
                    .sorted { state.label(for: $0) < state.label(for: $1) }
                if !items.isEmpty {
                    Section(account.displayName) {
                        ForEach(items) { ep in
                            Button((ep.isProduction ? Self.prodPrefix : "") + state.label(for: ep)) { Task { await state.connect(ep) } }
                        }
                    }
                }
            }
        }
        .disabled(idle.isEmpty)
        // The same confirmation as the Connection menu: this also closes tunnels opened from a terminal.
        Button("Close All Connections…") { state.confirmCloseEverything() }
            .disabled(managed.isEmpty && outside.isEmpty)

        Divider()

        Button("Open MageCloud") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut("o")
        Button("Settings…") {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit MageCloud") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    /// Production is marked in words: a menu item cannot rely on colour.
    private static let prodPrefix = "⚠ PROD · "

    private static func short(_ reason: String) -> String {
        let line = reason.split(whereSeparator: \.isNewline).first.map(String.init) ?? reason
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }

    private func title(_ t: LiveTunnel) -> String {
        var text = (t.endpoint.isProduction ? Self.prodPrefix : "") + "\(state.label(for: t.endpoint))  —  :\(String(t.endpoint.localPort))"
        if t.phase == .connecting { text += "  ·  connecting…" }
        if let mode = state.mcpMode(t.id) {
            text += "  ·  MCP \(mode.badge)"
            if mode == .readWrite && t.endpoint.isProduction { text += " — WRITES TO PRODUCTION" }
        }
        return text
    }

    private func mcpLine(_ mode: MCPMode, production: Bool) -> String {
        if mode == .readWrite { return production ? "MCP server: read & write — CAN WRITE TO PRODUCTION" : "MCP server: read & write" }
        return "MCP server: read-only"
    }

    private func show(_ key: LinkKey) {
        state.detail = key
        state.showMainWindow()
    }
}

// MARK: Sheets

struct AddAccountSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var valid: Bool { Validate.sessionID(name) && state.account(name) == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("e.g. client-a"))
                        .onSubmit(add)
                } header: {
                    Text("Add Account")
                } footer: {
                    Group {
                        if !name.isEmpty && !valid {
                            Text(state.account(name) != nil ? "An account with this name already exists." : "Use 1 to 40 letters, digits, hyphens or underscores. The name cannot start with “api-token-”.")
                                .foregroundStyle(StatusColor.danger)
                        } else {
                            Text("The name becomes a separate CLI session, so this account stays signed in next to the others. Your browser opens to sign in.")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign In", action: add).keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func add() {
        guard valid else { return }
        let session = name
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { state.addAccount(session: session) }
    }
}

/// Names the account a sheet is about.
struct AccountRef: Identifiable {
    let id: String
}

/// Chooses which of the projects assigned to an account are listed in the sidebar.
/// "Open SSH / MySQL in which terminal app?": the installed apps with their icons, one of them chosen, and "Don't ask again" for the kind of session.
struct TerminalPickerSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let ask: TerminalAsk
    @State private var picked: TerminalApp?
    @State private var dontAskAgain = false
    @FocusState private var listFocused: Bool

    private var selection: TerminalApp { picked ?? ask.preselected }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Open \(ask.use.title) In").font(.system(size: 17, weight: .bold))
                Text(ask.subject).font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 14)

            VStack(spacing: 0) {
                ForEach(ask.apps) { app in
                    TerminalPickerRow(app: app, selected: app == selection,
                                      note: ask.use == .ssh && app.splits ? "All nodes side by side in one window" : nil) {
                        if app == selection { open() } else { picked = app }
                    }
                    if app != ask.apps.last { Divider().padding(.leading, 50) }
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(listFocused ? Palette.blue : Palette.border, lineWidth: listFocused ? 2 : 1))
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Terminal app")

            Toggle(isOn: $dontAskAgain) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Don’t ask again for \(ask.use.title)").font(.system(size: 13))
                    Text("Every \(ask.use.title) session then opens in \(selection.title). Change it in Settings › General.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .padding(.top, 14)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open in \(selection.title)", action: open).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { listFocused = true }
    }

    private func move(_ step: Int) {
        guard let index = ask.apps.firstIndex(of: selection) else { return }
        picked = ask.apps[min(max(index + step, 0), ask.apps.count - 1)]
    }

    private func open() { state.answerTerminalAsk(ask, app: selection, dontAskAgain: dontAskAgain) }
}

private struct TerminalPickerRow: View {
    let app: TerminalApp
    let selected: Bool
    let note: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let icon = app.icon { Image(nsImage: icon).resizable().interpolation(.high) }
                    else { Image(systemName: "terminal").resizable().scaledToFit().padding(5).foregroundStyle(.secondary) }
                }
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.title).font(.system(size: 14, weight: selected ? .medium : .regular)).foregroundStyle(.primary)
                    if let note { Text(note).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 12)
                Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.blue)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(height: note == nil ? 44 : 50)
            .background(selected ? Palette.selected : (hovering ? Palette.chip : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(app.title + (note.map { ", " + $0 } ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct AddProjectsSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    @State private var picked: Set<String> = []
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private var all: [Project] { state.projects(of: accountID) }
    private var shown: [Project] {
        guard !search.isEmpty else { return all }
        return all.filter {
            $0.displayName.localizedCaseInsensitiveContains(search) || $0.title.localizedCaseInsensitiveContains(search)
                || $0.id.localizedCaseInsensitiveContains(search) || $0.region.localizedCaseInsensitiveContains(search)
        }
    }
    /// Shown projects that are not in the sidebar yet.
    private var selectable: [Project] { shown.filter { $0.inSidebar != true } }
    private var refreshing: Bool { state.status[accountID] == .checking || state.isRefreshing(accountID) }

    var body: some View {
        let selectable = selectable
        let allPicked = !selectable.isEmpty && selectable.allSatisfy { picked.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Projects").font(.system(size: 17, weight: .bold))
                Text("Projects assigned to \(state.accountName(accountID)). The ones you choose are listed in the sidebar.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 14)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search by name, ID or region", text: $search).textFieldStyle(.plain).font(.system(size: 14))
                    .focused($searchFocused)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(searchFocused ? Palette.blue : Palette.controlBorder.opacity(0.6), lineWidth: searchFocused ? 2 : 1))

            HStack(spacing: 8) {
                Button(allPicked ? "Deselect All" : "Select All") {
                    if allPicked { picked.subtract(selectable.map(\.id)) } else { picked.formUnion(selectable.map(\.id)) }
                }
                .buttonStyle(.link).font(.system(size: 12, weight: .medium))
                .disabled(selectable.isEmpty)
                if refreshing { ProgressView().controlSize(.mini).accessibilityLabel("Refreshing the project list") }
                Spacer()
                Text("\(picked.count) selected").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.top, 12).padding(.bottom, 6).padding(.horizontal, 2)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { project in
                        AddProjectRow(project: project, picked: picked.contains(project.id)) {
                            if picked.contains(project.id) { picked.remove(project.id) } else { picked.insert(project.id) }
                        }
                        if project.id != shown.last?.id { Divider().padding(.leading, 38) }
                    }
                    if shown.isEmpty {
                        Text(emptyText).font(.system(size: 13)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                }
                .thinScrollers()
            }
            .frame(height: 300)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(picked.count > 1 ? "Add \(picked.count) Projects" : "Add Project", action: add)
                    .keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 460)
        .task {
            // The cached list shows at once; the server is asked for projects assigned since.
            if state.status[accountID]?.isSignedIn == true { await state.refreshAccount(accountID) }
        }
    }

    private var emptyText: String {
        if !all.isEmpty { return "No matching projects" }
        if refreshing { return "Loading projects…" }
        return state.refreshErrors[accountID] == nil ? "No projects are assigned to this account." : "Projects could not be loaded."
    }

    private func add() {
        // A project that left the account while the sheet was open is no longer there to add.
        let ids = picked.intersection(all.map(\.id))
        state.addToSidebar(ids)
        if let first = all.first(where: { ids.contains($0.id) }) { state.selection = .project(first.id) }
        dismiss()
    }
}

private struct AddProjectRow: View {
    let project: Project
    let picked: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        let added = project.inSidebar == true
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: added || picked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(added ? AnyShapeStyle(.tertiary) : picked ? AnyShapeStyle(Palette.blue) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.displayName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(project.region.isEmpty ? project.id : "\(project.id) · \(project.region)")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if added { Text("In sidebar").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize() }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(hovering && !added ? Palette.selected.opacity(0.5) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(added)
        .opacity(added ? 0.6 : 1)
        .onHover { hovering = $0 }
        .accessibilityLabel(project.displayName + (added ? ", already in the sidebar" : ""))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

struct LoginSheet: View {
    @Environment(AppState.self) private var state

    private var canChoose: Bool { !state.chromeProfiles.isEmpty }
    private var accountTitle: String { state.loginSession.map(state.accountName) ?? "" }
    /// The choice saved for this account, marked "Last used" in the list.
    private var savedProfile: String? { state.loginSession.flatMap { state.account($0)?.chromeProfile } }

    private func place(_ id: String) -> String {
        if let profile = state.chromeProfiles.first(where: { $0.id == id }) { return "Chrome · \(profile.name)" }
        return state.loginDefaultBrowser.isEmpty ? "your browser" : state.loginDefaultBrowser
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                IconCircle(symbol: "person.badge.key", size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sign in to \(accountTitle)").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text(state.loginNote ?? "Adobe signs you in through a browser. This window closes by itself when it is done.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 16)

            Group {
                if let failure = state.loginError {
                    failureBox(failure)
                } else if let url = state.loginURL {
                    VStack(alignment: .leading, spacing: 10) {
                        if canChoose {
                            Text("Open the sign-in page in").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                            profileDropdown
                        } else {
                            Text("Browser already signed in to another Adobe account? Open the link below in a private window instead.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "link").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(url.absoluteString).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            CopyButton(text: url.absoluteString, help: "Copy sign-in link")
                            Spacer()
                            if canChoose {
                                Text("Remembered for this account").lineLimit(1).font(.system(size: 11)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Starting the CLI…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)

            Divider().overlay(Palette.border)
            footer
                .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 480)
        .background(Palette.canvas)
    }

    // MARK: Where to open

    private static let rowHeight: CGFloat = 46
    @State private var choosing = false

    /// The chosen place as one row; a click drops the full list down below it.
    private var profileDropdown: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let chosen = state.chromeProfiles.first { $0.id == state.loginProfile }
        return LoginPlaceRow(id: chosen?.id ?? "", title: chosen?.name ?? "Default browser",
                             subtitle: chosen.map { $0.email.isEmpty ? "Chrome profile" : "Chrome · \($0.email)" } ?? state.loginDefaultBrowser,
                             symbol: chosen == nil ? "globe" : nil,
                             lastUsed: savedProfile == (chosen?.id ?? ""), opened: state.loginOpenedProfile == (chosen?.id ?? ""),
                             isTrigger: true) { choosing.toggle() }
            .background(Palette.card, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(choosing ? Palette.blue : Palette.border, lineWidth: 1))
            .popover(isPresented: $choosing, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                profileList.frame(width: 440).padding(6)
            }
    }

    private var profileList: some View {
        let count = state.chromeProfiles.count + 1
        // Up to five rows in full; beyond that half a row peeks out, so it is clear the list scrolls.
        let visible = count > 5 ? 5.5 : CGFloat(count)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    LoginPlaceRow(id: "", title: "Default browser", subtitle: state.loginDefaultBrowser, symbol: "globe",
                                  lastUsed: savedProfile == "", opened: state.loginOpenedProfile == "") { choosing = false }
                    ForEach(state.chromeProfiles) { profile in
                        Divider().overlay(Palette.border).padding(.leading, 50)
                        LoginPlaceRow(id: profile.id, title: profile.name, subtitle: profile.email.isEmpty ? "Chrome profile" : "Chrome · \(profile.email)",
                                      symbol: nil, lastUsed: savedProfile == profile.id, opened: state.loginOpenedProfile == profile.id) { choosing = false }
                    }
                }
                .thinScrollers()
            }
            .frame(height: visible * Self.rowHeight + (visible - 1).rounded(.down))
            .background(Palette.card, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.border, lineWidth: 1))
            .onAppear {
                // Only when the chosen row starts out of sight; otherwise the list stays at the top.
                if let i = state.chromeProfiles.firstIndex(where: { $0.id == state.loginProfile }), i >= 4 { proxy.scrollTo(state.loginProfile, anchor: .center) }
            }
        }
    }

    // MARK: Failure

    private func failureBox(_ failure: String) -> some View {
        // The CLI is gone: nothing is being waited for, so no spinner. Try again or cancel.
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(StatusColor.danger).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign-in did not finish").fontWeight(.semibold)
                Text(failure).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            CopyButton(text: failure, help: "Copy error")
        }
        .padding(12)
        .background(StatusColor.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(StatusColor.danger.opacity(0.35), lineWidth: 1))
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            if state.loginError == nil, let opened = state.loginOpenedProfile {
                // Short on purpose: the row marked "Opened" says where.
                ProgressView().controlSize(.small)
                Text("Waiting for sign-in…").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .help("The sign-in page was opened in \(place(opened)).")
                    .accessibilityLabel("Waiting for sign-in in \(place(opened))")
            }
            Spacer(minLength: 8)
            Button("Cancel") { state.cancelLogin() }
                .buttonStyle(OutlineButtonStyle()).frame(width: 84)
                .keyboardShortcut(.cancelAction)
            if state.loginError != nil {
                Button("Try Again") { state.retryLogin() }
                    .buttonStyle(OutlineButtonStyle(prominent: true)).frame(width: 150)
                    .keyboardShortcut(.defaultAction)
            } else {
                // "Open Again" only when it would reopen the same place; after a new choice it is a first open there.
                Button(state.loginOpenedProfile == state.loginProfile ? "Open Again" : "Open Sign-in Page") { state.openLoginPage() }
                    .buttonStyle(OutlineButtonStyle(prominent: true)).frame(width: 150)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.loginURL == nil)
            }
        }
    }
}

/// One place the sign-in page can open: the default browser or a Chrome profile. In the list a click selects it;
/// as the dropdown's trigger it shows the current choice and a click opens the list. The footer button opens the page.
private struct LoginPlaceRow: View {
    @Environment(AppState.self) private var state
    let id: String
    let title: String
    let subtitle: String
    /// SF Symbol for the avatar; nil draws the first letter of the title.
    let symbol: String?
    let lastUsed: Bool
    let opened: Bool
    var isTrigger = false
    /// Runs after the click: closes the list for a row, toggles it for the trigger.
    var action: () -> Void = {}
    @State private var hovering = false

    private var selected: Bool { state.loginProfile == id }

    var body: some View {
        Button {
            if !isTrigger { state.loginProfile = id }
            action()
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                    } else {
                        Text(title.prefix(1).uppercased()).font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(selected ? Palette.blue : Color.secondary)
                .frame(width: 28, height: 28)
                .background(selected ? Palette.blue.opacity(0.12) : Palette.chip, in: Circle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if opened || lastUsed {
                    Text(opened ? "Opened" : "Last used")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Palette.chip, in: Capsule())
                }
                if isTrigger {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(selected ? Palette.blue : Palette.controlBorder)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(selected && !isTrigger ? Palette.blue.opacity(0.07) : (hovering ? Palette.chip.opacity(0.6) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .id(id)
        .accessibilityLabel("\(title)\(subtitle.isEmpty ? "" : ", \(subtitle)")\(opened ? ", opened" : (lastUsed ? ", last used" : ""))")
        .accessibilityAddTraits(selected && !isTrigger ? [.isSelected] : [])
        .accessibilityHint(isTrigger ? "Shows the browsers and Chrome profiles to choose from" : "")
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        TabView(selection: $state.settingsTab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            MCPSettings()
                .tabItem { Label("MCP Server", systemImage: "server.rack") }
                .tag("mcp")
            AccountSettings()
                .tabItem { Label("Accounts", systemImage: "person.2") }
                .tag("accounts")
        }
        .frame(width: 620, height: 460)
        .onChange(of: state.registry.settings) { _, _ in
            state.save()
            state.writeRuntime()   // what the watchdog closes depends on the exit setting
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle("Use one account at a time", isOn: $state.registry.settings.exclusiveAccounts)
                Toggle("Close connections when the Mac sleeps", isOn: $state.registry.settings.closeOnSleep)
                Toggle("Close connections when the app quits or crashes", isOn: Binding(
                    get: { state.registry.settings.closesOnExit }, set: { state.registry.settings.closeOnExit = $0 }))
            } header: {
                Text("Safety")
            } footer: {
                Text("With one account at a time, connecting to another account's project first closes everything the current account has open. Connections always close when you sign out.\n\nWhen connections are kept on quit, open tunnels stay open after the app is gone, also after a force-quit or a crash, and are listed again at the next launch. MCP servers always stop with the app: their address has no password.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                ForEach(TerminalUse.allCases) { use in
                    // "" = ask each time. An app that was uninstalled falls back to asking.
                    Picker("Open \(use.title) in", selection: Binding(
                        get: { state.fixedTerminal(for: use)?.rawValue ?? "" },
                        set: { id in
                            var fixed = state.registry.settings.terminalFor ?? [:]
                            fixed[use.rawValue] = id.isEmpty ? nil : id
                            state.registry.settings.terminalFor = fixed
                        })) {
                        Text("Ask Each Time").tag("")
                        Divider()
                        ForEach(TerminalApp.installed) { Text($0.title).tag($0.rawValue) }
                    }
                }
            } header: {
                Text("Terminal")
            } footer: {
                Text("The SSH button of an environment and the MySQL button of a connected database open in a terminal app. “Don’t ask again” in the question fixes the app for all SSH or all MySQL sessions; change it back here. Only installed terminal apps are listed. iTerm and cmux put all nodes of a cluster side by side in one window; the others open a window for each.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Command Line Tool") {
                LabeledContent("magento-cloud") {
                    Text(state.cli.map { ($0.executable as NSString).abbreviatingWithTildeInPath } ?? "Not found").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The MariaDB MCP server: install it into the app's folder, or point at a folder that already has it.
struct MCPSettings: View {
    @Environment(AppState.self) private var state
    /// Why the folder the user just chose was not taken.
    @State private var chooseError: String?

    private var setup: MCPSetup { state.mcpSetup }
    private var directory: String { state.registry.settings.mcpDirectory }
    private var folder: MCPFolderState { MCPFolderState.of(directory) }
    private var isManaged: Bool { directory == MCPSource.managedDirectory.path }
    /// A running server keeps using the folder it started from; changing it under its feet only confuses.
    private var serversRunning: Bool { state.mcps.values.contains { !$0.phase.isFailed } }
    private var shownPath: String { (directory as NSString).abbreviatingWithTildeInPath }

    var body: some View {
        Form {
            Section {
                status
                if let step = setup.step {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(step.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Cancel") { setup.cancel() }
                    }
                } else {
                    actions
                }
                if let error = setup.error, !setup.isBusy {
                    problem(error, setup.errorDetail)
                }
                if let chooseError, !setup.isBusy {
                    problem(chooseError, nil)
                }
            } header: {
                Text("MariaDB MCP Server")
            } footer: {
                Text(footer).frame(maxWidth: .infinity, alignment: .leading)
            }

            if folder != .ready || !setup.missing.isEmpty {
                Section {
                    if setup.requirements.isEmpty {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                    }
                    ForEach(setup.requirements) { RequirementRow(requirement: $0) }
                } header: {
                    HStack {
                        Text("Needed on This Mac")
                        Spacer()
                        Button("Check Again") { Task { await setup.refreshRequirements() } }
                            .controlSize(.small)
                            .disabled(setup.isBusy)
                    }
                } footer: {
                    if !setup.missing.isEmpty {
                        Text("Install what is missing, then press Check Again. The server cannot be installed before that.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            Section {
                Picker("Stop after", selection: Binding(
                    get: { state.registry.settings.mcpIdleLimit }, set: { state.registry.settings.mcpIdleMinutes = $0 })) {
                    ForEach(Array(Set([10, 30, 60, 120, state.registry.settings.mcpIdleLimit]).subtracting([0])).sorted(), id: \.self) {
                        Text(($0 < 60 ? "\($0) minutes" : ($0 == 60 ? "1 hour" : "\($0 / 60) hours")) + " without a request").tag($0)
                    }
                    Text("Never").tag(0)
                }
            } header: {
                Text("Idle Servers")
            } footer: {
                Text("A running MCP server has no password: any program on this Mac can reach its database through it. One that gets no request for this long is stopped; start it again when you need it.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .task { await setup.refreshRequirements() }
    }

    @ViewBuilder private var status: some View {
        switch folder {
        case .ready:
            MCPStatusLine(symbol: "checkmark.circle.fill", color: StatusColor.success,
                       title: isManaged ? "Installed by this app" : "Using your folder", detail: shownPath)
        case .needsPackages:
            MCPStatusLine(symbol: "exclamationmark.triangle.fill", color: StatusColor.pending,
                       title: "Python packages are not installed", detail: shownPath)
        case .notAServer:
            MCPStatusLine(symbol: "exclamationmark.triangle.fill", color: StatusColor.pending,
                       title: "No server in this folder", detail: "src/server.py was not found in \(shownPath)")
        case .notSet:
            MCPStatusLine(symbol: "arrow.down.circle", color: .secondary,
                       title: "Not installed", detail: "MCP servers cannot start until the server is installed.")
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            switch folder {
            case .ready:
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: directory)]) }
            case .needsPackages:
                Button("Install Packages") { chooseError = nil; setup.installPackages(in: directory) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!setup.missing.isEmpty)
            case .notSet, .notAServer:
                Button("Install") { chooseError = nil; setup.install() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!setup.missing.isEmpty)
            }
            Button("Choose Folder…") { chooseFolder() }
            if folder == .ready, !isManaged {
                Button("Install a Copy for This App") { chooseError = nil; setup.install() }
                    .disabled(!setup.missing.isEmpty)
            }
            Spacer()
        }
        .disabled(serversRunning)
    }

    private var footer: String {
        if serversRunning { return "Stop the running MCP servers to change this." }
        let home = (MCPSource.managedDirectory.path as NSString).abbreviatingWithTildeInPath
        if folder == .ready {
            return isManaged
                ? "The open-source server from github.com/MariaDB/mcp, version \(MCPSource.shortCommit). Every MCP server you start runs from this folder."
                : "Every MCP server you start runs from this folder. The app can also keep its own copy in \(home)."
        }
        return "Install downloads the open-source server (github.com/MariaDB/mcp, version \(MCPSource.shortCommit)) to \(home) with its Python packages, \(MCPSource.packagesSize). If you already have the server, choose its folder instead."
    }

    private func problem(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "xmark.octagon.fill").foregroundStyle(StatusColor.danger)
            if let detail, !detail.isEmpty {
                Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder of the MariaDB MCP server (the one that has src/server.py)."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard MCPFolderState.of(url.path) != .notAServer else {
            chooseError = "\((url.path as NSString).abbreviatingWithTildeInPath) has no src/server.py, so it was not used."
            return
        }
        chooseError = nil
        state.registry.settings.mcpDirectory = url.path
    }
}

private struct MCPStatusLine: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(color).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RequirementRow: View {
    let requirement: MCPRequirement
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: requirement.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(requirement.ok ? StatusColor.success : StatusColor.danger)
                    .accessibilityHidden(true)
                Text(requirement.title)
                Spacer(minLength: 8)
                Text(requirement.found ?? "Missing").foregroundStyle(requirement.ok ? Color.secondary : StatusColor.danger)
            }
            if !requirement.ok {
                Text(requirement.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let command = requirement.command {
                        Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Palette.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Button(copied ? "Copied" : "Copy") {
                            Dialog.copy(command)
                            copied = true
                        }
                        .help("Copy the command, then paste it into a terminal")
                    }
                    if let guide = requirement.guide {
                        Button(requirement.command == nil ? "Open the Install Guide" : "Other Ways to Install") { NSWorkspace.shared.open(guide) }
                    }
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Accounts pane in the style of Mail and Xcode: list on the left with + and −, details on the right.
struct AccountSettings: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var adding = false

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(state.registry.accounts, selection: $state.settingsAccount) { account in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.displayName).lineLimit(1).truncationMode(.middle)
                        Text(statusText(account.id)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(account.id)
                }
                Divider()
                HStack(spacing: 0) {
                    Button { adding = true } label: { Image(systemName: "plus").frame(width: 26, height: 22) }
                        .help("Add an account")
                        .accessibilityLabel("Add account")
                    Button {
                        if let account = selected { remove(account) }
                    } label: { Image(systemName: "minus").frame(width: 26, height: 22) }
                        .disabled(selected == nil)
                        .help("Remove the selected account from this app")
                        .accessibilityLabel("Remove account")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(3)
            }
            .frame(width: 200)
            Divider()
            if let account = selected {
                AccountDetail(account: account).id(account.id)
            } else {
                Text("No Account Selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if state.settingsAccount == nil { state.settingsAccount = state.registry.accounts.first?.id } }
        .sheet(isPresented: $adding, onDismiss: showMainWindow) { AddAccountSheet() }
    }

    private var selected: Account? { state.settingsAccount.flatMap(state.account) }

    private func statusText(_ id: String) -> String {
        switch state.status[id] {
        case .signedIn: return "Signed in"
        case .signedOut: return "Signed out"
        case .checking: return "Checking…"
        case .unreachable: return "Could not check"
        case .error: return "Error"
        default: return ""
        }
    }

    /// The sign-in progress sheet lives in the main window.
    private func showMainWindow() {
        openWindow(id: "main")
    }

    private func remove(_ account: Account) { state.confirmRemoveAccount(account) }
}

struct AccountDetail: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    let account: Account
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let status = state.status[account.id] ?? .unknown
        let open = state.tunnels.values.filter { $0.accountID == account.id && $0.phase == .open }.count
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text(account.user ?? account.id))
                    .focused($nameFocused)
                    .onSubmit(commitName)
                LabeledContent("Signed in as") {
                    Text(signedInText(status)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent("CLI session") { Text(account.id).mono().foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Section {
                LabeledContent("Projects", value: "\(state.projects(of: account.id).count)")
                LabeledContent("Open connections", value: "\(open)")
            }
            if let message = status.failureReason {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(StatusColor.danger).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(isUnreachable(status) ? "Could not check this account" : "The CLI reported an error").fontWeight(.medium)
                            Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button("Retry") { Task { await state.refreshAccount(account.id) } }
                    }
                } footer: {
                    if isUnreachable(status) {
                        Text("The session may still be signed in; it just could not be verified.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Section {
                HStack {
                    if status.isSignedIn {
                        Button("Sign Out…") { state.confirmLogout(account) }
                        Button("Close Connections") { state.closeAccount(account.id) }.disabled(open == 0)
                    } else {
                        Button("Sign In…") {
                            openWindow(id: "main")
                            state.beginLogin(account.id)
                        }
                        .disabled(status == .checking)
                    }
                    Spacer()
                    if status == .checking { ProgressView().controlSize(.small) }
                    Button("Refresh") { Task { await state.refreshAccount(account.id) } }.disabled(status == .checking)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { name = account.label }
        // Saved on Return, when the field loses focus, and when the pane goes away: not on every keystroke.
        .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
        .onDisappear(perform: commitName)
    }

    private func commitName() {
        guard let current = state.account(account.id),
              name.trimmingCharacters(in: .whitespaces) != current.label else { return }
        state.renameAccount(account.id, to: name)
    }

    private func isUnreachable(_ status: AccountStatus) -> Bool {
        if case .unreachable = status { return true }
        return false
    }

    private func signedInText(_ status: AccountStatus) -> String {
        switch status {
        case .signedIn: return account.user ?? "—"
        case .unreachable: return account.user.map { "\($0) (not verified)" } ?? "Unknown — could not check"
        case .error: return "Unknown — the check failed"
        case .checking, .unknown: return account.user ?? "Checking…"
        case .signedOut: return "Not signed in"
        }
    }
}
