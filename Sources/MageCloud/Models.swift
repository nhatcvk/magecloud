import Foundation

/// One Adobe account = one magento-cloud CLI session (MAGENTO_CLOUD_CLI_SESSION_ID).
struct Account: Codable, Identifiable, Hashable {
    var id: String          // CLI session id
    var label: String       // optional nickname chosen by the user
    var user: String?       // e-mail or username reported by auth:info
    /// Where the sign-in page was last opened: a Chrome profile directory, "" for the default browser, nil if never chosen.
    var chromeProfile: String?

    var displayName: String {
        if !label.isEmpty { return label }
        return user ?? id
    }
}

/// One Chrome profile, as listed in Chrome's "Local State" file.
struct ChromeProfile: Identifiable, Hashable {
    var id: String          // profile directory, e.g. "Default" or "Profile 2"
    var name: String
    var email: String

    var title: String { email.isEmpty ? name : "\(name) (\(email))" }
}

struct Project: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var region: String
    var accountID: String
    var alias: String = ""
    /// Listed in the sidebar. The user chooses; a project the account was merely assigned is not. Nil only in registries from before this choice existed.
    var inSidebar: Bool?

    var displayName: String { alias.isEmpty ? title : alias }
}

struct EnvInfo: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var status: String
    var type: String

    var isProduction: Bool { type.lowercased() == "production" }
}

/// A saved tunnel target with a port that never changes.
struct Endpoint: Codable, Identifiable, Hashable {
    var projectID: String
    var environmentID: String
    var environmentType: String
    var app: String
    var relationship: String
    var localPort: Int
    var mcpPort: Int
    var mcpWritable: Bool = false

    var id: String { "\(projectID)/\(environmentID)/\(app)/\(relationship)" }
    var isProduction: Bool { environmentType.lowercased() == "production" }
    var isDatabase: Bool { relationship.lowercased().hasPrefix("database") }
}

struct Settings: Codable, Hashable {
    var mcpDirectory: String = ""
    var exclusiveAccounts: Bool = false
    var closeOnSleep: Bool = true
    /// Where a sign-in page was last opened for any account: the starting choice for an account that has none of its own. Optional so older registries still load.
    var lastChromeProfile: String?
    /// Bundle identifier of the terminal app that was used last: the starting choice when the app asks. Nil = Terminal.
    var terminalApp: String?
    /// The terminal app fixed for a kind of session ("ssh", "mysql") with "Don't ask again": kind → bundle identifier.
    /// A kind that is missing is asked every time. Optional so older registries still load.
    var terminalFor: [String: String]?
    /// Close every tunnel and MCP server when the app quits, is force-quit or crashes. Nil (older registries) = yes.
    /// When off, tunnels stay open after the app is gone and show up again as terminal-opened ones; MCP servers are still stopped.
    var closeOnExit: Bool?
    /// Minutes without a request after which a running MCP server is stopped. Nil = 30, 0 = never.
    var mcpIdleMinutes: Int?

    /// The project that was open last, shown again at the next launch.
    var lastProject: String?

    var closesOnExit: Bool { closeOnExit ?? true }
    var mcpIdleLimit: Int { max(0, mcpIdleMinutes ?? 30) }
}

struct Registry: Codable {
    var accounts: [Account] = []
    var projects: [Project] = []
    var environments: [String: [EnvInfo]] = [:]     // by project id
    var apps: [String: [String]] = [:]              // by project id
    var endpoints: [Endpoint] = []
    var services: [String: [String]]?               // "project/env" -> service names, cached
    /// "project/env" -> instance numbers of its nodes ("1", "2", "3" on a Pro cluster), cached. Empty = one host, no instance to choose.
    var sshNodes: [String: [String]]?
    /// CLI sessions the user removed from the app: found on disk again at every launch, but not listed again.
    var hiddenSessions: [String]?
    var settings = Settings()
}

enum AccountStatus: Equatable {
    case unknown
    case checking
    case signedIn(user: String)
    /// The CLI plainly said there is no session.
    case signedOut
    /// The session could not be checked (no network, timeout, the CLI failed). Not the same as signed out.
    case unreachable(String)
    case error(String)

    var isSignedIn: Bool { if case .signedIn = self { return true }; return false }
    /// The reason carried by `.unreachable` and `.error`.
    var failureReason: String? {
        switch self {
        case .unreachable(let reason), .error(let reason): return reason
        default: return nil
        }
    }
}

enum LinkPhase: Equatable {
    case connecting
    case open
    case closing
    case failed(String)

    var isFailed: Bool { if case .failed = self { return true }; return false }
}

/// What a running MCP server lets its clients do.
enum MCPMode: Equatable {
    case readOnly
    case readWrite

    /// Short badge text.
    var badge: String { self == .readOnly ? "RO" : "RW" }
    var title: String { self == .readOnly ? "Read-only" : "Read & write" }
}

