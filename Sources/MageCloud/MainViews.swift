import AppKit
import SwiftUI

// MARK: Palette and building blocks (light sidebar, white canvas, outlined cards)

enum Palette {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    static let sidebar = dynamic(light: NSColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1), dark: NSColor(white: 0.115, alpha: 1))
    static let canvas = dynamic(light: .white, dark: NSColor(white: 0.085, alpha: 1))
    static let card = dynamic(light: .white, dark: NSColor(white: 0.125, alpha: 1))
    static let border = dynamic(light: NSColor(red: 0.894, green: 0.906, blue: 0.925, alpha: 1), dark: NSColor(white: 1, alpha: 0.13))
    /// Outline of something you can press: a step darker than `border`, so a button reads as a control without looking heavy.
    static let controlBorder = dynamic(light: NSColor(red: 0.80, green: 0.815, blue: 0.845, alpha: 1), dark: NSColor(white: 1, alpha: 0.24))
    static let selected = dynamic(light: NSColor(red: 0.906, green: 0.914, blue: 0.933, alpha: 1), dark: NSColor(white: 1, alpha: 0.1))
    static let chip = dynamic(light: NSColor(red: 0.945, green: 0.949, blue: 0.961, alpha: 1), dark: NSColor(white: 1, alpha: 0.1))
    static let blue = dynamic(light: NSColor(red: 0.114, green: 0.357, blue: 0.890, alpha: 1), dark: NSColor(red: 0.42, green: 0.62, blue: 1, alpha: 1))
    /// Fill of a primary button; white text stays readable on it in both appearances.
    static let primaryFill = dynamic(light: NSColor(red: 0.114, green: 0.357, blue: 0.890, alpha: 1), dark: NSColor(red: 0.20, green: 0.42, blue: 0.92, alpha: 1))
    static let brand = Color(red: 0.937, green: 0.325, blue: 0.180)
}

/// The app's button: outlined by default, blue-tinted when `prominent` (the one main action of a card).
struct OutlineButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        OutlineButtonBody(configuration: configuration, tint: tint, prominent: prominent)
    }
}

private struct OutlineButtonBody: View {
    @Environment(\.isEnabled) private var enabled
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    let prominent: Bool
    @State private var hovering = false

    private var fill: Color {
        if prominent { return Palette.blue.opacity(configuration.isPressed ? 0.20 : (hovering && enabled ? 0.14 : 0.08)) }
        return configuration.isPressed ? Palette.selected : (hovering && enabled ? Palette.chip : Palette.card)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Palette.blue : (tint ?? Color.primary))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            // The tint sits on top of an opaque card colour, so a translucent fill never shows what is behind the button.
            .background(fill, in: shape)
            .background(Palette.card, in: shape)
            .overlay(shape.strokeBorder(prominent ? Palette.blue.opacity(0.45) : (tint?.opacity(0.45) ?? Palette.controlBorder), lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

struct IconCircle: View {
    let symbol: String
    var size: CGFloat = 44
    var tint: Color = .primary
    var phase: LinkPhase? = nil
    var brand: BrandIcon? = nil
    /// No longer drawn: an idle service keeps its full-colour logo. Kept so existing callers compile.
    var dimmed = false

    var body: some View {
        let logo = brand?.image
        Group {
            if let logo {
                Image(nsImage: logo).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size * (brand == .mysql ? 0.72 : 0.54), height: size * (brand == .mysql ? 0.72 : 0.54))
            } else {
                Image(systemName: symbol).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(tint)
            }
        }
            .frame(width: size, height: size)
            // Brand marks have fixed, mostly dark colours: they sit on a light plate in both appearances.
            .background(logo == nil ? Palette.card : BrandIcon.plate, in: Circle())
            .overlay(Circle().strokeBorder(Palette.border, lineWidth: 1))
            .accessibilityHidden(true)
            .overlay(alignment: .bottomTrailing) {
                if phase != nil {
                    StatusDot(phase: phase)
                        .padding(2)
                        .background(Palette.card, in: Circle())
                        .offset(x: 1, y: 1)
                }
            }
    }
}

struct CardBox<Content: View>: View {
    var accent: Color? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background((accent ?? .clear).opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                // A whole-point width: 1.5 lands on half a pixel on a 1x display and smears, most visibly in the corners.
                .strokeBorder(accent?.opacity(0.75) ?? Palette.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
    }
}

/// One line of an actions menu.
enum MenuEntry: Identifiable {
    /// Who or what the menu is about: a title and a smaller second line. Not a button.
    case header(String, String?)
    case action(String, symbol: String, destructive: Bool = false, action: () -> Void)
    case divider(Int)

    var id: String {
        switch self {
        case .header(let title, _): return "header:" + title
        case .action(let title, _, _, _): return "action:" + title
        case .divider(let n): return "divider:\(n)"
        }
    }
}

/// The "more actions" button. Its menu is the app's own: icon rows on a card, the destructive ones in red.
struct KebabMenu: View {
    /// What VoiceOver reads for the icon-only button.
    var label = "More Actions"
    /// Lets the owner know the menu is open, e.g. to keep a hover-only button on screen.
    var isOpen: Binding<Bool>? = nil
    let entries: [MenuEntry]
    @State private var ownOpen = false

    var body: some View {
        let open = isOpen ?? $ownOpen
        Button { open.wrappedValue.toggle() } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 22, height: 22)
                .background(open.wrappedValue ? Palette.selected : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
        .help(label)
        .popover(isPresented: open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(entries) { entry in
                    switch entry {
                    case .header(let title, let detail):
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        }
                        .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 6)
                        .accessibilityElement(children: .combine)
                    case .divider:
                        Divider().padding(.vertical, 4).padding(.horizontal, 4)
                    case .action(let title, let symbol, let destructive, let action):
                        MenuRow(title: title, symbol: symbol, destructive: destructive) {
                            open.wrappedValue = false
                            // After the popover is gone, so an alert the action opens is not fighting it for the window.
                            DispatchQueue.main.async(execute: action)
                        }
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 230, maxWidth: 300)
            .fixedSize()
        }
    }
}

private struct MenuRow: View {
    let title: String
    let symbol: String
    let destructive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 18)
                    .foregroundStyle(destructive ? AnyShapeStyle(StatusColor.danger) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13)).lineLimit(1)
                    .foregroundStyle(destructive ? AnyShapeStyle(StatusColor.danger) : AnyShapeStyle(.primary))
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(hovering ? (destructive ? StatusColor.danger.opacity(0.1) : Palette.selected) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Thin scrollers that sit over the content and fade out, whatever "Show scroll bars" says in System Settings.
/// Put it inside the content of a ScrollView.
struct ThinScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            guard observer == nil else { return }
            // AppKit puts the system's style back when the setting changes; ours goes on again after it.
            observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.apply() }
            }
        }

        private func apply() {
            guard let scroll = enclosingScrollView else { return }
            scroll.scrollerStyle = .overlay
            scroll.verticalScroller?.controlSize = .small
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

extension View {
    /// For the content of a ScrollView: see `ThinScrollers`.
    func thinScrollers() -> some View { background(ThinScrollers().frame(width: 0, height: 0).accessibilityHidden(true)) }
}

struct PageHeader<Actions: View>: View {
    let symbol: String
    let title: String
    let subtitle: String
    /// Colour of the icon; the default is neutral.
    var tint: Color = .primary
    /// Marks the page as a production environment, next to the title.
    var production = false
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                IconCircle(symbol: symbol, size: 48, tint: tint)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 19, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(title)
                        if production { ProdBadge() }
                    }
                    Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled).help(subtitle)
                }
                Spacer(minLength: 12)
                actions
            }
            .padding(.horizontal, 32)
            .padding(.top, 26)
            .padding(.bottom, 20)
            Divider().overlay(Palette.border)
        }
    }
}

