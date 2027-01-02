import AppKit
import WxCore

/// Your agents (Settings ▸ Agents): Claude or ChatGPT as members of your lists.
/// Nothing here works an agent's to-dos: a coding agent with `wx`, or a chat with
/// the MCP URL, does (docs/your-claude.md).
@MainActor
final class Agents {
    static var shared: Agents?
    private static var observer: NSObjectProtocol?
    static let didChange = Notification.Name("WxAgentsDidChange")

    let model: AppModel
    /// Every agent you own, from the server (nil until it answers; the unit tests put theirs here).
    var agents: [Agent]?
    private(set) var connections: MCPConnections?

    static func start(_ model: AppModel) {
        let agents = Agents(model: model)
        shared = agents
        Task { await agents.refresh() }
        // `wx` signed in as one, an app connected: the server says so, and the pane shows it.
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: .wxAccountChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = Task { await shared?.refresh() } }
        }
    }

    init(model: AppModel) { self.model = model }

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    /// Reads your agents from the server.
    func refresh() async {
        Deferred.begin()
        defer { Deferred.end() }
        connections = try? await model.engine.mcpConnections()
        if let fetched = try? await model.engine.agents(server: model.account.server) { agents = fetched }
        changed()
    }

    /// What Assign and typing @ offer in a list with no agents (WxCore AgentOffer).
    static func offers(inList listID: String, model: AppModel) -> AgentOffers? {
        try? model.store.agentOffers(inList: listID, me: model.me, mine: shared?.agents)
    }

    /// An offer picked: making an agent opens Settings; one of yours asks first, then joins the list and
    /// does what was asked for (`done`: its name).
    static func pick(_ offer: AgentOffer, inList listID: String, then: AgentOfferAsk.Then, model: AppModel, done: @escaping (String) -> Void = { _ in }) {
        guard let place = offers(inList: listID, model: model)?.place else { return }
        switch offer {
        case .new:
            SettingsWindowController.show(model: model)
            SettingsWindowController.shared?.addAgent(to: place)
        case .add(let id, let name):
            let ask = AgentOfferAsk(agentID: id, name: name, place: place, then: then)
            guard Prompt.confirm(ask.title, message: ask.question, button: String(localized: "Add")) else { return }
            var added = false
            model.perform({ engine in try await engine.addAgent(ask); await MainActor.run { added = true } }, then: { if added { done(name) } })
        }
    }

    func addAgent(_ assistant: Agent.Assistant) async throws -> Agent {
        let made = try await model.engine.createAgent(assistant: assistant).agent
        await model.coordinator.nudge()
        await refresh()
        return made
    }

    func signOut(_ agent: Agent, _ signInID: String) async throws {
        try await model.engine.signOutAgent(agent.id, signIn: signInID)
        await refresh()
    }

    func rename(_ agent: Agent, to name: String) async throws {
        try await model.engine.renameAgent(agent, to: name)
        await model.coordinator.nudge()
        await refresh()
    }

    func setPickup(_ agent: Agent, _ from: Agent.PickupFrom) async throws {
        try await model.engine.setAgentPickup(agent.id, from: from)
        await refresh()
    }

    func setColor(_ agent: Agent, _ color: AgentColor) async throws {
        try await model.engine.setAgentColor(agent.id, color)
        await model.coordinator.nudge()
        await refresh()
    }

    /// Add ▸ An agent: makes one with this name.
    func makeAgent(name: String) async throws -> Agent {
        let made = try await model.engine.createAgent(name: name, assistant: nil).agent
        await model.coordinator.nudge()
        await refresh()
        return made
    }

    func add(_ agent: Agent, to place: AgentPlace) async throws {
        try await model.engine.addAgent(agent.id, to: place.target)
        await model.coordinator.nudge()
        await refresh()
    }

    func takeOff(_ place: AgentPlace) async throws {
        try await model.engine.removeAgent(from: place)
        await model.coordinator.nudge()
        await refresh()
    }

    func remove(_ permission: MCPConnections.Permission, from connectionID: String) async throws {
        try await model.engine.removeMCPPermission(permission, from: connectionID)
        await refresh()
    }

    func disconnect(_ connectionID: String) async throws {
        try await model.engine.disconnectMCP(connectionID)
        await refresh()
    }

    /// Deletes an agent: it leaves every list, and its tokens and connections
    /// stop working. (Its comments stay, by name.)
    func delete(_ agent: Agent) async throws {
        try await model.engine.deleteAgent(agent.id)
        await model.coordinator.nudge()
        await refresh()
    }
}

/// What a menu's "Add Robin…" is for.
struct AgentOfferPick {
    let offer: AgentOffer
    let listID: String
    let taskIDs: [String]
}
