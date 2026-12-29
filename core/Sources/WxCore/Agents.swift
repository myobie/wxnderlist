import Foundation
import GRDB

/// One of your agents as Settings ▸ Agents shows it: the member (synced as a
/// user, any name) with what only you see: which assistant it's for, whose
/// work it picks up, its connector URL's dates (the URL itself is shown only
/// when it's made), and the prompts and walkthrough the server writes.
public struct Agent: Sendable, Identifiable, Equatable {
    public enum Assistant: String, Sendable, CaseIterable {
        case claude, chatgpt
        public var name: String { self == .claude ? "Claude" : "ChatGPT" }
    }

    /// Its two ways in, a tab each in Settings ▸ Agents: `wx` in a coding agent, which hears about
    /// work as it's assigned, or only the MCP URL, in a chat that looks when you ask.
    public enum Tab: String, Sendable, CaseIterable {
        case wx, mcp
        public var title: String { self == .wx ? "wx" : "MCP only" }
    }

    /// Somewhere `wx` (or a token) is signed in as it.
    public struct SignIn: Sendable, Identifiable, Equatable {
        public var id: String
        public var name: String
        public var lastUsedAt: String
        /// "wx on Ann's Mac · last used Dec 13".
        public var line: String {
            guard let date = try? Date(lastUsedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) else { return name }
            return "\(name) · last used \(date.formatted(.dateTime.month(.abbreviated).day()))"
        }
    }

    public enum PickupFrom: String, Sendable, CaseIterable { case owner, anyone }

    /// Somewhere it works: one of its shared folders (with its id) or lists.
    public struct Place: Sendable, Equatable, Hashable {
        public enum Kind: String, Sendable { case folder, list }
        public var kind: Kind
        public var id: String?
        public var title: String
    }

    public var user: UserRecord
    public var assistant: Assistant?
    public var pickupFrom: PickupFrom
    /// When its connector URL was made and last used; nil when it has none.
    public var connectorCreatedAt: String?
    public var connectorLastUsedAt: String?
    /// Whether something runs it now (`wx watch`), and when something last did; only its owner is told.
    public var isOnline: Bool
    public var lastSeenAt: String?
    public var signIns: [SignIn]
    /// The prompts to copy: ask in a chat, your own scheduled task, a coding agent with `wx`. None holds a secret.
    public var chatPrompt: String
    public var schedulePrompt: String
    public var watchPrompt: String
    /// How to add the URL to the assistant, step by step.
    public var walkthrough: [String]
    /// Where it works, that you can open (nil from an older server), and how many more.
    public var worksIn: [Place]?
    public var worksInHidden: Int

    public var id: String { user.id }
    public var name: String { user.name }
    public var hasConnector: Bool { connectorCreatedAt != nil }
    /// Its colour: the one picked, or the one from its id until then.
    public var color: AgentColor { AgentColor.of(user) }
    /// An agent is best at a command line; ChatGPT's are mostly chats.
    public var firstTab: Tab { assistant == .chatgpt ? .mcp : .wx }
    /// `watchPrompt`, unless an older server wrote it (it signed in with a token).
    public var codePrompt: String? { watchPrompt.contains("--agent ") ? watchPrompt : nil }

    public init(_ v: JSONValue) throws {
        user = try UserRecord.decode(v)
        assistant = v["assistant"]?.stringValue.flatMap(Assistant.init(rawValue:))
        pickupFrom = v["pickup_from"]?.stringValue.flatMap(PickupFrom.init(rawValue:)) ?? .owner
        connectorCreatedAt = v["connector"]?["created_at"]?.stringValue
        connectorLastUsedAt = v["connector"]?["last_used_at"]?.stringValue
        isOnline = v["online"]?.boolValue ?? false
        lastSeenAt = v["last_seen_at"]?.stringValue
        signIns = (v["sign_ins"]?.arrayValue ?? []).compactMap {
            guard let id = $0["id"]?.stringValue else { return nil }
            return SignIn(id: id, name: $0["name"]?.stringValue ?? "", lastUsedAt: $0["last_used_at"]?.stringValue ?? "")
        }
        chatPrompt = v["prompts"]?["chat"]?.stringValue ?? ""
        schedulePrompt = v["prompts"]?["schedule"]?.stringValue ?? ""
        watchPrompt = v["prompts"]?["watch"]?.stringValue ?? ""
        walkthrough = (v["walkthrough"]?.arrayValue ?? []).compactMap(\.stringValue)
        worksIn = v["works_in"]?.arrayValue.map { places in
            places.compactMap { p in
                guard let kind = p["kind"]?.stringValue.flatMap(Place.Kind.init(rawValue:)), let title = p["title"]?.stringValue else { return nil }
                return Place(kind: kind, id: p["id"]?.stringValue, title: title)
            }
        }
        worksInHidden = v["works_in_hidden"]?.intValue ?? 0
    }
}