struct HeaderButton: View {
    let title: String
    let symbol: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).padding(.horizontal, 12)
        }
        .buttonStyle(OutlineButtonStyle())
        .fixedSize()
        .disabled(disabled)
    }
}

/// "Could not load …" with the reason and a way to ask again. Used where an empty list would otherwise hide a failure.
struct LoadErrorNotice: View {
    let message: String
    let reason: String
    var busy = false
    /// Offered instead of "Try Again" when the reason is an expired session: trying again cannot help before signing in.
    var signIn: (() -> Void)? = nil
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(StatusColor.danger).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(message).font(.system(size: 13, weight: .medium)).foregroundStyle(StatusColor.danger)
                // The CLI's own wording stays in the tooltip and in the Audit Log.
                Text(Plain.reason(reason)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled).help(reason)
            }
            Spacer(minLength: 8)
            if busy { ProgressView().controlSize(.small) }
            if let signIn, Plain.sessionExpired(reason) {
                Button("Sign In…", action: signIn).buttonStyle(.link).font(.system(size: 13)).disabled(busy)
            } else {
                Button("Try Again", action: retry).buttonStyle(.link).font(.system(size: 13)).disabled(busy)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(StatusColor.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(StatusColor.danger.opacity(0.35), lineWidth: 1))
    }
}

struct TabItem: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
    var symbol: String? = nil
    var brand: BrandIcon? = nil
}

struct FilterTabs: View {
    let tabs: [TabItem]
    @Binding var selection: String

