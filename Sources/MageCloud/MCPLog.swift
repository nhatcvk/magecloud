import AppKit
import SwiftUI

/// One record of the MCP server's log: "2026-12-29 22:26:04,963 - config - INFO - message", plus any lines that follow it (a traceback).
struct MCPLogEntry: Identifiable, Equatable {
    enum Level { case normal, warning, error }

    let id: Int
    /// "12-29 22:26:04"; empty when the line did not start with a date.
    let time: String
    let level: Level
    var message: String
    /// As written in the file, for copying.
    var raw: String

    var isQuery: Bool { message.hasPrefix("Executing query") }
}

/// Reads the end of a log file, then only what was added to it. Follows the file when the server rotates it.
actor MCPLogReader {
    private static let maxBytes: UInt64 = 512 * 1024
    private static let maxEntries = 2000

    private let path: String
    private let secrets: [String]
    private var offset: UInt64 = 0
    private var fileNumber: UInt64?
    /// Bytes after the last newline: a line still being written.
    private var partial = Data()
    private var entries: [MCPLogEntry] = []
    private var nextID = 0

    init(path: String, secrets: [String]) {
        self.path = path
        self.secrets = secrets.filter { $0.count >= 4 }
    }

    /// All entries, oldest first, or nil when nothing was added since the last call.
    func poll() -> [MCPLogEntry]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return nil }
        let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        if number != fileNumber || size < offset {
            fileNumber = number
            offset = 0
            partial = Data()
        }
        guard size > offset, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        var skipsFirstLine = false
        if size - offset > Self.maxBytes {
            offset = size - Self.maxBytes
            partial = Data()
            skipsFirstLine = true   // reading starts in the middle of a line
        }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: Int(size - offset)), !data.isEmpty else { return nil }
        offset += UInt64(data.count)

        // Only whole lines are decoded, so neither a character nor a secret is ever cut in two.
        var lines = (partial + data).split(separator: 0x0A, omittingEmptySubsequences: false)
        partial = lines.popLast().map { Data($0) } ?? Data()
        if skipsFirstLine, !lines.isEmpty { lines.removeFirst() }
        guard !lines.isEmpty else { return nil }
        for line in lines { add(String(decoding: line, as: UTF8.self)) }
        // Trimmed in steps, so the view does not have to redraw everything for each new line.
        if entries.count > Self.maxEntries + 500 { entries.removeFirst(entries.count - Self.maxEntries) }
        return entries
    }

    private func add(_ line: String) {
        var text = Redact.secrets(line)
        for secret in secrets { text = text.replacingOccurrences(of: secret, with: "***") }
        if text.hasSuffix("\r") { text.removeLast() }

        if let match = text.wholeMatch(of: #/\d{4}-(\d\d-\d\d \d\d:\d\d:\d\d),\d+ - \S+ - ([A-Z]+) - (.*)/#) {
            let level: MCPLogEntry.Level
            switch match.2 {
            case "ERROR", "CRITICAL": level = .error
            case "WARNING": level = .warning
            default: level = .normal
            }
            entries.append(MCPLogEntry(id: nextID, time: String(match.1), level: level, message: String(match.3), raw: text))
            nextID += 1
        } else if let last = entries.indices.last {
            entries[last].message += "\n" + text
            entries[last].raw += "\n" + text
        } else if !text.isEmpty {
            entries.append(MCPLogEntry(id: nextID, time: "", level: .normal, message: text, raw: text))
            nextID += 1
        }
    }
}

/// Right-pane page with the MCP server's log, over the connection's details: updates by itself, with a filter and a search.
struct MCPLogPage: View {
    private enum Filter: String, CaseIterable {
        case all = "All", queries = "Queries", problems = "Problems"
    }

    let path: String
    let link: AppState.LinkState
    let env: EnvInfo
    let projectName: String
    let back: () -> Void
    @State private var entries: [MCPLogEntry] = []
    @State private var loaded = false
    @State private var filter = Filter.all
    @State private var search = ""
    @State private var following = true

