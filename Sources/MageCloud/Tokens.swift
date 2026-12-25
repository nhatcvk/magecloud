import AppKit
import SwiftUI

// MARK: Shared status colours and badges

/// Status colours that stay readable as small text on the canvas, cards and their own tinted fills.
/// Use these for text and icons; the plain system colours are fine for dots and fills only.
enum StatusColor {
    private static func dynamic(light: NSColor, dark: NSColor, lightHC: NSColor? = nil, darkHC: NSColor? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
            switch match {
            case .accessibilityHighContrastDarkAqua: return darkHC ?? dark
            case .accessibilityHighContrastAqua: return lightHC ?? light
            case .darkAqua: return dark
            default: return light
            }
        })
    }

    /// Connected, running.
    static let success = dynamic(light: NSColor(red: 0.05, green: 0.45, blue: 0.20, alpha: 1), dark: NSColor(red: 0.40, green: 0.85, blue: 0.50, alpha: 1),
                                 lightHC: NSColor(red: 0.02, green: 0.33, blue: 0.13, alpha: 1))
    /// Something failed.
    static let danger = dynamic(light: NSColor(red: 0.72, green: 0.11, blue: 0.11, alpha: 1), dark: NSColor(red: 1.0, green: 0.50, blue: 0.47, alpha: 1),
                                lightHC: NSColor(red: 0.55, green: 0.05, blue: 0.05, alpha: 1))
    /// Production, and anything that writes to it: the system red the app used from the start, always paired with the icon and the word.
    static let production = dynamic(light: .systemRed, dark: .systemRed, lightHC: NSColor(red: 0.62, green: 0.04, blue: 0.06, alpha: 1))
    /// Busy: connecting, closing, starting.
    static let pending = dynamic(light: NSColor(red: 0.55, green: 0.40, blue: 0.0, alpha: 1), dark: NSColor(red: 0.95, green: 0.80, blue: 0.30, alpha: 1))
}

/// The one way production is marked: an icon and the word, never colour alone.
struct ProdBadge: View {
    var compact = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: compact ? 8 : 9, weight: .bold))
            Text("PROD").font(.system(size: compact ? 9 : 10, weight: .bold))
        }
        .foregroundStyle(StatusColor.production)
        .padding(.horizontal, compact ? 4 : 5)
        .padding(.vertical, 2)
        .background(StatusColor.production.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(StatusColor.production.opacity(0.45), lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Production")
        .help("Production")
    }
}

/// Marks a running MCP server and whether it may write: "MCP · RO" or "MCP · RW".
struct MCPBadge: View {
    let mode: MCPMode
    var production = false

    private var writes: Bool { mode == .readWrite }
    private var color: Color { writes ? (production ? StatusColor.production : StatusColor.pending) : Color.secondary }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: writes ? "pencil" : "lock.fill").font(.system(size: 8, weight: .bold))
            Text("MCP · \(mode.badge)").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(writes ? 0.5 : 0.3), lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MCP server running, \(mode.title)\(writes && production ? ", on production" : "")")
        .help(writes ? (production ? "MCP server can WRITE to production data" : "MCP server can write to this database") : "MCP server is read-only")
    }
}
