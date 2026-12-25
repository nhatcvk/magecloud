import AppKit
import SwiftUI

struct BannerView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let text = state.banner {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(StatusColor.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    if let detail = state.bannerDetail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .help([text, state.bannerDetail].compactMap { $0 }.joined(separator: "\n"))
                Spacer(minLength: 8)
                if let action = state.bannerAction {
                    Button(action.title) { run(action) }.controlSize(.small)
                }
                Button("Dismiss") { state.banner = nil }.buttonStyle(.borderless)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
        }
    }

    private func run(_ action: BannerAction) {
        state.perform(action)
        // `perform` only selects the tab; showing the window is the view's job.
        if case .openSettings = action {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension AppState {
    func confirmRemoveAccount(_ account: Account) {
        if Dialog.confirm(title: "Remove \(account.displayName)?",
                          message: "Its connections will be closed and its saved ports forgotten. The CLI session stays signed in; use Sign Out first if you want to end it.",
                          confirm: "Remove", destructive: true) {
            removeAccount(account.id)
            if settingsAccount == account.id { settingsAccount = registry.accounts.first?.id }
            if addingProjects == account.id { addingProjects = nil }
        }
    }

    func confirmLogout(_ account: Account) {
        let open = tunnels.values.filter { $0.accountID == account.id }.count + outsideTunnels(of: account.id).count
        let detail = open > 0 ? "\(open) open connection\(open == 1 ? "" : "s") of this account will be closed first." : "This account has no open connections."
        if Dialog.confirm(title: "Sign out of \(account.displayName)?", message: detail, confirm: "Sign Out") {
            Task { await logout(account.id) }
        }
    }
}