    private var shown: [MCPLogEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return entries.filter { entry in
            switch filter {
            case .all: break
            case .queries: if !entry.isQuery { return false }
            case .problems: if entry.level == .normal { return false }
            }
            return query.isEmpty || entry.raw.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            header
            Divider().overlay(Palette.border)
            HStack(spacing: 10) {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search log", text: $search, prompt: Text("Search log"))
                    .textFieldStyle(.roundedBorder).font(.system(size: 13)).frame(maxWidth: 240)
                Spacer(minLength: 4)
                CopyButton(text: shown.map(\.raw).joined(separator: "\n"), help: "Copy the lines shown")
                    .disabled(shown.isEmpty)
                Button(action: reveal) { Image(systemName: "folder") }
                    .buttonStyle(.borderless)
                    .help("Show the log file in Finder").accessibilityLabel("Show the log file in Finder")
            }
            .padding(.horizontal, 32).padding(.vertical, 10)
            Divider().overlay(Palette.border)
            MCPLogText(entries: shown, following: $following)
                .overlay {
                    if loaded && shown.isEmpty {
                        Text(entries.isEmpty ? "Nothing logged yet." : "No matching lines.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !following && !shown.isEmpty {
                        Button { following = true } label: { Label("Latest", systemImage: "arrow.down").padding(.horizontal, 12) }
                            .buttonStyle(OutlineButtonStyle()).fixedSize().padding(.trailing, 32).padding(.bottom, 16)
                            .help("Go to the newest line and follow the log")
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
        .task(id: "\(path)|\(link.port ?? 0)") {
            // The open tunnel's password is removed from what is shown, should the server ever log it.
            let password = link.port.flatMap { TunnelInfo.credentials(port: $0)?.password }
            let reader = MCPLogReader(path: path, secrets: [password].compactMap { $0 })
            while !Task.isCancelled {
                let new = await reader.poll()
                if Task.isCancelled { return }
                if let new { entries = new }
                loaded = true
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Back (Esc)")
            .accessibilityLabel("Back")
            IconCircle(symbol: "text.alignleft", size: 48, tint: env.isProduction ? StatusColor.production : .primary)
            VStack(alignment: .leading, spacing: 3) {
                Text("MCP Log").font(.system(size: 19, weight: .semibold))
                HStack(spacing: 6) {
                    if env.isProduction { ProdBadge() }
                    (Text(env.title).foregroundStyle(env.isProduction ? StatusColor.production : Color.secondary)
                        + Text(" · " + projectName).foregroundStyle(.secondary))
                        .font(.system(size: 14)).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if let mode = link.mcpMode { MCPBadge(mode: mode, production: env.isProduction) }
        }
        .padding(.leading, 18).padding(.trailing, 32).padding(.top, 26).padding(.bottom, 20)
    }

    /// The file, or its folder while the server has not written one.
    private func reveal() {
        let file = URL(fileURLWithPath: path)
        let exists = FileManager.default.fileExists(atPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([exists ? file : file.deletingLastPathComponent()])
    }
}

/// An AppKit text view, because SwiftUI's Text cannot select across lines. Stays at the newest line until the user scrolls up.
private struct MCPLogText: NSViewRepresentable {
    let entries: [MCPLogEntry]
    @Binding var following: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1: the height of the text is exact, which scrolling to its end depends on.
        let text = NSTextView(usingTextLayoutManager: false)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 27, height: 12)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("MCP server log")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.controlSize = .small
        scroll.documentView = text
        context.coordinator.attach(scroll, text)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.setFollowing = { following = $0 }
        coordinator.show(entries, following: following)
    }

    @MainActor
    final class Coordinator: NSObject {
        var setFollowing: (Bool) -> Void = { _ in }
        private weak var scroll: NSScrollView?
        private weak var text: NSTextView?
        private var rendered: [MCPLogEntry] = []
        private var following = true
        private var lastSize = NSSize.zero
        private var moving = false

        func attach(_ scroll: NSScrollView, _ text: NSTextView) {
            self.scroll = scroll
            self.text = text
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: name, object: scroll.contentView)
            }
        }

        func show(_ entries: [MCPLogEntry], following: Bool) {
            guard let storage = text?.textStorage else { return }
            let jumps = following && !self.following
            self.following = following
            guard entries != rendered else {
                if jumps { scrollToEnd() }
                return
            }
            moving = true
            // New lines are appended, so a selection survives them; anything else (a filter, a trim) replaces the text.
            if !rendered.isEmpty, entries.count > rendered.count, Array(entries.prefix(rendered.count)) == rendered {
                storage.append(Self.format(entries[rendered.count...]))
            } else {
                storage.setAttributedString(Self.format(entries[...]))
            }
            rendered = entries
            moving = false
            if following { scrollToEnd() }
        }

        private func scrollToEnd() {
            guard let text, let container = text.textContainer else { return }
            moving = true
            text.layoutManager?.ensureLayout(for: container)
            text.scrollToEndOfDocument(nil)
            moving = false
        }

        /// A scroll by the user decides whether to follow; a resize only keeps the end in view.
        @objc private func moved() {
            guard !moving, let scroll, let text else { return }
            let visible = scroll.contentView.bounds
            if visible.size != lastSize {
                lastSize = visible.size
                if following { scrollToEnd() }
                return
            }
            let atEnd = visible.maxY >= text.frame.height - 12
            guard atEnd != following else { return }
            following = atEnd
            DispatchQueue.main.async { [self] in setFollowing(atEnd) }
        }

        private static func format(_ entries: ArraySlice<MCPLogEntry>) -> NSAttributedString {
            let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let style = NSMutableParagraphStyle()
            // Wrapped lines start under the message, not under the time.
            style.headIndent = ("0" as NSString).size(withAttributes: [.font: font]).width * 16
            style.paragraphSpacing = 3
            let out = NSMutableAttributedString()
            func add(_ string: String, _ color: NSColor) {
                out.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
            }
            for entry in entries {
                add(entry.time.padding(toLength: 16, withPad: " ", startingAt: 0), .secondaryLabelColor)
                // The word as well as the colour.
                switch entry.level {
                case .normal: break
                case .warning: add("WARNING ", NSColor(StatusColor.pending))
                case .error: add("ERROR ", NSColor(StatusColor.danger))
                }
                // U+2028 breaks the line but not the paragraph, so a traceback keeps the indent.
                add(entry.message.replacingOccurrences(of: "\n", with: "\u{2028}") + "\n",
                    entry.level == .error ? NSColor(StatusColor.danger) : .labelColor)
            }
            return out
        }
    }
}
