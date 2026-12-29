import Foundation

/// Settings ▸ Agents while it's open, on the Mac and the iPhone (the web keeps
/// the same in its LiveView): which tab each agent is on, the token shown once,
/// whether Delete is asking, and what failed. No alerts: a new token stays in
/// that agent's section, with a Copy button, until Settings closes (then this
/// is thrown away: it can't be shown again); "delete it?" is a pair of buttons
/// in place; an error is words under the control that failed. The pane draws
/// from this and the agents.
public struct AgentsPaneSession: Equatable, Sendable {
    /// The controls that can fail, each with its own line for the error.
    public enum Control: String, Sendable, CaseIterable { case add, name, pickup, color, signIn, token, delete, folder, app }

    /// An inline confirmation.
    /// (`signIn`: revoking or disconnecting one of an agent's sign-in methods, by its id.)
    public enum Confirm: Equatable, Sendable { case delete, disconnect, signIn(String), addTo(AgentPlace), takeOff(AgentPlace) }

    /// What's shown for an agent because of something you did here.
    public struct Shown: Equatable, Sendable {
        public var token: String?
        /// What was just copied ("Copied the prompt."): its button says Copied for a moment.
        public var copied: String?
    }

    /// The tab chosen for an agent; until then it's `Agent.firstTab`.
    public private(set) var tabs: [String: Agent.Tab] = [:]
    public private(set) var shown: [String: Shown] = [:]
    public private(set) var confirming: [String: Confirm] = [:]
    /// Errors by agent id ("" for adding one), then control.
    public private(set) var errors: [String: [Control: String]] = [:]

    /// What's chosen in the list down the left (nil: `AgentsDirectory.showing` picks), and the app Connect App's steps are for.
    public private(set) var chosen: AgentsItem?
    public private(set) var connecting = ConnectAssistant.claude
    /// An agent's disclosures: It can't sign in? (closed until opened).
    public enum Disclosure: String, Sendable, CaseIterable { case cantSignIn }
    public private(set) var disclosed: [String: Set<Disclosure>] = [:]

    public init() {}

    /// New Agent… in a list's or folder's Share sheet: once it's made, its page asks to add it there.
    public private(set) var addingTo: AgentPlace?

    public mutating func add(to place: AgentPlace) {
        choose(.add)
        addingTo = place
    }

    public mutating func choose(_ item: AgentsItem) {
        chosen = item
        addingTo = nil
        if item != .add { errors[""]?[.add] = nil }
    }

    /// Connect App, with the steps for this one.
    public mutating func connect(_ assistant: ConnectAssistant) { chosen = .connect; connecting = assistant }

    public func isOpen(_ disclosure: Disclosure, _ agentID: String) -> Bool { disclosed[agentID]?.contains(disclosure) == true }

    /// Opens or closes it, whatever it was: the same however many times it's called. An agent with
    /// nothing open keeps no entry.
    public mutating func set(_ disclosure: Disclosure, _ agentID: String, open: Bool) {
        if open { disclosed[agentID, default: []].insert(disclosure); return }
        disclosed[agentID]?.remove(disclosure)
        if disclosed[agentID]?.isEmpty == true { disclosed[agentID] = nil }
    }

    public mutating func toggle(_ disclosure: Disclosure, _ agentID: String) { set(disclosure, agentID, open: !isOpen(disclosure, agentID)) }

    /// A new agent from Add: its page.
    public mutating func made(_ agentID: String) {
        chosen = .agent(agentID)
        errors[""]?[.add] = nil
        if let addingTo { confirming[agentID] = .addTo(addingTo) }
        addingTo = nil
    }

    public func shown(_ agentID: String) -> Shown { shown[agentID] ?? Shown() }
    public func confirming(_ agentID: String) -> Confirm? { confirming[agentID] }
    public func error(_ control: Control, _ agentID: String = "") -> String? { errors[agentID]?[control] }

    public func tab(_ agent: Agent) -> Agent.Tab { tabs[agent.id] ?? agent.firstTab }

    public mutating func choose(_ tab: Agent.Tab, _ agentID: String) {
        tabs[agentID] = tab
        shown[agentID]?.copied = nil
    }

    public mutating func ask(_ confirm: Confirm, _ agentID: String) {
        confirming[agentID] = confirm
        errors[agentID]?[.delete] = nil
    }

    public mutating func cancel(_ agentID: String) { confirming[agentID] = nil }

    public mutating func madeToken(_ token: String, _ agentID: String) {
        shown[agentID, default: Shown()].token = token
        errors[agentID]?[.token] = nil
        disclosed[agentID, default: []].insert(.cantSignIn)
    }