/// A button offered next to a banner message.
enum BannerAction: Equatable {
    /// Show the Settings window on this tab ("general" or "accounts").
    case openSettings(tab: String)
    /// Start the browser sign-in of this account.
    case signIn(account: String)
    /// Ask the CLI again about this account.
    case refreshAccount(String)
    /// Look for the magento-cloud CLI again.
    case recheckCLI
    /// Show the details of this connection.
    case showDetail(LinkKey)
    /// Start the browser sign-in of this account, then open this connection again.
    case signInAndConnect(account: String, LinkKey)

    /// Strings only, so the action can ride along in a system notification and be found again when it is clicked.
    var userInfo: [String: String] {
        switch self {
        case .openSettings(let tab): return ["kind": "settings", "a": tab]
        case .signIn(let account): return ["kind": "signIn", "a": account]
        case .refreshAccount(let account): return ["kind": "refresh", "a": account]
        case .recheckCLI: return ["kind": "cli"]
        case .showDetail(let k): return ["kind": "detail", "p": k.projectID, "e": k.environmentID, "r": k.relationship]
        case .signInAndConnect(let account, let k):
            return ["kind": "signInConnect", "a": account, "p": k.projectID, "e": k.environmentID, "r": k.relationship]
        }
    }

    init?(userInfo info: [String: String]) {
        var key: LinkKey? {
            guard let p = info["p"], let e = info["e"], let r = info["r"] else { return nil }
            return LinkKey(projectID: p, environmentID: e, relationship: r)
        }
        switch (info["kind"], info["a"]) {
        case ("settings", let tab?): self = .openSettings(tab: tab)
        case ("signIn", let account?): self = .signIn(account: account)
        case ("refresh", let account?): self = .refreshAccount(account)
        case ("cli", _): self = .recheckCLI
        case ("detail", _): guard let key else { return nil }; self = .showDetail(key)
        case ("signInConnect", let account?): guard let key else { return nil }; self = .signInAndConnect(account: account, key)
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .openSettings: return "Open Settings…"
        case .signIn, .signInAndConnect: return "Sign In…"
        case .refreshAccount, .recheckCLI: return "Check Again"
        case .showDetail: return "Show Details"
        }
    }
}

/// A tunnel or MCP server that stopped with an error and can be tried again.
struct FailedLink: Identifiable, Hashable {
    enum Kind: Hashable { case tunnel, mcp }

    var kind: Kind
    var endpoint: Endpoint
    /// One line.
    var reason: String
    /// "Project · environment · service".
    var label: String

    var id: String { (kind == .tunnel ? "tunnel:" : "mcp:") + endpoint.id }
    var key: LinkKey { LinkKey(projectID: endpoint.projectID, environmentID: endpoint.environmentID, relationship: endpoint.relationship) }
}

/// A tunnel listed in the CLI's tunnel-info.json. Never holds the password.
struct ExternalTunnel: Identifiable, Hashable {
    var projectID: String
    var environmentID: String
    var app: String
    var relationship: String
    var localPort: Int
    var pid: Int32

    var id: String { "\(projectID)/\(environmentID)/\(app)/\(relationship)" }
}

enum Ports {
    static let tunnelBase = 41000
    static let mcpBase = 9101
}

enum Validate {
    /// Same rule the CLI applies to session ids.
    static func sessionID(_ s: String) -> Bool {
        !s.hasPrefix("api-token-") && s.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil
    }
    /// Project, environment, app and relationship names passed to the CLI.
    static func identifier(_ s: String) -> Bool {
        s.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$", options: .regularExpression) != nil
    }
}

/// Identifies one service of one environment, connected or not.
struct LinkKey: Identifiable, Hashable {
    var projectID: String
    var environmentID: String
    var relationship: String
    var id: String { "\(projectID)/\(environmentID)/\(relationship)" }
}

enum ServiceKind: String, CaseIterable, Identifiable {
    case database, cache, search, other
    var id: String { rawValue }

    init(_ relationship: String) {
        let s = relationship.lowercased()
        if s.hasPrefix("database") || s.contains("mysql") || s.contains("maria") { self = .database }
        else if s.contains("valkey") || s.contains("redis") { self = .cache }
        else if s.contains("search") || s.contains("elastic") { self = .search }
        else { self = .other }
    }

    var symbol: String {
        switch self {
        case .database: return "cylinder.split.1x2"
        case .cache: return "memorychip"
        case .search: return "magnifyingglass"
        case .other: return "network"
        }
    }

    /// Name for one service, e.g. "Valkey" for valkey-session and "Redis" for redis.
    static func label(_ relationship: String) -> String {
        let s = relationship.lowercased()
        if s.contains("valkey") { return "Valkey" }
        if s.contains("redis") { return "Redis" }
        if s.contains("opensearch") { return "OpenSearch" }
        if s.contains("elastic") { return "Elasticsearch" }
        return ServiceKind(relationship).title
    }

    var title: String {
        switch self {
        case .database: return "Database"
        case .cache: return "Redis / Valkey"
        case .search: return "Search"
        case .other: return "Other"
        }
    }
}
