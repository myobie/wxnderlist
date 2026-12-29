import Foundation

/// In a list with no agents, Assign and typing @ in a comment offer one: each of yours, or making
/// one. Picking it asks first (`AgentsDirectory.question(add:to:)`), as it can then see the list.
/// Wx.AgentOffers is the web's; fixtures/agent_offers.json has the cases both pass.
public enum AgentOffer: Equatable, Hashable, Sendable, Identifiable {
    /// One of your agents, not on this list.
    case add(id: String, name: String)
    /// You have none: Settings ▸ Agents' Add Agent, for this list.
    case new

    public var id: String { if case .add(let id, _) = self { id } else { "new" } }
    public var title: String { if case .add(_, let name) = self { "Add \(name)…" } else { "Add an Agent…" } }

    public static func offers(mine: [(id: String, name: String)], listHasAgents: Bool, canAdd: Bool) -> [AgentOffer] {
        guard canAdd, !listHasAgents else { return [] }
        return mine.isEmpty ? [.new] : mine.map { .add(id: $0.id, name: $0.name) }
    }

    /// The ones "@`query`" could mean.
    public static func typed(_ query: String, _ offers: [AgentOffer]) -> [AgentOffer] {
        offers.filter { offer in
            switch offer {
            case .add(_, let name): !Mention.offers(query, names: [name]).isEmpty
            case .new: "agent".hasPrefix(query.lowercased())
            }
        }
    }
}

/// The offers in a list, and where the agent would be added: the list, or the shared folder it's in.
public struct AgentOffers: Equatable, Sendable {
    public let place: AgentPlace
    public let offers: [AgentOffer]

    public func typed(_ query: String) -> [AgentOffer] { AgentOffer.typed(query, offers) }
}

/// "Add Robin to “Garden”?", and what follows once it's there.
public struct AgentOfferAsk: Equatable, Sendable, Identifiable {
    public enum Then: Equatable, Sendable {
        /// The to-dos are assigned to it.
        case assign([String])
        /// The comment being written gets its name, where the "@…" was typed.
        case mention(Mention.Typing)
    }
    public let agentID: String, name: String
    public let place: AgentPlace
    public let then: Then

    public init(agentID: String, name: String, place: AgentPlace, then: Then) {
        self.agentID = agentID; self.name = name; self.place = place; self.then = then
    }

    public var id: String { agentID + place.id }
    public var title: String { "Add \(name)?" }
    public var question: String { AgentsDirectory.question(add: name, to: place) }
}

extension Mention {
    /// The text with `name` mentioned where "@…" was being typed, or at its end if that's gone meanwhile.
    public static func write(_ name: String, in text: String, at typing: Typing) -> (text: String, caret: Int) {
        let typed = "@" + typing.query
        if String(text.dropFirst(typing.start).prefix(typed.count)) == typed { return complete(text, typing, name: name) }
        let end = text + (text.last.map { $0.isWhitespace } ?? true ? "" : " ")
        return complete(end + "@", Typing(start: end.count, query: ""), name: name)
    }
}

extension Store {
    /// What to offer in this list; nil: nothing (it has an agent, or you can't add one). `mine`: your
    /// agents (nil: not known yet).
    public func agentOffers(inList listID: String, me: String, mine: [Agent]?) throws -> AgentOffers? {
        guard let mine, let list = try fetch(ListRecord.self, id: listID), !list.isInbox else { return nil }
        let target: InviteTarget = list.sharedFolderID.map { .folder($0) } ?? .list(listID)
        let has = try people(inList: listID).contains { try fetch(UserRecord.self, id: $0)?.isAgent == true }
        // "" is nobody: every place you can add someone to.
        let place = try placesToAdd(agent: "", me: me).first { $0.target == target }
        let offers = AgentOffer.offers(mine: mine.map { ($0.id, $0.name) }, listHasAgents: has, canAdd: place != nil)
        guard let place, !offers.isEmpty else { return nil }
        return AgentOffers(place: place, offers: offers)
    }
}

extension SyncEngine {
    /// The answer was Add: it joins, then what was asked for is done.
    public func addAgent(_ ask: AgentOfferAsk) async throws {
        try await addAgent(ask.agentID, to: ask.place.target)
        if case .assign(let tasks) = ask.then { for id in tasks { try updateTask(id) { $0.assigneeID = ask.agentID } } }
    }
}