    /// Something that needs nothing made (a prompt, the MCP URL) was copied.
    public mutating func copied(_ what: String, _ agentID: String) {
        shown[agentID, default: Shown()].copied = what
    }

    /// A moment later the button says Copy again.
    public mutating func forgetCopied(_ agentID: String) { shown[agentID]?.copied = nil }

    public mutating func failed(_ control: Control, _ message: String, _ agentID: String = "") {
        if control == .delete { confirming[agentID] = nil }
        errors[agentID, default: [:]][control] = message
    }

    public mutating func succeeded(_ control: Control, _ agentID: String = "") { errors[agentID]?[control] = nil }

    /// The agent is gone: nothing of it stays.
    public mutating func removed(_ agentID: String) {
        tabs[agentID] = nil
        shown[agentID] = nil
        confirming[agentID] = nil
        errors[agentID] = nil
        disclosed[agentID] = nil
        if chosen == .agent(agentID) { chosen = nil }
    }
}

/// Settings ▸ Agents' one page, the same on web, Mac and iPhone: down the left "Apps acting as you"
/// (signed in as you) and Connect App, then "Agents" (yours) and Add Agent; on the right the one chosen.
public enum AgentsItem: Hashable, Sendable {
    case app(String), connect, agent(String), add
}

public struct AgentsDirectory: Sendable, Equatable {
    public static let connectedApps = "Apps acting as you"
    public static let connectedAppsNote = "They act as you, with access to your whole account."
    public static let connect = "Connect App"
    public static let agentsTitle = "Agents"
    public static let agentsNote = "Agents work on to-dos you assign to them."
    public static let add = "Add Agent"

    /// Apps signed in as you (Claude, ChatGPT…).
    public let apps: [MCPConnections.App]
    public let agents: [Agent]
    /// What's signed in as an agent (OAuth connections and old secret links), on that agent's page.
    let asAgents: [MCPConnections.App]

    public init(agents: [Agent]?, connections: MCPConnections?) {
        self.agents = agents ?? []
        let all = connections?.apps ?? []
        apps = all.filter { $0.mode == .self }
        asAgents = all.filter { $0.mode != .self }
    }

    public func connections(signedInAs agentID: String) -> [MCPConnections.App] { asAgents.filter { $0.actorID == agentID } }

    public func agent(_ id: String) -> Agent? { agents.first { $0.id == id } }
    public func app(_ id: String) -> MCPConnections.App? { apps.first { $0.id == id } }

    /// What's shown: the one chosen while it's there; otherwise the first agent, else the first app, else Add.
    public func showing(_ chosen: AgentsItem?) -> AgentsItem {
        switch chosen {
        case .app(let id) where app(id) != nil: return .app(id)
        case .agent(let id) where agent(id) != nil: return .agent(id)
        case .add: return .add
        case .connect: return .connect
        default:
            if let a = agents.first { return .agent(a.id) }
            if let c = apps.first { return .app(c.id) }
            return .add
        }
    }

    /// "Folder · Work", "List · Trip", "2 more you can't open".
    public static func lines(_ agent: Agent) -> [String] {
        let places = (agent.worksIn ?? []).map { ($0.kind == .folder ? "Folder · " : "List · ") + $0.title }
        return places + (agent.worksInHidden > 0 ? ["\(agent.worksInHidden) more you can't open"] : [])
    }

