import Foundation
import Testing
@testable import WxCore

struct AgentOfferTests {
    struct Spec: Decodable {
        struct Case: Decodable { let name: String, mine: [String], list_has_agents: Bool, can_add: Bool, typed: String?, offers: [String] }
        let cases: [Case]
    }

    @Test func whatIsOfferedInAListWithNoAgents() throws {
        for c in try Fixtures.load("agent_offers.json", as: Spec.self).cases {
            let all = AgentOffer.offers(mine: c.mine.map { ($0, $0) }, listHasAgents: c.list_has_agents, canAdd: c.can_add)
            #expect((c.typed.map { AgentOffer.typed($0, all) } ?? all).map(\.title) == c.offers, "\(c.name)")
        }
    }

    @Test func theNameGoesWhereTheAtWasTyped() throws {
        let typing = try #require(Mention.typing("Ask @ro today", caret: 7))
        #expect(Mention.write("Robin", in: "Ask @ro today", at: typing).text == "Ask @Robin today")
        #expect(Mention.write("Robin", in: "Never mind", at: typing).text == "Never mind @Robin ")
        #expect(Mention.write("Robin", in: "", at: typing).text == "@Robin ")
    }

    /// Where it would be added: the list, or the shared folder it's in. Nothing in the Inbox, where you only
    /// look, or once an agent is on it (anyone's).
    @Test func whereTheAgentWouldGo() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            func list(_ id: String, folder: String? = nil, inbox: Bool = false, role: String = "owner") throws {
                try db.execute(sql: "INSERT INTO lists (id, revision, title, is_inbox, shared_folder_id, position) VALUES (?, 1, ?, ?, ?, 'a0')", arguments: [id, id, inbox, folder])
                try db.execute(sql: "INSERT INTO list_memberships (id, revision, list_id, user_id, role, can_invite, status, sidebar_position) VALUES (?, 1, ?, 'me', ?, 0, 'accepted', 'a0')", arguments: ["m-" + id, id, role])
            }
            try db.execute(sql: "INSERT INTO users (id, revision, name, email, kind) VALUES ('me', 1, 'Ann', 'ann@example.com', 'person'), ('bens', 1, 'Bot', '', 'agent')")
            try db.execute(sql: "INSERT INTO shared_folders (id, revision, title) VALUES ('work', 1, 'Work')")
            try db.execute(sql: "INSERT INTO folder_memberships (id, revision, shared_folder_id, user_id, role, can_invite, status, sidebar_position) VALUES ('f1', 1, 'work', 'me', 'editor', 0, 'accepted', 'a0')")
            try list("garden"); try list("inbox", inbox: true); try list("looking", role: "viewer"); try list("plans", folder: "work")
        }
        let robin = try Agent(["id": "robin", "revision": 1, "name": "Robin", "kind": "agent", "email": ""])
        #expect(try store.agentOffers(inList: "garden", me: "me", mine: [robin]) == AgentOffers(place: AgentPlace(target: .list("garden"), title: "garden"), offers: [.add(id: "robin", name: "Robin")]))
        #expect(try store.agentOffers(inList: "garden", me: "me", mine: [])?.offers == [.new])
        #expect(try store.agentOffers(inList: "garden", me: "me", mine: nil) == nil)
        #expect(try store.agentOffers(inList: "plans", me: "me", mine: [robin])?.place == AgentPlace(target: .folder("work"), title: "Work"))
        #expect(try store.agentOffers(inList: "inbox", me: "me", mine: [robin]) == nil)
        #expect(try store.agentOffers(inList: "looking", me: "me", mine: [robin]) == nil)
        try store.write { db in
            try db.execute(sql: "INSERT INTO list_memberships (id, revision, list_id, user_id, role, can_invite, status, sidebar_position) VALUES ('b', 1, 'garden', 'bens', 'editor', 0, 'accepted', 'a0')")
        }
        #expect(try store.agentOffers(inList: "garden", me: "me", mine: [robin]) == nil)
    }
}