/// A token made for an agent, for scripts. (`wx` signs in with `wx login --agent`.)
public struct AgentToken: Sendable, Equatable {
    public var token: String
    /// The `wx` profile the agent's prompt signs in as (claude-garden).
    public var profile: String

    public init(token: String, profile: String = "") {
        self.token = token
        self.profile = profile
    }

    init(_ reply: JSONValue) {
        self.init(token: reply["token"]?.stringValue ?? "", profile: reply["profile"]?.stringValue ?? "")
    }
}

/// Settings ▸ Agents on the Mac: a sidebar of your agents by name (the chosen one
/// selected, its settings beside it), + to add one (a menu: one item per
/// assistant) and − to delete the chosen one (it asks in place). With none, the
/// list says so, or that the server hasn't answered.
public enum AgentMenu {
    public struct Row: Equatable, Sendable {
        public var id: String
        public var name: String
    }

    /// The sidebar's rows, in the server's order. Two with the same name are both there.
    public static func rows(_ agents: [Agent]?) -> [Row] { (agents ?? []).map { Row(id: $0.id, name: $0.name) } }

    /// What an empty sidebar says (nil when it has agents). `agents` is nil until the server answers.
    public static func placeholder(_ agents: [Agent]?) -> String? {
        guard agents?.isEmpty != false else { return nil }
        return agents == nil ? "Needs a connection to the server" : "None yet"
    }

    /// The + menu: an item that adds one for each assistant.
    public static let adds: [(Agent.Assistant, String)] = Agent.Assistant.allCases.map { ($0, "Add an Agent for \($0.name)…") }

    /// The agent the pane shows: the one chosen if it's still there, else the first (nil with none).
    public static func chosen(_ agents: [Agent]?, _ chosenID: String?) -> String? {
        let agents = agents ?? []
        return agents.contains { $0.id == chosenID } ? chosenID : agents.first?.id
    }

    /// The sidebar row to select: the chosen agent's (nil with none).
    public static func selectedRow(_ agents: [Agent]?, _ chosenID: String?) -> Int? {
        rows(agents).firstIndex { $0.id == chosenID }
    }
}

/// Settings for the signed-in person's OAuth connections and legacy links.
public struct MCPConnections: Sendable {
    public enum Permission: String, Sendable, CaseIterable {
        case write = "wx:write"
        case sharing = "wx:share"