    var body: some View {
        // Scrolls sideways instead of overflowing when a project has many kinds or environments.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(tabs) { tab in
                    let active = tab.id == selection
                    Button { selection = tab.id } label: {
                        VStack(spacing: 9) {
                            HStack(spacing: 7) {
                                if let image = tab.brand?.image {
                                    Image(nsImage: image).resizable().scaledToFit().frame(width: 14, height: 14)
                                        .saturation(active ? 1 : 0).opacity(active ? 1 : 0.7)
                                        .padding(2).background(BrandIcon.plate, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .accessibilityHidden(true)
                                } else if let symbol = tab.symbol {
                                    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(active ? Palette.blue : Color.secondary)
                                        .accessibilityHidden(true)
                                }
                                Text(tab.title).font(.system(size: 14, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? Palette.blue : Color.secondary)
                                Text("\(tab.count)")
                                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                                    .lineLimit(1).fixedSize()
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .foregroundStyle(active ? Color.white : Color.secondary)
                                    .background(active ? Palette.primaryFill : Palette.chip, in: Capsule())
                            }
                            Rectangle().fill(active ? Palette.blue : Color.clear).frame(height: 2)
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(tab.title), \(tab.count)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: Shell

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var addingAccount = false
    @AppStorage("sidebarWidth") private var sidebarWidth = 268.0
    @State private var dragStartWidth: Double?

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(addingAccount: $addingAccount)
                .frame(width: min(max(sidebarWidth, SidebarResizeHandle.range.lowerBound), SidebarResizeHandle.range.upperBound))
                .background(Palette.sidebar)
                .overlay(alignment: .trailing) {
                    SidebarResizeHandle(width: $sidebarWidth, startWidth: $dragStartWidth)
                }
            VStack(spacing: 0) {
                BannerView()
                // The page stays alive under the details, so Back returns to the same tab and scroll position.
                ZStack(alignment: .top) {
                    Group {
                        switch state.selection {
                        case .project(let id): ProjectPage(projectID: id, environmentID: nil).id(id)
                        case .environment(let id, let env): ProjectPage(projectID: id, environmentID: env).id(id + "/" + env)
                        case .activity: ActivityPage()
                        case nil:
                            ContentUnavailableView("No project selected", systemImage: "shippingbox",
                                                   description: Text(state.registry.projects.contains { $0.inSidebar == true }
                                                                     ? "Choose a project in the sidebar."
                                                                     : "Add an account, then add its projects to the sidebar."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .opacity(state.detail == nil ? 1 : 0)
                    .disabled(state.detail != nil)
                    .accessibilityHidden(state.detail != nil)
                    if let key = state.detail { ConnectionDetailPage(key: key).id(key) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.canvas)
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $addingAccount) { AddAccountSheet() }
        .sheet(item: Binding(get: { state.addingProjects.map(AccountRef.init) }, set: { state.addingProjects = $0?.id })) {
            AddProjectsSheet(accountID: $0.id)
        }
        .sheet(isPresented: Binding(get: { state.loginSession != nil }, set: { if !$0 { state.cancelLogin() } })) { LoginSheet() }
        .sheet(item: Binding(get: { state.terminalAsk }, set: { state.terminalAsk = $0 }), onDismiss: { state.terminalAskClosed() }) {
            TerminalPickerSheet(ask: $0)
        }
        .overlay {
            if state.cli == nil { MissingCLIView().background(Palette.canvas) }
        }
    }
}

/// Shown over the window while the CLI cannot be found. Not a dead end: installing it and choosing Check Again is enough.
struct MissingCLIView: View {
    @Environment(AppState.self) private var state
    @State private var stillMissing = false

    var body: some View {
        ContentUnavailableView {
            Label("magento-cloud not found", systemImage: "terminal")
        } description: {
            Text("Install the Magento Cloud CLI, then choose Check Again.")
            Text("Looked in ~/.magento-cloud/bin, /opt/homebrew/bin, /usr/local/bin, ~/.local/bin and the folders of this app's PATH.")
                .font(.system(size: 12))
            if stillMissing {
                Label("Still not found.", systemImage: "exclamationmark.circle")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(StatusColor.danger)
            }
        } actions: {
            Button("Check Again") { stillMissing = !state.recheckCLI() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// A thin strip on the sidebar's edge: drag to resize, double-click to go back to the default width.
struct SidebarResizeHandle: View {
    static let range = 220.0...400.0
    static let standard = 268.0
    @Binding var width: Double
    @Binding var startWidth: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle().fill(hovering || startWidth != nil ? Palette.controlBorder.opacity(0.6) : Color.clear)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .padding(.leading, 6)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = startWidth ?? width
                    if startWidth == nil { startWidth = start }
                    width = min(max(start + value.translation.width, Self.range.lowerBound), Self.range.upperBound)
                }
                .onEnded { _ in startWidth = nil })
            .onTapGesture(count: 2) { width = Self.standard }
            .accessibilityHidden(true)
            .help("Drag to resize the sidebar. Double-click to reset.")
    }
}

// MARK: Sidebar

/// Something the sidebar's keyboard cursor can rest on.
enum SidebarTarget: Hashable {
    case item(SidebarItem)
    case addAccount
    case settings
}

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    @Binding var addingAccount: Bool
    @State private var search = ""
    @State private var renaming: Project?
    @State private var newName = ""
    @FocusState private var searchFocused: Bool
    /// The navigation list has keyboard focus: ↑ ↓ move `cursor`, Return or Space opens it.
    @FocusState private var listFocused: Bool
    @State private var cursor: SidebarTarget?
    /// The arrow keys are in use. A click hides the cursor ring again, so the mouse never leaves an outline behind.
    @State private var keyboardNav = false
    /// The selected project whose environments were folded away by clicking it again. Selecting anything else unfolds it.
    @State private var collapsed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if let logo = AppLogo.tile {
                    Image(nsImage: logo).resizable().interpolation(.high).frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                }
                Text("MageCloud").font(.system(size: 17, weight: .bold))
            }
            .padding(.top, 48).padding(.horizontal, 6).padding(.bottom, 16)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search projects", text: $search).textFieldStyle(.plain).font(.system(size: 14))
                    .focused($searchFocused)
                    .onExitCommand { if search.isEmpty { searchFocused = false } else { search = "" } }
                    .onKeyPress(.downArrow) { focusList(); return .handled }
                if !search.isEmpty {
                    Button { search = ""; searchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(searchFocused ? Palette.blue : Palette.controlBorder.opacity(0.6), lineWidth: searchFocused ? 2 : 1))   // whole points only: a half point smears on a 1x display
            .help("Search by project or environment name (⌘F)")
            .background {
                // ⌘F from anywhere in the window. Invisible, but in the hierarchy so the shortcut is live.
                Button("Search Projects") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
            .padding(.bottom, 14)

            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(state.registry.accounts) { account in
                                let projects = filtered(state.sidebarProjects(of: account.id))
                                if search.isEmpty || !projects.isEmpty {
                                    AccountSection(account: account).padding(.top, 18)
                                    VStack(spacing: 2) {
                                        ForEach(projects) { project in
                                            row(.item(.project(project.id)), title: project.displayName, symbol: "shippingbox", count: openCount(project),
                                                help: project.displayName == project.title ? "\(project.title) · \(project.id)"
                                                                                           : "\(project.displayName) (\(project.title)) · \(project.id)",
                                                menu: [.action("Rename…", symbol: "pencil") { newName = project.alias; renaming = project },
                                                       .action("Copy Project ID", symbol: "doc.on.doc") { Dialog.copy(project.id) },
                                                       .divider(0),
                                                       .action("Remove from Sidebar", symbol: "minus.circle", destructive: true) { state.removeFromSidebar(project.id) }])
                                                .contextMenu {
                                                    Button("Rename…") { newName = project.alias; renaming = project }
                                                    Button("Copy Project ID") { Dialog.copy(project.id) }
                                                    Divider()
                                                    Button("Remove from Sidebar") { state.removeFromSidebar(project.id) }
                                                }
                                            ForEach(shownEnvironments(project)) { env in
                                                let target = SidebarTarget.item(.environment(project.id, env.id))
                                                EnvNavRow(env: env, count: openCount(project, env: env.id),
                                                          selected: state.selection == .environment(project.id, env.id),
                                                          focused: listFocused && keyboardNav && cursor == target) {
                                                    activate(target)
                                                }
                                                .id(target)
                                            }
                                        }
                                        if projects.isEmpty { emptyHint(account) }
                                    }
                                }
                            }
                            if state.registry.accounts.isEmpty {
                                Text("Add an Adobe account to see its projects.")
                                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 18)
                            } else if !search.isEmpty && state.registry.accounts.allSatisfy({ filtered(state.sidebarProjects(of: $0.id)).isEmpty }) {
                                Text("No matching projects or environments").font(.system(size: 13)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.top, 18)
                            }
                            Button { activate(.addAccount) } label: {
                                Label("Add Account", systemImage: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).frame(height: 30)
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.blue.opacity(listFocused && keyboardNav && cursor == .addAccount ? 0.13 : 0)).allowsHitTesting(false))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(SidebarTarget.addAccount)
                            .padding(.top, 14)
                        }
                        .thinScrollers()
                    }

                    SectionLabel("Resources").padding(.top, 10)
                    row(.item(.activity), title: "Audit Log", symbol: "list.bullet", count: 0,
                        help: "What this app opened and closed since it was launched")
                    row(.settings, title: "Settings", symbol: "gearshape", count: 0)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Navigation")
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
                .onKeyPress(.downArrow) { move(1, proxy); return .handled }
                .onKeyPress(.return) { activateCursor() }
                .onKeyPress(.space) { activateCursor() }
                .onChange(of: listFocused) { _, focused in
                    if focused, cursor == nil || !targets.contains(cursor!) { cursor = state.selection.map { .item($0) } ?? targets.first }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .alert("Rename Project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(renaming?.title ?? "", text: $newName)
            Button("Rename") { if let p = renaming { state.renameProject(p.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A short name shown instead of “\(renaming?.title ?? "")”. Leave it empty to use the original title.")
        }
    }

    private func row(_ target: SidebarTarget, title: String, symbol: String, count: Int, help: String? = nil, menu: [MenuEntry] = []) -> some View {
        var selected = false
        if case .item(let item) = target { selected = state.selection == item }
        return NavRow(title: title, symbol: symbol, count: count, selected: selected,
                      focused: listFocused && keyboardNav && cursor == target, help: help, menu: menu) { activate(target) }
            .id(target)
    }

    // MARK: Keyboard

    /// Every row, top to bottom, as it is drawn right now.
    private var targets: [SidebarTarget] {
        var out: [SidebarTarget] = []
        for account in state.registry.accounts {
            for project in filtered(state.sidebarProjects(of: account.id)) {
                out.append(.item(.project(project.id)))
                for env in shownEnvironments(project) { out.append(.item(.environment(project.id, env.id))) }
            }
        }
        return out + [.addAccount, .item(.activity), .settings]
    }

    private func focusList() {
        cursor = targets.first
        listFocused = true
    }

    private func move(_ delta: Int, _ proxy: ScrollViewProxy) {
        let list = targets
        guard !list.isEmpty else { return }
        let current = cursor.flatMap { list.firstIndex(of: $0) } ?? state.selection.flatMap { list.firstIndex(of: .item($0)) }
        let next = current.map { min(max($0 + delta, 0), list.count - 1) } ?? (delta > 0 ? 0 : list.count - 1)
        cursor = list[next]
        keyboardNav = true
        proxy.scrollTo(list[next])
    }

    private func activateCursor() -> KeyPress.Result {
        guard let cursor, targets.contains(cursor) else { return .ignored }
        activate(cursor)
        keyboardNav = true
        return .handled
    }

    /// Opens a row, from a click or from the keyboard. The list takes focus so the arrow keys continue from here.
    private func activate(_ target: SidebarTarget) {
        cursor = target
        keyboardNav = false
        listFocused = true
        switch target {
        case .item(.project(let id)) where state.selection == .project(id):
            collapsed = collapsed == id ? nil : id      // a second click folds the environments, a third shows them again
        case .item(let item):
            collapsed = nil
            state.selection = item
        case .addAccount: addingAccount = true
        case .settings:
            state.settingsTab = "general"
            openSettings()
        }
    }

    // MARK: Filtering

    private func matchesName(_ project: Project) -> Bool {
        project.displayName.localizedCaseInsensitiveContains(search) || project.id.localizedCaseInsensitiveContains(search)
            || project.title.localizedCaseInsensitiveContains(search)
    }

    /// Environments (already loaded ones only) whose name or id contains the search text.
    private func matchingEnvironments(_ project: Project) -> [EnvInfo] {
        guard !search.isEmpty else { return [] }
        return (state.registry.environments[project.id] ?? []).filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
        }
    }

    private func filtered(_ projects: [Project]) -> [Project] {
        search.isEmpty ? projects : projects.filter { matchesName($0) || !matchingEnvironments($0).isEmpty }
    }

    /// A project shows all its environments while it, or one of them, is selected; while searching, the ones that match.
    private func shownEnvironments(_ project: Project) -> [EnvInfo] {
        if isOpen(project) { return collapsed == project.id ? matchingEnvironments(project) : state.registry.environments[project.id] ?? [] }
        return matchingEnvironments(project)
    }

    private func isOpen(_ project: Project) -> Bool {
        switch state.selection {
        case .project(let id): return id == project.id
        case .environment(let id, _): return id == project.id
        default: return false
        }
    }

    private func openCount(_ project: Project, env: String) -> Int {
        state.tunnels.values.filter { $0.endpoint.projectID == project.id && $0.endpoint.environmentID == env && $0.phase == .open }.count
            + state.unmanagedExternal.filter { $0.projectID == project.id && $0.environmentID == env }.count
    }

    private func openCount(_ project: Project) -> Int {
        state.tunnels.values.filter { $0.endpoint.projectID == project.id && $0.phase == .open }.count
            + state.unmanagedExternal.filter { $0.projectID == project.id }.count
    }

    @ViewBuilder
    private func emptyHint(_ account: Account) -> some View {
        Group {
            switch state.status[account.id] {
            case .signedOut: Button("Sign in to see projects") { state.beginLogin(account.id) }.buttonStyle(.link)
            case .signedIn:
                if !state.projects(of: account.id).isEmpty {
                    Button("Add Project…") { state.addingProjects = account.id }.buttonStyle(.link)
                } else {
                    Text(state.refreshErrors[account.id] == nil ? "No projects" : "Projects could not be loaded")
                }
            case .error, .unreachable: Text("Projects could not be loaded")
            default: Text("Loading…")
            }
        }
        .font(.system(size: 13)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

/// An environment nested under its project in the sidebar. Production carries the PROD badge, not just a colour.
struct EnvNavRow: View {
    let env: EnvInfo
    let count: Int
    let selected: Bool
    var focused = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                // Filled green = tunnels open here; hollow ring = nothing open.
                ZStack {
                    if count > 0 { Circle().fill(Color.green) } else { Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1) }
                }
                .frame(width: 8, height: 8)
                Text(env.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                if env.isProduction { ProdBadge(compact: true) }
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count) open").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(StatusColor.success)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 1).background(StatusColor.success.opacity(0.14), in: Capsule())
                }
            }
            .padding(.leading, 38).padding(.trailing, 10).frame(height: 28)
            .background(selected ? Palette.selected : (hovering ? Palette.selected.opacity(0.5) : .clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.blue.opacity(focused ? 0.13 : 0)).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(env.title)\(env.isProduction ? " (production)" : ""): " + (count > 0 ? "\(count) tunnel\(count == 1 ? "" : "s") open" : "no tunnels open"))
        .onHover { hovering = $0 }
        .accessibilityLabel("\(env.title)\(env.isProduction ? ", production" : ""), \(count > 0 ? "\(count) open" : "none open")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Section header for one account: name, sign-in state, and its actions.
/// A session that could not be checked, or a project list that could not be refreshed, is said here, never shown as signed out.
struct AccountSection: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    let account: Account

    private struct Problem {
        let label: String
        let symbol: String
        let help: String
    }

    private func problem(_ status: AccountStatus) -> Problem? {
        switch status {
        case .unreachable(let reason):
            return Problem(label: "Unreachable", symbol: "wifi.exclamationmark",
                           help: "Could not check this account: \(reason)\nThe projects below are the last list that loaded.")
        case .error(let reason):
            return Problem(label: "Error", symbol: "exclamationmark.circle.fill", help: reason)
        default:
            guard let reason = state.refreshErrors[account.id] else { return nil }
            return Problem(label: "Projects not updated", symbol: "exclamationmark.circle.fill",
                           help: "Could not refresh the projects: \(reason)\nThe projects below are the last list that loaded.")
        }
    }

    private func menu(_ status: AccountStatus) -> [MenuEntry] {
        let id = account.id
        var out: [MenuEntry] = [.header(account.displayName, [account.user, "Session “\(id)”"].compactMap { $0 }.filter { $0 != account.displayName }.joined(separator: " · ")),
                                .divider(0)]
        if status.isSignedIn {
            out += [.action("Add Project…", symbol: "plus") { state.addingProjects = id },
                    .action("Refresh Projects", symbol: "arrow.clockwise") { Task { await state.refreshAccount(id) } },
                    .action("Close Connections", symbol: "xmark.circle") { state.closeAccount(id) }]
        } else {
            if status != .signedOut { out.append(.action("Check Again", symbol: "arrow.clockwise") { Task { await state.refreshAccount(id) } }) }
            out.append(.action("Sign In…", symbol: "person.crop.circle.badge.checkmark") { state.beginLogin(id) })
        }
        out += [.divider(1),
                .action("Account Settings…", symbol: "gearshape") {
                    state.settingsTab = "accounts"
                    state.settingsAccount = id
                    openSettings()
                }]
        if status.isSignedIn { out.append(.action("Sign Out…", symbol: "rectangle.portrait.and.arrow.right") { state.confirmLogout(account) }) }
        out.append(.action("Remove Account…", symbol: "trash", destructive: true) { state.confirmRemoveAccount(account) })
        return out
    }

    var body: some View {
        let status = state.status[account.id] ?? .unknown
        let refreshing = status == .checking || state.isRefreshing(account.id)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(status.isSignedIn ? Color.green : Color.secondary.opacity(0.45)).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(account.displayName.uppercased()).font(.system(size: 11, weight: .medium)).tracking(0.4)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(account.user ?? account.id)
                    .accessibilityLabel(account.displayName + (status.isSignedIn ? ", signed in" : ""))
                    .accessibilityAddTraits(.isHeader)
                if refreshing { ProgressView().controlSize(.mini).accessibilityLabel("Checking") }
                if status == .signedOut { Text("· signed out").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize() }
                Spacer(minLength: 4)
                KebabMenu(label: "Actions for \(account.displayName)", entries: menu(status))
                .foregroundStyle(.secondary)
            }
            if let problem = problem(status) {
                HStack(spacing: 5) {
                    Image(systemName: problem.symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                    Text(problem.label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Button("Retry") { Task { await state.refreshAccount(account.id) } }
                        .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                        .disabled(refreshing)
                        .accessibilityLabel("Retry \(account.displayName)")
                    Spacer(minLength: 0)
                }
                .foregroundStyle(StatusColor.danger)
                .help(problem.help)
            }
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.bottom, 6)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .medium)).tracking(0.4).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.bottom, 6)
    }
}

struct NavRow: View {
    let title: String
    let symbol: String
    let count: Int
    let selected: Bool
    /// The sidebar's keyboard cursor is on this row.
    var focused = false
    /// Tooltip; the title when nil, so a truncated name can still be read in full.
    var help: String? = nil
    /// Actions behind a "more" button that shows while the pointer is on the row, or the row is selected.
    var menu: [MenuEntry] = []
    let action: () -> Void
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 14)).frame(width: 18)
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Palette.chip, in: Capsule())
                }
                if !menu.isEmpty { Color.clear.frame(width: 18, height: 1) }   // room for the "more" button
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(selected ? Palette.selected : (hovering ? Palette.selected.opacity(0.5) : .clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.blue.opacity(focused ? 0.13 : 0)).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? title)
        .overlay(alignment: .trailing) {
            if !menu.isEmpty {
                KebabMenu(label: "Actions for \(title)", isOpen: $menuOpen, entries: menu)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
                    .opacity(hovering || selected || focused || menuOpen ? 1 : 0)
            }
        }
        .onHover { hovering = $0 }
        .accessibilityLabel(count > 0 ? "\(title), \(count) open" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Project page

/// A whole project (sections per environment) or a single environment, with services filtered by kind.
struct ProjectPage: View {
    @Environment(AppState.self) private var state
    let projectID: String
    let environmentID: String?
    @State private var tab = "all"

    var body: some View {
        if let project = state.project(projectID) {
            // nil = never loaded, or the last load failed; [] = the server said there are none.
            let loadedEnvs = state.registry.environments[projectID]
            let allEnvs = loadedEnvs ?? []
            let envs = environmentID.map { id in allEnvs.filter { $0.id == id } } ?? allEnvs
            let single = environmentID.flatMap { id in allEnvs.first { $0.id == id } }
            let loadingEnvs = state.busy.contains("env:" + projectID)
            let reloading = loadingEnvs || state.isReloading
            let keys = envs.flatMap { env in
                state.services(project: projectID, env: env.id).map { LinkKey(projectID: projectID, environmentID: env.id, relationship: $0) }
            }
            let isOn: (LinkKey) -> Bool = { state.link(project: $0.projectID, env: $0.environmentID, relationship: $0.relationship).port != nil }
            let tabs = [TabItem(id: "all", title: "All", count: keys.count)]
                + ServiceKind.allCases.compactMap { kind -> TabItem? in
                    let n = keys.filter { ServiceKind($0.relationship) == kind }.count
                    guard n > 0 else { return nil }
                    let names = keys.filter { ServiceKind($0.relationship) == kind }.map(\.relationship)
                    let valkey = kind == .cache && names.contains { $0.lowercased().contains("valkey") }
                    let redis = kind == .cache && names.contains { $0.lowercased().contains("redis") }
                    let title = kind == .cache ? (valkey && redis ? "Redis / Valkey" : (valkey ? "Valkey" : "Redis")) : kind.title
                    return TabItem(id: kind.rawValue, title: title, count: n, symbol: kind.symbol,
                                   brand: valkey && !redis ? .valkey : BrandIcon.forKind(kind))
                }
                + [TabItem(id: "@connected", title: "Connected", count: keys.filter(isOn).count, symbol: "bolt.horizontal")]
            let visible: (LinkKey) -> Bool = { key in
                tab == "all" || (tab == "@connected" ? isOn(key) : ServiceKind(key.relationship).rawValue == tab)
            }
            let production = single?.isProduction == true
            VStack(spacing: 0) {
                PageHeader(symbol: production ? "exclamationmark.triangle.fill" : (single == nil ? "shippingbox" : "square.stack.3d.up"),
                           title: single.map { "\($0.title) · \(project.displayName)" } ?? project.displayName,
                           subtitle: single.map { "\($0.type.capitalized) environment · \(project.id) · \(state.accountName(project.accountID))" }
                               ?? "\(project.id) · \(project.region) · \(state.accountName(project.accountID))",
                           tint: production ? StatusColor.production : .primary,
                           production: production) {
                    HeaderButton(title: "Copy ID", symbol: "doc.on.doc") { Dialog.copy(project.id) }
                    HeaderButton(title: reloading ? "Reloading…" : "Reload", symbol: "arrow.clockwise", disabled: reloading) { reload() }
                        .help("Ask the server again for the environments and their services")
                }
                if production {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                        Text("You are looking at PRODUCTION")
                        Spacer()
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(StatusColor.production)
                    .padding(.horizontal, 32).padding(.vertical, 9)
                    .background(StatusColor.production.opacity(0.08))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        FilterTabs(tabs: tabs, selection: $tab)
                        if let reason = state.environmentsError(project: projectID) {
                            LoadErrorNotice(message: allEnvs.isEmpty ? "Could not load the environments."
                                                                     : "Could not reload the environments. This is the last list that loaded.",
                                            reason: reason, busy: reloading,
                                            signIn: { state.signInAndReload(project: projectID) }) { reload() }
                        } else if loadedEnvs == nil {
                            HStack(spacing: 8) {
                                if loadingEnvs { ProgressView().controlSize(.small) }
                                Text(loadingEnvs ? "Loading environments…" : "Environments are not loaded yet.").foregroundStyle(.secondary)
                                if !loadingEnvs { Button("Load") { reload() }.buttonStyle(.link) }
                            }
                        } else if allEnvs.isEmpty {
                            Text("This project has no environments.").foregroundStyle(.secondary)
                        } else if let environmentID, single == nil {
                            HStack(spacing: 8) {
                                Text("The environment “\(environmentID)” is not in this project any more.").foregroundStyle(.secondary)
                                Button("Show Project") { state.selection = .project(projectID) }.buttonStyle(.link)
                            }
                        }
                        ForEach(envs) { env in
                            let items = keys.filter { $0.environmentID == env.id && visible($0) }
                            if single != nil || !items.isEmpty || state.servicesError(project: projectID, env: env.id) != nil {
                                EnvironmentSection(project: project, env: env, items: items, standalone: single != nil,
                                                   total: keys.filter { $0.environmentID == env.id }.count,
                                                   connected: keys.filter { $0.environmentID == env.id && isOn($0) }.count)
                            }
                        }
                    }
                    .padding(.horizontal, 32).padding(.vertical, 24)
                    .thinScrollers()
                }
            }
            .task(id: projectID + "/" + (environmentID ?? "")) {
                await state.loadEnvironments(projectID)
                // On an environment's own page, ask the server once which services it has.
                if let id = environmentID, !state.servicesLoaded(project: projectID, env: id),
                   let env = state.registry.environments[projectID]?.first(where: { $0.id == id }) {
                    await state.loadRelationships(project: projectID, env: env)
                }
            }
            .onChange(of: tabs.map(\.id)) { _, ids in if !ids.contains(tab) { tab = "all" } }
        } else {
            ContentUnavailableView("Project unavailable", systemImage: "shippingbox")
        }
    }

    /// Environments and services, not just the environment list.
    private func reload() {
        Task { await state.reloadProject(projectID, environment: environmentID) }
    }
}

/// The cards of one environment under a header that names it, so an action is never taken on the wrong one.
struct EnvironmentSection: View {
    @Environment(AppState.self) private var state
    let project: Project
    let env: EnvInfo
    let items: [LinkKey]
    let standalone: Bool
    let total: Int
    let connected: Int

    var body: some View {
        let loading = state.busy.contains("rel:\(project.id)/\(env.id)")
        let loaded = state.servicesLoaded(project: project.id, env: env.id)
        let failure = state.servicesError(project: project.id, env: env.id)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if !standalone {
                    Button { state.selection = .environment(project.id, env.id) } label: {
                        HStack(spacing: 6) {
                            Text(env.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            if env.isProduction { ProdBadge() }
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open only this environment")
                    .accessibilityLabel("\(env.title)\(env.isProduction ? ", production" : ""). Open only this environment")
                    if env.type.lowercased() != env.title.lowercased() {
                        Text(env.type.capitalized).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Text("\(connected) of \(total) connected").font(.system(size: 12)).foregroundStyle(.secondary)
                if loading {
                    ProgressView().controlSize(.small)
                    Text("Asking the environment for its services…").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if !loaded && failure == nil {
                    Button("Show all services") { loadServices() }.buttonStyle(.link).font(.system(size: 12))
                }
                Spacer()
                SSHButton(project: project, env: env)
                let opening = state.isOpeningAll(project: project.id, env: env.id)
                HeaderButton(title: opening ? "Opening…" : "Open All", symbol: "bolt.horizontal", disabled: opening || connected == total) {
                    Task { await state.openAll(project: project.id, env: env) }
                }
                .help("Open every service of \(env.title)")
                HeaderButton(title: "Close All", symbol: "xmark.circle", disabled: connected == 0 && !opening) {
                    state.confirmCloseAll(project: project.id, env: env)
                }
                .help("Close the connections of \(env.title) only")
            }
            if let failure {
                LoadErrorNotice(message: loaded ? "Could not reload the services of \(env.title). This is the last list that loaded."
                                                : "Could not load the services of \(env.title). Only the database and saved connections are shown.",
                                reason: failure, busy: loading,
                                signIn: { state.signInAndReload(project: project.id, environment: env.id) }) { loadServices() }
            }
            if items.isEmpty {
                Text(total == 0 ? "This environment has no services." : "No services of this kind.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 16)], spacing: 16) {
                ForEach(items) { key in
                    LinkCard(key: key, title: key.relationship, subtitle: ServiceKind.label(key.relationship), showProdBadge: false)
                }
            }
        }
    }

    private func loadServices() {
        Task { await state.loadRelationships(project: project.id, env: env) }
    }
}

/// Opens a shell on the environment in the user's terminal app. A cluster (Pro production and staging) asks which node first.
struct SSHButton: View {
    @Environment(AppState.self) private var state
    let project: Project
    let env: EnvInfo
    @State private var choosing = false

    var body: some View {
        let loading = state.isLoadingSSH(project: project.id, env: env.id)
        let nodes = state.sshNodes(project: project.id, env: env.id) ?? []
        let fixed = state.fixedTerminal(for: .ssh)
        let place = state.terminalPhrase(for: .ssh)
        HeaderButton(title: loading ? "Finding nodes…" : "SSH", symbol: "terminal", disabled: loading) { press() }
            .help(nodes.count > 1 ? "Open a shell on one of the \(nodes.count) nodes of \(env.title), \(place)"
                                  : "Open a shell on \(env.title), \(place)")
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 1) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SSH · \(env.title)").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text("\(nodes.count) nodes · opens \(place)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 6)
                    .accessibilityElement(children: .combine)
                    ForEach(nodes, id: \.self) { node in
                        MenuRow(title: "Node \(node)", symbol: "server.rack", destructive: false) {
                            pick { state.openSSH(project: project.id, env: env, instance: node) }
                        }
                    }
                    MenuRow(title: "Open All Nodes", symbol: "rectangle.split.3x1", destructive: false) {
                        pick { state.openSSH(project: project.id, env: env, nodes: nodes) }
                    }
                    .help(fixed.map { $0.splits ? "A shell on each of the \(nodes.count) nodes, side by side in one \($0.title) window"
                                                : "A shell on each of the \(nodes.count) nodes, each in its own \($0.title) window" }
                          ?? "A shell on each of the \(nodes.count) nodes: side by side in iTerm or cmux, a window each in other terminal apps")
                    Divider().padding(.vertical, 4).padding(.horizontal, 4)
                    ForEach(nodes, id: \.self) { node in
                        MenuRow(title: "Copy Command for Node \(node)", symbol: "doc.on.doc", destructive: false) {
                            pick { Dialog.copy(state.sshCommand(project: project.id, env: env.id, instance: node)) }
                        }
                    }
                    Divider().padding(.vertical, 4).padding(.horizontal, 4)
                    MenuRow(title: "Check Nodes Again", symbol: "arrow.clockwise", destructive: false) {
                        pick { Task { await state.loadSSHNodes(project: project.id, env: env) } }
                    }
                }
                .padding(6)
                .frame(minWidth: 230, maxWidth: 300)
                .fixedSize()
            }
    }

    /// Closes the menu first, so an alert the action opens is not fighting the popover for the window.
    private func pick(_ action: @escaping () -> Void) {
        choosing = false
        DispatchQueue.main.async(execute: action)
    }

    private func press() {
        if let nodes = state.sshNodes(project: project.id, env: env.id) { act(on: nodes); return }
        Task {
            if let nodes = await state.loadSSHNodes(project: project.id, env: env) { act(on: nodes) }
        }
    }

    private func act(on nodes: [String]) {
        if nodes.count > 1 { choosing = true } else { state.openSSH(project: project.id, env: env, instance: nodes.first) }
    }
}

extension LinkCard {
    fileprivate func menu(_ link: AppState.LinkState) -> [MenuEntry] {
        var out: [MenuEntry] = [.action("Show Details", symbol: "info.circle") { state.detail = key }]
        if let port = link.port { out.append(.action("Copy Address", symbol: "doc.on.doc") { Dialog.copy("127.0.0.1:\(port)") }) }
        if link.port != nil, key.relationship.lowercased().hasPrefix("database") {
            out.append(.action(state.fixedTerminal(for: .mysql).map { "Open MySQL in \($0.title)" } ?? "Open MySQL in a Terminal…", symbol: "terminal") { state.openMySQL(key) })
        }
        if let ep = link.endpoint, ep.isDatabase {
            out += [.action("Copy MCP URL", symbol: "link") { Dialog.copy("http://127.0.0.1:\(ep.mcpPort)/mcp") },
                    .action("Copy “claude mcp add” Command", symbol: "terminal") { Dialog.copy(state.claudeAddCommand(ep)) }]
        }
        out += [.divider(0),
                .action("Show Environment", symbol: "square.stack.3d.up") { state.selection = .environment(key.projectID, key.environmentID) }]
        return out
    }
}

/// One service of one environment. Idle cards stay fully legible; a connected one gains an accent border and a "Connected" line,
/// amber instead of green on production. The header opens the details (click, or Return / Space when focused).
struct LinkCard: View {
    @Environment(AppState.self) private var state
    let key: LinkKey
    let title: String
    let subtitle: String
    /// Kept for callers; the card now works out by itself whether it is production.
    var warnSubtitle = false
    /// Off where the surrounding section or page header already carries the badge, so it is not repeated on every card.
    var showProdBadge = true
    @State private var hovering = false

    var body: some View {
        let link = state.link(project: key.projectID, env: key.environmentID, relationship: key.relationship)
        let env = state.envInfo(project: key.projectID, env: key.environmentID)
        let production = warnSubtitle || env.isProduction || link.endpoint?.isProduction == true
        let connected = link.port != nil
        let accent: Color? = link.failure != nil ? StatusColor.danger
            : (connected ? (production ? StatusColor.production : Color.green) : nil)
        CardBox(accent: accent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Button { state.detail = key } label: {
                        HStack(alignment: .top, spacing: 12) {
                            IconCircle(symbol: ServiceIcon.symbol(key.relationship),
                                       tint: production ? StatusColor.production : .primary,
                                       brand: BrandIcon.forService(key.relationship))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(title).font(.system(size: 15, weight: .medium)).lineLimit(1).foregroundStyle(.primary)
                                    if link.external != nil {
                                        Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(.secondary)
                                            .help("Opened from a terminal, not by this app")
                                    }
                                }
                                HStack(spacing: 6) {
                                    if production, showProdBadge { ProdBadge(compact: true) }
                                    Text(subtitle).font(.system(size: 13)).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onKeyPress(.return) { state.detail = key; return .handled }
                    .help("Show details and commands")
                    .accessibilityLabel(summary(link, production: production))
                    .accessibilityHint("Shows details and commands")
                    KebabMenu(label: "Actions for \(title)", entries: menu(link))
                        .foregroundStyle(.secondary)
                }
                StatusLine(link: link, production: production) { state.detail = key }
            }
            buttons(link, env: env)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // Mouse convenience only: the empty parts of the card open the details too. Keyboard and VoiceOver use the header button.
        .onTapGesture { state.detail = key }
        .onHover { hovering = $0 }
    }

    /// What VoiceOver reads for the header: service, environment, state.
    private func summary(_ link: AppState.LinkState, production: Bool) -> String {
        var parts = [title, subtitle]
        if production { parts.append("production") }
        if let port = link.port {
            parts.append("connected on port \(port)")
            if link.external != nil { parts.append("opened from a terminal") }
            if let mode = link.mcpMode { parts.append("MCP server running, \(mode.title)") }
            if link.mcpFailure != nil { parts.append("MCP server stopped with an error") }
        } else if link.phase == .connecting {
            parts.append("connecting")
        } else if link.phase == .closing {
            parts.append("closing")
        } else if let failure = link.failure {
            parts.append("failed: \(failure)")
        } else {
            parts.append("not connected")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private func buttons(_ link: AppState.LinkState, env: EnvInfo) -> some View {
        if link.port != nil {
            HStack(spacing: 8) {
                if key.relationship.lowercased().hasPrefix("database") {
                    let phase = link.mcp?.phase
                    let running = phase == .open
                    let busy = phase == .connecting || phase == .closing
                    Button { state.setMCP(project: key.projectID, env: env, relationship: key.relationship, on: !running) } label: {
                        HStack(spacing: 6) {
                            if busy { ProgressView().controlSize(.small) }
                            if busy {
                                // Next to the spinner the full label is wider than a third of a narrow card: drop "MCP" before wrapping.
                                ViewThatFits(in: .horizontal) {
                                    Text(phase == .closing ? "Stopping MCP…" : "Starting MCP…")
                                    Text(phase == .closing ? "Stopping…" : "Starting…")
                                }
                                .lineLimit(1)
                            } else {
                                Text(running ? "Stop MCP" : (link.mcpFailure != nil ? "Restart MCP" : "Start MCP")).lineLimit(1)
                            }
                        }
                    }
                    .accessibilityLabel(phase == .connecting ? "Starting MCP" : (phase == .closing ? "Stopping MCP"
                                        : (running ? "Stop MCP" : (link.mcpFailure != nil ? "Restart MCP" : "Start MCP"))))
                    .buttonStyle(OutlineButtonStyle(tint: running || busy ? nil : Palette.blue))
                    .disabled(busy)
                }
                if key.relationship.lowercased().hasPrefix("database") {
                    Button { state.openMySQL(key) } label: { Image(systemName: "terminal") }
                        .buttonStyle(OutlineButtonStyle())
                        .frame(width: 40)
                        .help("Open the MySQL client on this database, \(state.terminalPhrase(for: .mysql))")
                        .accessibilityLabel("Open MySQL on \(title) in a terminal")
                }
                Button("Disconnect") { state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: false) }
                    .buttonStyle(OutlineButtonStyle())
            }
        } else if link.phase == .connecting {
            Button("Cancel") { state.cancelConnect(key) }
                .buttonStyle(OutlineButtonStyle())
                .help("Stop connecting")
                .accessibilityLabel("Cancel connecting to \(title)")
        } else if link.phase == .closing {
            Button {} label: {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Closing…") }
            }
            .buttonStyle(OutlineButtonStyle())
            .disabled(true)
        } else {
            Button(link.failure == nil ? "Connect" : "Try Again") {
                state.setTunnel(project: key.projectID, env: env, relationship: key.relationship, on: true)
            }
            .buttonStyle(OutlineButtonStyle(prominent: true))
            .accessibilityLabel(link.failure == nil ? "Connect \(title)" : "Try connecting \(title) again")
        }
    }
}

enum ServiceIcon {
    static func symbol(_ service: String) -> String {
        let s = service.lowercased()
        if s.hasPrefix("database") { return "cylinder.split.1x2" }
        if s.contains("search") { return "magnifyingglass" }
        if s.contains("valkey") || s.contains("redis") { return "memorychip" }
        return "network"
    }
}

/// The state of a card in words, never colour alone: "● Connected 127.0.0.1:41000  MCP · RO", "Connecting…",
/// "Not connected", or the one-line reason of a failure with a way to its details.
struct StatusLine: View {
    let link: AppState.LinkState
    var production = false
    /// Opens the full reason of a failure. The link is left out when nil.
    var showDetails: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let port = link.port {
                // One line when the card is wide enough, the MCP badge on its own line when it is not.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { connectedText(port); Spacer(minLength: 6); mcpBadge }
                    VStack(alignment: .leading, spacing: 5) { HStack(spacing: 6) { connectedText(port) }; mcpBadge }
                }
                if let failure = link.mcpFailure {
                    problem("MCP stopped: \(failure)", help: link.mcpFailureDetail ?? failure)
                }
            } else if link.phase == .connecting || link.phase == .closing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(link.phase == .closing ? "Closing…" : "Connecting…").font(.system(size: 13)).foregroundStyle(StatusColor.pending)
                }
            } else if let failure = link.failure {
                problem(failure, help: link.failureDetail ?? failure)
            } else {
                HStack(spacing: 6) {
                    Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("Not connected").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func connectedText(_ port: Int) -> some View {
        let color = production ? StatusColor.production : StatusColor.success
        Circle().fill(production ? StatusColor.production : Color.green).frame(width: 7, height: 7).accessibilityHidden(true)
        Text("Connected").font(.system(size: 13, weight: .semibold)).foregroundStyle(color).fixedSize()
        Text(verbatim: "127.0.0.1:\(port)").font(.system(size: 12, design: .monospaced)).foregroundStyle(.primary).fixedSize()
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var mcpBadge: some View {
        if let mode = link.mcpMode { MCPBadge(mode: mode, production: production) }
    }

    private func problem(_ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(StatusColor.danger).accessibilityHidden(true)
            Text(text).font(.system(size: 13)).foregroundStyle(StatusColor.danger).truncationMode(.tail).help(help)
            if let showDetails {
                Spacer(minLength: 4)
                Button("Show Details", action: showDetails).buttonStyle(.link).font(.system(size: 12, weight: .medium)).fixedSize()
            }
        }
    }
}

// MARK: Audit log page (local record of what this app did; not the platform's activity feed)
struct ActivityPage: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(symbol: "list.bullet", title: "Audit Log",
                       subtitle: "What this app opened and closed since it was launched. Passwords are never recorded.") { EmptyView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if state.audit.isEmpty {
                        Text("Nothing recorded yet.").foregroundStyle(.secondary).padding(.vertical, 24)
                    }
                    ForEach(state.audit) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(entry.date, format: .dateTime.hour().minute().second())
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary)
                            Text(entry.text).font(.system(size: 14)).textSelection(.enabled)
                            Spacer()
                        }
                        .padding(.vertical, 11)
                        Divider().overlay(Palette.border)
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 12)
                .thinScrollers()
            }
        }
    }
}
