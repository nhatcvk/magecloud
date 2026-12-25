import AppKit
import SwiftUI

@main
struct MageCloudApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared

    init() {
        // Always start with the main window, even if it was closed when the app last quit.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    }

    var body: some Scene {
        Window("MageCloud", id: "main") {
            ContentView()
                .environment(state).scrollIndicators(.never)
                .frame(minWidth: 900, minHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 740)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Audit Log") { state.selection = .activity }.keyboardShortcut("1")
            }
            CommandMenu("Connection") {
                Button("Close All Connections") { state.confirmCloseEverything() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(state.openCount == 0 && state.tunnels.isEmpty)
                Divider()
                Button("Reload") { Task { await state.reloadCurrent() } }
                    .keyboardShortcut("r")
                    .disabled(state.isReloading)
                Button("Refresh Accounts") { Task { await state.refreshAllAccounts() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(state.isRefreshingAll)
            }
        }

        MenuBarExtra {
            MenuBarContent().environment(state).scrollIndicators(.never)
        } label: {
            MenuBarLabel().environment(state)
        }
        .menuBarExtraStyle(.menu)

        SwiftUI.Settings {
            SettingsView().environment(state).scrollIndicators(.never)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppState.shared.start()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon brings the main window back if it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AppDelegate.hasMainWindow { AppState.shared.openMainWindow?() }
        return true
    }

    static var hasMainWindow: Bool {
        NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && $0.frame.width > 400 }
    }

    /// Set when the quit must not wait for an answer: `kill`, a closing terminal, a logout or a restart.
    static var quitsWithoutAsking = false

    /// Quitting stops MCP servers and (unless Settings keeps them) tunnels, so ask first when any are running.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppDelegate.quitsWithoutAsking || AppDelegate.isSystemQuit { return .terminateNow }
        guard let message = AppState.shared.quitWarning else { return .terminateNow }
        let ok = Dialog.confirm(title: "Quit MageCloud?", message: message, confirm: "Quit")
        return ok ? .terminateNow : .terminateCancel
    }

    /// Logout, restart and shutdown send the quit event with a reason; a prompt there would hold up the whole session.
    private static var isSystemQuit: Bool {
        let reason = AEKeyword(0x7779_3F3F) // kAEQuitReason, 'why?'
        return NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: reason) != nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.shutdown()
    }
}

extension AppState {
    /// What quitting will stop, in words; nil when nothing is running. Counts the same processes `shutdown` stops.
    var quitWarning: String? {
        let servers = mcps.values.filter { $0.process?.isRunning == true }.count
        let own = tunnels.values.filter { $0.process?.isRunning == true }
        let closes = registry.settings.closesOnExit
        let stopping = closes ? own.count : own.filter { $0.phase != .open }.count
        let kept = own.count - stopping
        guard servers + stopping > 0 else { return nil }

        var parts: [String] = []
        if stopping > 0 { parts.append("\(stopping) connection\(stopping == 1 ? "" : "s")") }
        if servers > 0 { parts.append("\(servers) MCP server\(servers == 1 ? "" : "s")") }
        var text = "Quitting will stop \(parts.joined(separator: " and "))."
        if servers > 0 { text += " Clients using the MCP server\(servers == 1 ? "" : "s") will lose access." }
        if kept > 0 { text += " \(kept) open connection\(kept == 1 ? "" : "s") will keep running, as chosen in Settings." }
        return text
    }
}

extension AppState {
    func confirmCloseEverything() {
        if Dialog.confirm(title: "Close all connections?",
                          message: "Every tunnel and MCP server will be stopped, including tunnels opened from a terminal.",
                          confirm: "Close All", destructive: true) {
            closeEverything()
        }
    }
}

/// The status item is always on screen, so it is the reliable place to open the main window from.
struct MenuBarLabel: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 3) {
            if let glyph = state.hasProductionOpen ? AppLogo.menuBarFilled : AppLogo.menuBar {
                Image(nsImage: glyph)
            } else {
                Image(systemName: state.hasProductionOpen ? "cloud.fill" : "cloud")
            }
            if state.openCount > 0 { Text("\(state.openCount)") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusDescription)
        .help(statusDescription)
        .onAppear {
            state.openMainWindow = { openWindow(id: "main") }
            state.openSettingsWindow = { openSettings() }
            // macOS sometimes restores "no window" from the previous run; always start with the window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if !AppDelegate.hasMainWindow { openWindow(id: "main") }
            }
        }
    }
}

extension MenuBarLabel {
    /// What the glyph and the number say, in words, for VoiceOver.
    fileprivate var statusDescription: String {
        let count = state.openCount
        var parts = ["MageCloud", count == 0 ? "no open connections" : "\(count) open connection\(count == 1 ? "" : "s")"]
        if state.hasProductionOpen { parts.append("production is connected") }
        if state.hasProductionWrite { parts.append("an MCP server can write to production") }
        let failed = state.failedLinks.count
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Small shared pieces

/// Colour is used for state only: green = open, yellow = in progress, red = failed.
struct StatusDot: View {
    let phase: LinkPhase?

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch phase {
        case .open: return .green
        case .connecting, .closing: return .yellow
        case .failed: return .red
        case nil: return Color.secondary.opacity(0.3)
        }
    }

    private var label: String {
        switch phase {
        case .open: return "Connected"
        case .connecting: return "Connecting"
        case .closing: return "Closing"
        case .failed: return "Failed"
        case nil: return "Not connected"
        }
    }
}

/// Environment name. Production is the only one that gets an icon and a colour, because it is the only one that needs a warning.
struct EnvironmentLabel: View {
    let name: String
    let type: String

    var body: some View {
        if type.lowercased() == "production" {
            Label(name, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(StatusColor.production)
                .labelStyle(.titleAndIcon)
                .help("Production")
                .accessibilityLabel("\(name), production")
        } else {
            Text(name)
        }
    }
}

struct CopyButton: View {
    let text: String
    var help = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            Dialog.copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(copied ? "Copied" : help)
    }
}

extension Text {
    func mono() -> Text { self.font(.system(.body, design: .monospaced)) }
}