        public var action: String { self == .write ? "Remove Write" : "Remove Sharing" }
    }
    public struct App: Identifiable, Sendable, Equatable {
        public enum Mode: String, Sendable { case `self`, agent, legacy }
        public let id: String
        public let label: String
        public let details: String
        public let removable: [Permission]
        public let legacy: Bool
        /// What it's called (the app's name, or what you named it when it signed in as you).
        public let name: String
        public let mode: Mode
        /// Who it acts as: you, or one of your agents.
        public let actorID: String?
        public let scopes: [String]
        public let createdAt: String?
        public let lastUsedAt: String?
        public var canWrite: Bool { scopes.contains(Permission.write.rawValue) }
        public var canShare: Bool { scopes.contains(Permission.sharing.rawValue) }
        /// "Connected Dec 10, 2026 · last used Dec 13" (or "never").
        public var dates: String {
            func day(_ s: String?, year: Bool) -> String? {
                guard let s, let d = (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601)) else { return nil }
                return year ? d.formatted(.dateTime.month(.abbreviated).day().year()) : d.formatted(.dateTime.month(.abbreviated).day())
            }
            let used = day(lastUsedAt, year: false) ?? "never"
            return [day(createdAt, year: true).map { "Connected \($0)" }, "last used \(used)"].compactMap { $0 }.joined(separator: " · ")
        }
    }
    public static let setup = "To use your lists in a chat yourself, you don't need an agent: add this URL to Claude or ChatGPT, choose OAuth, then As me."
    public static let permissions = "Removing a permission takes effect immediately. Sign in again to add permissions. Disconnecting keeps the agent and its assignments."
    public static let migration = "Reconnect with OAuth and select this agent to keep its assignments. Test the new connection before disconnecting this link."
    public let url: String
    public let apps: [App]

    init(_ json: JSONValue) {
        url = json["url"]?.stringValue ?? ""
        apps = (json["connections"]?.arrayValue ?? []).compactMap { item in
            guard let id = item["id"]?.stringValue, let name = item["name"]?.stringValue else { return nil }
            let who = item["mode"] == "self" ? "As me" : "Agent · " + (item["actor"]?.stringValue ?? "")
            let legacy = item["mode"] == "legacy"
            let scopes = item["scopes"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let removable = Permission.allCases.filter { !legacy && scopes.contains($0.rawValue) }
            let titles = ["wx:read": "Read", "wx:write": "Write", "wx:share": "Sharing", "offline_access": "Offline access"]
            let used = item["last_used_at"]?.stringValue.map { String($0.prefix(10)) } ?? "never"
            var details = scopes.compactMap { titles[$0] }
            if let date = item["created_at"]?.stringValue {
                let stamp = date.prefix(16).replacingOccurrences(of: "T", with: " ")
                details.append("Connected \(stamp) UTC")
            }
            details.append("Last used \(used)")
            return App(id: id, label: "\(name) · \(who) · \(id.suffix(6))",
                       details: details.joined(separator: " · "), removable: removable, legacy: legacy,
                       name: name, mode: App.Mode(rawValue: item["mode"]?.stringValue ?? "") ?? .agent,
                       actorID: item["actor_id"]?.stringValue, scopes: scopes,
                       createdAt: item["created_at"]?.stringValue, lastUsedAt: item["last_used_at"]?.stringValue)
        }
    }
}

/// A list or shared folder an agent is on, or could be: Settings ▸ Agents' "Lists and folders".
public struct AgentPlace: Equatable, Hashable, Sendable, Identifiable {
    public var target: InviteTarget
    public var title: String
    /// Its membership there; nil: it isn't on it.
    public var membershipID: String?

    public init(target: InviteTarget, title: String, membershipID: String? = nil) {
        self.target = target; self.title = title; self.membershipID = membershipID
    }

    public var id: String {
        switch target {
        case .list(let id): "list:" + id
        case .folder(let id): "folder:" + id
        }
    }
    public var isFolder: Bool { if case .folder = target { true } else { false } }
    /// "🏡 Home" is Home with its emoji for an icon.
    public var name: String { ListTitle.split(title).name }
    public var emoji: String? { ListTitle.split(title).emoji }
}

extension Store {
    /// The shared folders and lists an agent is on (that you can open), folders first, each by name.
    /// A list in a shared folder is the folder's.
    public func places(ofAgent agentID: String, me: String) throws -> [AgentPlace] {
        try agentPlaces(agentID, me: me).filter { $0.membershipID != nil }
    }

    /// Where you could add it: shared folders and lists you can edit that it isn't on. Never your Inbox.
    public func placesToAdd(agent agentID: String, me: String) throws -> [AgentPlace] {
        try agentPlaces(agentID, me: me).filter { $0.membershipID == nil }
    }