    private static func date(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        return (try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(iso, strategy: .iso8601))
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated).day())
    }

    /// "Used today", "Last used Dec 13", "Not used yet".
    public static func used(_ iso: String?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(iso) else { return "Not used yet" }
        return calendar.isDate(date, inSameDayAs: now) ? "Used today" : "Last used " + day(date, calendar)
    }

    /// An app's line in the list: what it may do.
    public static func access(_ app: MCPConnections.App) -> String { app.canWrite ? "Read and write" : "Read only" }

    /// Under an app's name on its page: "Connected app · Added Dec 15".
    public static func line(_ app: MCPConnections.App, calendar: Calendar = .current) -> String {
        ["Connected app", date(app.createdAt).map { "Added " + day($0, calendar) }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Under the Access pop-up. Writing comes back only by connecting again (the app asks for it).
    public static func accessNote(_ app: MCPConnections.App) -> String {
        app.canWrite ? "\(app.name) can view and change to-dos on your behalf. Choose Read only to prevent changes."
            : "\(app.name) can view to-dos on your behalf. To let it change them, connect it again from the app."
    }

    /// Whether something is signed in as the agent: `wx`, a token that's been used, or an app.
    public func isConnected(_ agent: Agent) -> Bool { !agent.signIns.isEmpty || !connections(signedInAs: agent.id).isEmpty }

    /// When an agent was last used, through whichever of its sign-in methods.
    public func used(_ agent: Agent, now: Date = Date(), calendar: Calendar = .current) -> String {
        let last = (agent.signIns.map(\.lastUsedAt) + connections(signedInAs: agent.id).compactMap(\.lastUsedAt)).max { (Self.date($0) ?? .distantPast) < (Self.date($1) ?? .distantPast) }
        return Self.used(last, now: now, calendar: calendar)
    }

    /// An app's logo where we have it; otherwise its tile has AppLogo.other.
    public static func logo(app name: String) -> AppLogo? {
        if name.localizedCaseInsensitiveContains("claude") { return .claude }
        if name.localizedCaseInsensitiveContains("chatgpt") { return .chatGPT }
        return nil
    }

    /// The question before it's added somewhere, and before it's taken off.
    public static func question(add name: String, to place: AgentPlace) -> String {
        place.isFolder ? "Add \(name) to “\(place.title)”? It can see and edit every list in this folder."
            : "Add \(name) to “\(place.title)”? It can see and edit everything in this list."
    }
    public static func question(takeOff name: String, _ place: AgentPlace) -> String {
        "Remove \(name) from “\(place.title)”? It can't see it any more."
    }
}

/// A connected app's logo: a one-colour image in the apps' asset catalogs, on a tile or before words.
public enum AppLogo: Sendable {
    case claude, chatGPT

    /// The symbol on the tile of an app whose logo we don't have.
    public static let other = "cube"

    public var asset: String {
        switch self {
        case .claude: "ClaudeSpark"
        case .chatGPT: "OpenAIBlossom"
        }
    }

    /// How wide to draw the image for its mark to be this wide: OpenAI's has empty space around it.
    public func width(mark: Double) -> Double {
        switch self {
        case .claude: mark
        case .chatGPT: mark * 716 / 354
        }
    }
}

/// Connect App: the steps for an app that acts as you (fixtures/connect-app.json, the same on the web).
public enum ConnectAssistant: String, Sendable, CaseIterable {
    case claude, chatgpt, other

    public static let title = "Connect an app"
    public static let note = "A connected app acts as you, with access to your whole account."

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .other: "Other"
        }
    }

    public var logo: AppLogo? { AgentsDirectory.logo(app: name) }

    /// The app's own page where a connector is added.
    public var open: (title: String, url: String)? {
        switch self {
        case .claude: ("Open Claude Connectors", "https://claude.ai/plugins")
        case .chatgpt: ("Open ChatGPT Plugins", "https://chatgpt.com/plugins")
        case .other: nil
        }
    }

    /// Copy the address (it and Copy are drawn under the first), add it (`open` under the second), allow it.
    public var steps: [(title: String, text: String?)] {
        let how = switch self {
        case .claude: "Add a custom connector and paste the address."
        case .chatgpt: "Add a custom MCP server and paste the address."
        case .other: "Add a remote MCP server and paste the address."
        }
        return [("Copy the connector address", nil),
                ("Add Wxnderlist in \(self == .other ? "your app" : name)", how),
                ("Choose “As me”", "Sign in to Wxnderlist and approve access. \(self == .other ? "Your app" : name) will appear under Apps acting as you.")]
    }
}

/// The words around an agent's setup.
public enum AgentSetup {
    /// The two things a new agent needs.
    public static func title(_ name: String) -> String { "Set up \(name)" }
    public static let note = "Copy this prompt and paste it into your coding agent (Claude Code, Codex, or any agent that can run commands). It sets itself up and asks you to allow it in your browser."
    /// Under a new agent's name, before it's made.
    public static let next = "Next you get a prompt that sets it up, and choose the lists it works on."
    public static let copy = "Copy Setup Prompt"
    /// Under the prompt, until it has signed in and then from then on.
    public static func waiting(_ name: String) -> String { "Waiting for \(name) to connect…" }
    public static let connected = "Connected"
    public static let places = "Lists and folders"
    /// Under its lists and folders.
    public static let placesNote = "It sees only the lists and folders you add it to. Then assign it a to-do, or mention it in a comment."
    public static let nowhere = "Not on any lists yet. Add it to one so it has something to work on."
    public static let addPlace = "Add to a List or Folder"
    public static let nothingToAdd = "It's on every list you can add it to"
    public static let cantSignIn = "It can't sign in?"
    public static let cantSignInNote = "A token for scripts, or for an agent that can't open a browser. Anyone with it can act as the agent in its lists."
}