    private func agentPlaces(_ agentID: String, me: String) throws -> [AgentPlace] {
        let rows = try read { db in
            try Row.fetchAll(db, sql: """
                SELECT 1 AS folder, f.id AS id, f.title AS title, mine.role AS role, a.id AS membership
                  FROM shared_folders f
                  JOIN folder_memberships mine ON mine.shared_folder_id = f.id AND mine.user_id = :me AND mine.status = 'accepted'
                  LEFT JOIN folder_memberships a ON a.shared_folder_id = f.id AND a.user_id = :agent
                UNION ALL
                SELECT 0, l.id, l.title, mine.role, a.id
                  FROM lists l
                  JOIN list_memberships mine ON mine.list_id = l.id AND mine.user_id = :me AND mine.status = 'accepted'
                  LEFT JOIN list_memberships a ON a.list_id = l.id AND a.user_id = :agent
                  WHERE l.is_inbox = 0 AND l.shared_folder_id IS NULL
                """, arguments: ["me": me, "agent": agentID])
        }
        return rows.compactMap { row -> AgentPlace? in
            let role: String? = row["role"], membership: String? = row["membership"]
            guard membership != nil || Roles.can(role, "write_tasks") else { return nil }
            let id: String = row["id"]
            return AgentPlace(target: row["folder"] == 1 ? .folder(id) : .list(id), title: row["title"], membershipID: membership)
        }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}

extension SyncEngine {
    /// Adds one of your agents to a list or shared folder; it joins straight away.
    public func addAgent(_ agentID: String, to target: InviteTarget) async throws {
        switch target {
        case .list(let id): try await inviteAgent(agentID, toList: id)
        case .folder(let id): try await inviteAgent(agentID, toFolder: id)
        }
    }

    /// Takes it off one (the × in Settings ▸ Agents).
    public func removeAgent(from place: AgentPlace) async throws {
        guard let id = place.membershipID else { return }
        if place.isFolder { try removeFolderMembership(id) } else { try removeMembership(id) }
        try await sync()
    }
}

extension SyncEngine {
    public func mcpConnections() async throws -> MCPConnections {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock { MCPConnections(try await transport.request("GET", "/connections", [:])) }
    }

    public func removeMCPPermission(_ permission: MCPConnections.Permission, from id: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock {
            _ = try await transport.request("PUT", "/connections/" + id, ["remove": .string(permission.rawValue)])
        }
    }

    public func disconnectMCP(_ id: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("DELETE", "/connections/" + id, [:]) }
    }

    /// `server`: the address this device uses, for the prompt that signs `wx` in to it.
    public func agents(server: String? = nil) async throws -> [Agent] {
        guard !isOffline else { throw EngineError.offline }
        var params: [String: JSONValue] = [:]
        if let server { params["server"] = .string(server) }
        let query = JSONValue.object(params)
        return try await withNetworkLock {
            try (try await transport.request("GET", "/agents", query)["agents"]?.arrayValue ?? []).map(Agent.init)
        }
    }

    /// Makes an agent for an assistant (named for it unless `name` says
    /// otherwise). Returns it with its connector URL and a runner token, both
    /// shown this once.
    public func createAgent(name: String? = nil, assistant: Agent.Assistant?) async throws -> (agent: Agent, token: String, url: String) {
        guard !isOffline else { throw EngineError.offline }
        var params: [String: JSONValue] = [:]
        if let name { params["name"] = .string(name) }
        if let assistant { params["assistant"] = .string(assistant.rawValue) }
        let body = JSONValue.object(params)
        return try await withNetworkLock {
            let reply = try await transport.request("POST", "/agents", body)
            return (try Agent(reply["agent"] ?? .null), reply["token"]?.stringValue ?? "", reply["mcp_url"]?.stringValue ?? "")
        }
    }

    /// Renames one of your agents (like renaming yourself: everyone sharing a list sees it).
    public func renameAgent(_ agent: Agent, to name: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        let body: JSONValue = ["name": .string(name), "revision": .number(Double(agent.user.revision))]
        try await withNetworkLock { _ = try await transport.request("PUT", "/users/\(agent.id)", body) }
    }

    /// Whose work it picks up: only yours, or anyone's in its lists.
    public func setAgentPickup(_ agentID: String, from: Agent.PickupFrom) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("PUT", "/agents/\(agentID)", ["pickup_from": .string(from.rawValue)]) }
    }

    /// The agent's colour (its hexagon, for everyone sharing a list with it).
    public func setAgentColor(_ agentID: String, _ color: AgentColor) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("PUT", "/agents/\(agentID)", ["agent_color": .string(color.rawValue)]) }
    }

    /// A new connector URL for the agent; its old one stops working.
    public func newAgentURL(_ agentID: String) async throws -> String {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            try await transport.request("POST", "/agents/\(agentID)/mcp_url", [:])["mcp_url"]?["url"]?.stringValue ?? ""
        }
    }

    /// A new token for the agent, for scripts (the old ones keep working until signed out).
    public func agentToken(_ id: String) async throws -> AgentToken {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock { AgentToken(try await transport.request("POST", "/agents/\(id)/token", [:])) }
    }

    /// Signs a computer out of the agent: its token stops working.
    public func signOutAgent(_ id: String, signIn: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("DELETE", "/agents/\(id)/sign_ins/\(signIn)", [:]) }
    }

    public func deleteAgent(_ id: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("DELETE", "/agents/\(id)", [:]) }
    }

    /// Duplicates a list on the server (open to-dos and their notes, not the
    /// members); the copy arrives with the next sync. Returns its id.
    @discardableResult
    public func duplicateList(_ listID: String, title: String? = nil) async throws -> String {
        guard !isOffline else { throw EngineError.offline }
        let id = UUIDv7.generate()
        var params: [String: JSONValue] = ["id": .string(id)]
        if let title { params["title"] = .string(title) }
        try await withNetworkLock { _ = try await transport.request("POST", "/lists/\(listID)/duplicate", .object(params)) }
        try await sync()
        return id
    }

    /// A calendar feed URL of your to-dos with due dates (replaces any old one).
    public func calendarFeedURL() async throws -> URL {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            guard let url = try await transport.request("POST", "/calendar_feed", [:])["url"]?.stringValue.flatMap(URL.init(string:)) else {
                throw EngineError.notFound("calendar feed")
            }
            return url
        }
    }

    /// A secret URL that turns emails into to-dos in your Inbox (replaces any old one).
    public func mailInURL() async throws -> URL {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            guard let url = try await transport.request("POST", "/mail_url", [:])["url"]?.stringValue.flatMap(URL.init(string:)) else {
                throw EngineError.notFound("mail url")
            }
            return url
        }
    }

    public func turnOffCalendarFeed() async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock { _ = try await transport.request("DELETE", "/calendar_feed", [:]) }
    }

    /// Imports a Wunderlist backup (its JSON file) on the server; the lists
    /// arrive with the sync that follows. Returns what was imported.
    public func importWunderlist(_ data: Data) async throws -> (lists: Int, tasks: Int) {
        guard !isOffline else { throw EngineError.offline }
        let backup = try JSONDecoder().decode(JSONValue.self, from: data)
        let reply = try await withNetworkLock { try await transport.request("POST", "/import/wunderlist", backup) }
        try await sync()
        return (reply["lists"]?.intValue ?? 0, reply["tasks"]?.intValue ?? 0)
    }

    /// Imports exports from another app on the server ("todoist", "ticktick",
    /// "things", or "generic" with `lists`); arrives with the next sync.
    public func importFrom(_ source: String, files: [(name: String, content: String)] = [], lists: JSONValue? = nil) async throws -> (lists: Int, tasks: Int) {
        guard !isOffline else { throw EngineError.offline }
        var params: [String: JSONValue] = [:]
        if !files.isEmpty { params["files"] = .array(files.map { ["name": .string($0.name), "content": .string($0.content)] }) }
        if let lists { params["lists"] = lists }
        let body = JSONValue.object(params)
        let reply = try await withNetworkLock { try await transport.request("POST", "/import/\(source)", body) }
        try await sync()
        return (reply["lists"]?.intValue ?? 0, reply["tasks"]?.intValue ?? 0)
    }

    /// Adds one of your agents to a list (it joins right away).
    /// Adds your own agent to a shared folder (so to every list in it); it joins straight away.
    public func inviteAgent(_ agentID: String, toFolder folderID: String, role: String = "editor") async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock {
            let reply = try await transport.request(
                "POST", "/folder_memberships",
                ["id": .string(UUIDv7.generate()), "shared_folder_id": .string(folderID), "agent_id": .string(agentID), "role": .string(role)])
            try applyCommandReply(reply)
        }
    }

    public func inviteAgent(_ agentID: String, toList listID: String, role: String = "editor") async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock {
            let reply = try await transport.request(
                "POST", "/list_memberships",
                ["id": .string(UUIDv7.generate()), "list_id": .string(listID), "agent_id": .string(agentID), "role": .string(role)])
            try applyCommandReply(reply)
        }
    }
}
