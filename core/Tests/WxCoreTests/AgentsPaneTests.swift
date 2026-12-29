import Foundation
import Testing
@testable import WxCore

/// Settings ▸ Agents' session: shown once, kept until Settings closes, confirmations and errors inline.
@Suite struct AgentsPaneTests {
    @Test func connectionsOfferOnlyGrantedPermissionsAndIdentifyLegacyLinks() throws {
        let result = MCPConnections(["url": "https://wx.example/mcp", "connections": [
            ["id": "id-abc123", "name": "Claude", "mode": "self",
             "scopes": ["wx:read", "wx:share", "offline_access"], "created_at": "2026-12-10T09:10:00Z"],
            ["id": "id-def456", "name": "Claude", "mode": "agent", "actor": "Bot", "scopes": ["wx:read", "wx:write"]],
            ["id": "old-legacy", "name": "Legacy link", "mode": "legacy", "actor": "Bot", "scopes": []]
        ]])
        try #require(result.apps.count == 3)
        #expect(result.apps[0].removable == [.sharing])
        #expect(result.apps[0].label == "Claude · As me · abc123")
        #expect(result.apps[0].details.contains("Connected 2026-12-10 09:10 UTC"))
        #expect(result.apps[1].removable == [.write])
        #expect(result.apps[1].label.contains("Agent · Bot"))
        #expect(result.apps[2].legacy && result.apps[2].removable.isEmpty)
    }

    func agent(_ id: String = "a1", assistant: String? = "claude", prompt: String = "") throws -> Agent {
        try Agent(["id": .string(id), "revision": 1, "name": "Claude", "email": "a@agents.invalid", "kind": "agent",
                   "assistant": assistant.map(JSONValue.string) ?? .null, "prompts": ["watch": .string(prompt)],
                   "sign_ins": [["id": "t1", "name": "wx on Ann's Mac", "last_used_at": "2026-12-13T10:00:00.000000Z"]]])
    }

    @Test func anAgentOpensOnWxAndChatGPTsOnMCPUntilYouChoose() throws {
        var s = AgentsPaneSession()
        let (claude, chatgpt, mine) = (try agent("a1"), try agent("a2", assistant: "chatgpt"), try agent("a3", assistant: nil))
        #expect(s.tab(claude) == .wx && s.tab(chatgpt) == .mcp && s.tab(mine) == .wx)
        s.choose(.mcp, "a1")
        #expect(s.tab(claude) == .mcp && s.tab(mine) == .wx)
        s.choose(.wx, "a2")
        #expect(s.tab(chatgpt) == .wx)
        s.removed("a1")
        #expect(s.tab(claude) == .wx)
    }

    @Test func theCopiedPromptSignsInWithoutATokenOrIsntOffered() throws {
        #expect(try agent(prompt: "wx login -p claude --agent a1 --server https://x").codePrompt != nil)
        // An older server's has a token's placeholder in it: no use to anyone.
        #expect(try agent(prompt: "wx login -p claude --server SERVER --token TOKEN").codePrompt == nil)
    }

    @Test func whereItsSignedIn() throws {
        let signIn = try #require(try agent().signIns.first)
        #expect(signIn.id == "t1" && signIn.line.hasPrefix("wx on Ann's Mac · last used ") && signIn.line.contains("13"))
    }

    @Test func whatsShownOnceStaysPerAgentUntilTheSessionEnds() {
        var s = AgentsPaneSession()
        s.madeToken("TOKEN1", "a1")
        s.madeToken("TOKEN2", "a2")
        s.choose(.mcp, "a1")
        #expect(s.shown("a1").token == "TOKEN1" && s.shown("a2").token == "TOKEN2")
        // Closing Settings: a new session, nothing shown.
        s = AgentsPaneSession()
        #expect(s.shown("a1") == .init() && s.shown("a2") == .init())
    }

    @Test func errorsSitUnderTheControlThatFailedAndGoWhenItWorks() {
        var s = AgentsPaneSession()
        s.failed(.add, "You have too many agents (at most 10).")
        #expect(s.error(.add) == "You have too many agents (at most 10)." && s.error(.token, "a1") == nil)
        s.failed(.token, "Couldn't make a token.", "a1")
        s.madeToken("T", "a1")
        #expect(s.error(.token, "a1") == nil)
        s.ask(.delete, "a1")
        #expect(s.confirming("a1") == .delete && s.confirming("a2") == nil)
        s.failed(.delete, "Needs a connection to the server.", "a1")
        #expect(s.confirming("a1") == nil && s.error(.delete, "a1") != nil)
        s.ask(.delete, "a1")
        #expect(s.error(.delete, "a1") == nil)
    }

    @Test func copyingSaysSoUntilYouChangeTabsAndARemovedAgentLeavesNothing() {
        var s = AgentsPaneSession()
        s.copied("Copied the prompt.", "a1")
        #expect(s.shown("a1").copied == "Copied the prompt.")
        s.choose(.mcp, "a1")
        #expect(s.shown("a1").copied == nil)
        s.ask(.delete, "a1")
        s.failed(.name, "No.", "a1")
        s.removed("a1")
        #expect(s.shown("a1") == .init() && s.confirming("a1") == nil && s.error(.name, "a1") == nil)
    }

    // Settings ▸ Agents' one page: Apps acting as you, then Agents; the same on every client.

    func connections() -> MCPConnections {
        MCPConnections(["url": "https://wx.example/mcp", "connections": [
            ["id": "c-me", "name": "Claude on my laptop", "mode": "self", "actor_id": "ann", "scopes": ["wx:read", "wx:write"],
             "created_at": "2026-12-10T09:10:00Z", "last_used_at": "2026-12-13T10:00:00.000000Z"],
            ["id": "c-bot", "name": "ChatGPT", "mode": "agent", "actor": "Claude", "actor_id": "a1", "scopes": ["wx:read"]],
            ["id": "c-old", "name": "Legacy link", "mode": "legacy", "actor": "Claude", "actor_id": "a1", "scopes": []],
        ]])
    }

    @Test func appsActingAsYouAreOneGroupAndWhatsSignedInAsAnAgentIsOnItsPage() throws {
        let d = AgentsDirectory(agents: [try agent("a1")], connections: connections())
        #expect(d.apps.map(\.id) == ["c-me"])
        #expect(d.apps[0].name == "Claude on my laptop" && d.apps[0].canWrite && !d.apps[0].canShare)
        // In the Mac's own region's format ("Dec 10, 2026" in the US, "10. Dez. 2026" in Germany).
        let connected = Date(timeIntervalSince1970: 1_796_893_800).formatted(.dateTime.month(.abbreviated).day().year())
        let used = Date(timeIntervalSince1970: 1_797_156_000).formatted(.dateTime.month(.abbreviated).day())
        #expect(d.apps[0].dates == "Connected \(connected) · last used \(used)")
        #expect(d.connections(signedInAs: "a1").map(\.id) == ["c-bot", "c-old"])
        #expect(d.connections(signedInAs: "nobody").isEmpty)
    }

    @Test func withNothingChosenItShowsTheFirstAgentElseTheFirstAppElseAdd() throws {
        let both = AgentsDirectory(agents: [try agent("a1"), try agent("a2")], connections: connections())
        #expect(both.showing(nil) == .agent("a1"))
        #expect(both.showing(.app("c-me")) == .app("c-me") && both.showing(.agent("a2")) == .agent("a2") && both.showing(.add) == .add && both.showing(.connect) == .connect)
        // Something chosen that's gone (deleted elsewhere): back to the first.
        #expect(both.showing(.agent("gone")) == .agent("a1") && both.showing(.app("c-bot")) == .agent("a1"))
        let appsOnly = AgentsDirectory(agents: [], connections: connections())
        #expect(appsOnly.showing(nil) == .app("c-me"))
        let nothing = AgentsDirectory(agents: nil, connections: nil)
        #expect(nothing.showing(nil) == .add && nothing.apps.isEmpty && nothing.agents.isEmpty)
    }

    @Test func whereAnAgentWorks() throws {
        let a = try Agent(["id": "a1", "revision": 1, "name": "Claude", "email": "a@agents.invalid", "kind": "agent",
                           "works_in": [["kind": "folder", "id": "f1", "title": "Work"], ["kind": "list", "title": "Trip"]],
                           "works_in_hidden": 2])
        #expect(AgentsDirectory.lines(a) == ["Folder · Work", "List · Trip", "2 more you can't open"])
        // From an older server: nothing said, not "nowhere".
        #expect(try agent().worksIn == nil && AgentsDirectory.lines(try agent()).isEmpty)
    }

    /// New Agent… in a list's Share sheet: once made, its page asks to add it there. Choosing something else first forgets it.
    @Test func aNewAgentFromAShareSheetIsAskedAboutThatList() {
        let trip = AgentPlace(target: .list("l"), title: "Trip")
        var s = AgentsPaneSession()
        s.add(to: trip)
        #expect(s.chosen == .add)
        s.made("a1")
        #expect(s.chosen == .agent("a1") && s.confirming("a1") == .addTo(trip) && s.addingTo == nil)
        s.made("a2")
        #expect(s.confirming("a2") == nil)
        s.add(to: trip)
        s.choose(.connect)
        s.made("a3")
        #expect(s.confirming("a3") == nil)
    }

    /// The words on an agent's page are the web's too (fixtures/agent-page.json).
    @Test func anAgentsPageSaysTheSameEverywhere() throws {
        let w = try Fixtures.load("agent-page.json", as: [String: String].self)
        let list = AgentPlace(target: .list("l"), title: "Trip"), folder = AgentPlace(target: .folder("f"), title: "Work")
        #expect(w == ["title": AgentSetup.title("Claude"), "note": AgentSetup.note, "copy": AgentSetup.copy, "places": AgentSetup.places,
                      "places_note": AgentSetup.placesNote, "nowhere": AgentSetup.nowhere, "add_place": AgentSetup.addPlace, "nothing_to_add": AgentSetup.nothingToAdd,
                      "add_to_list": AgentsDirectory.question(add: "Claude", to: list), "add_to_folder": AgentsDirectory.question(add: "Claude", to: folder),
                      "take_off": AgentsDirectory.question(takeOff: "Claude", list), "next": AgentSetup.next,
                      "waiting": AgentSetup.waiting("Claude"), "connected": AgentSetup.connected])
    }

    /// Its shared folders, then its lists, by name; and where it could be added. A shared folder's lists are the
    /// folder's, the Inbox is only yours, and where you can only look you can't add it.
    @Test func theListsAndFoldersItsOnAndCouldBeOn() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            func list(_ id: String, _ title: String, folder: String? = nil, inbox: Bool = false, role: String = "owner", agent: String? = nil) throws {
                try db.execute(sql: "INSERT INTO lists (id, revision, title, is_inbox, shared_folder_id, position) VALUES (?, 1, ?, ?, ?, 'a0')", arguments: [id, title, inbox, folder])
                try db.execute(sql: "INSERT INTO list_memberships (id, revision, list_id, user_id, role, can_invite, status, sidebar_position) VALUES (?, 1, ?, 'me', ?, 0, 'accepted', 'a0')", arguments: ["m-" + id, id, role])
                if let agent { try db.execute(sql: "INSERT INTO list_memberships (id, revision, list_id, user_id, role, can_invite, status, sidebar_position) VALUES (?, 1, ?, 'bot', ?, 0, 'accepted', 'a0')", arguments: ["a-" + id, id, agent]) }
            }
            try db.execute(sql: "INSERT INTO shared_folders (id, revision, title) VALUES ('work', 1, '💪 Work'), ('club', 1, 'Club')")
            try db.execute(sql: "INSERT INTO folder_memberships (id, revision, shared_folder_id, user_id, role, can_invite, status, sidebar_position) VALUES ('fm1', 1, 'work', 'me', 'owner', 1, 'accepted', 'a0'), ('fm2', 1, 'club', 'me', 'editor', 0, 'accepted', 'a0'), ('fa1', 1, 'work', 'bot', 'editor', 0, 'accepted', 'a0')")
            try list("inbox", "Inbox", inbox: true)
            try list("plans", "Plans", folder: "work", agent: "editor")
            try list("trip", "✈️ Trip", agent: "editor")
            try list("home", "Home")
            try list("sams", "Ann's gifts", role: "editor", agent: "editor")
            try list("look", "Only looking", role: "viewer")
        }
        let on = try store.places(ofAgent: "bot", me: "me")
        #expect(on.map(\.title) == ["💪 Work", "Ann's gifts", "✈️ Trip"])
        #expect(on.map(\.membershipID) == ["fa1", "a-sams", "a-trip"])
        #expect(on[0].isFolder && on[0].name == "Work" && on[2].emoji == "✈️")
        #expect(try store.placesToAdd(agent: "bot", me: "me").map(\.title) == ["Club", "Home"])
        #expect(AgentsDirectory.question(add: "Claude", to: on[0]).contains("every list in this folder"))
    }

    @Test func connectAppSaysTheSameEverywhere() throws {
        let spec = try Fixtures.load("connect-app.json", as: JSONValue.self)
        #expect(spec["title"]?.stringValue == ConnectAssistant.title && spec["note"]?.stringValue == ConnectAssistant.note)
        let apps = spec["apps"]?.arrayValue ?? []
        #expect(apps.compactMap { $0["id"]?.stringValue } == ConnectAssistant.allCases.map(\.rawValue))
        for (app, assistant) in zip(apps, ConnectAssistant.allCases) {
            #expect(app["name"]?.stringValue == assistant.name)
            #expect(app["open"]?["title"]?.stringValue == assistant.open?.title && app["open"]?["url"]?.stringValue == assistant.open?.url)
            let steps = app["steps"]?.arrayValue?.compactMap(\.arrayValue) ?? []
            #expect(steps.map { $0[0].stringValue } == assistant.steps.map(\.title))
            #expect(steps.map { $0[1].stringValue } == assistant.steps.map(\.text))
        }
    }

    @Test func whatAnAppMayDoAndWhenThingsWereUsed() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try Date("2026-12-13T18:00:00Z", strategy: .iso8601)
        func day(_ iso: String) throws -> String { try Date(iso, strategy: .iso8601).formatted(Date.FormatStyle(timeZone: utc.timeZone).month(.abbreviated).day()) }
        #expect(AgentsDirectory.used("2026-12-13T10:00:00Z", now: now, calendar: utc) == "Used today")
        #expect(AgentsDirectory.used("2026-12-10T10:00:00Z", now: now, calendar: utc) == "Last used \(try day("2026-12-10T10:00:00Z"))")
        #expect(AgentsDirectory.used(nil) == "Not used yet")

        let d = AgentsDirectory(agents: [], connections: connections())
        #expect(AgentsDirectory.access(d.apps[0]) == "Read and write")
        #expect(AgentsDirectory.line(d.apps[0], calendar: utc) == "Connected app · Added \(try day("2026-12-10T09:10:00Z"))")
        #expect(AgentsDirectory.accessNote(d.apps[0]).contains("Choose Read only to prevent changes."))
        let readOnly = d.connections(signedInAs: "a1")[0]
        #expect(AgentsDirectory.access(readOnly) == "Read only" && AgentsDirectory.accessNote(readOnly).contains("connect it again"))
        #expect(AgentsDirectory.logo(app: "Claude on my laptop") == .claude && AgentsDirectory.logo(app: "ChatGPT") == .chatGPT && AgentsDirectory.logo(app: "Zed") == nil)

        // An agent was used when its latest sign-in method was.
        var a = try agent("a1")
        a.signIns = []
        #expect(d.used(a) == "Not used yet")
        a.signIns = [.init(id: "s1", name: "Token", lastUsedAt: "2026-12-10T10:00:00.000Z"), .init(id: "s2", name: "wx", lastUsedAt: "2026-12-13T10:00:00.000Z")]
        #expect(d.used(a, now: now, calendar: utc) == "Used today")
    }

    @Test func connectingAnAppAndMakingAnAgentOpensItsSetupPrompt() {
        var s = AgentsPaneSession()
        #expect(s.chosen == nil && s.connecting == .claude)
        s.connect(.chatgpt)
        #expect(s.chosen == .connect && s.connecting == .chatgpt)
        s.choose(.add)
        s.failed(.add, "Give the agent a name.")
        s.made("a9")
        #expect(s.chosen == .agent("a9") && s.error(.add) == nil)
        #expect(!s.isOpen(.cantSignIn, "a9"))
        // Leaving Add forgets what failed there.
        s.choose(.add); s.failed(.add, "No."); s.choose(.app("c1"))
        #expect(s.error(.add) == nil)
    }

    @Test func revokingASignInMethodAsksForThatOne() {
        var s = AgentsPaneSession()
        s.ask(.signIn("s1"), "a1")
        #expect(s.confirming("a1") == .signIn("s1"))
        s.cancel("a1")
        #expect(s.confirming("a1") == nil)
    }

    @Test func disclosuresOpenAndCloseAndANewTokenOpensItsOwn() {
        var s = AgentsPaneSession()
        s.toggle(.cantSignIn, "a1")
        #expect(s.isOpen(.cantSignIn, "a1") && !s.isOpen(.cantSignIn, "a2"))
        s.toggle(.cantSignIn, "a1")
        #expect(!s.isOpen(.cantSignIn, "a1"))
        s.madeToken("T", "a1")
        #expect(s.isOpen(.cantSignIn, "a1"))
        s.choose(.agent("a1"))
        s.removed("a1")
        #expect(!s.isOpen(.cantSignIn, "a1") && s.chosen == nil)
    }

    @Test func setOpensOrClosesWhateverItWas() {
        var s = AgentsPaneSession()
        s.set(.cantSignIn, "a1", open: true)
        s.set(.cantSignIn, "a1", open: true)
        #expect(s.isOpen(.cantSignIn, "a1") && !s.isOpen(.cantSignIn, "a2"))
        s.set(.cantSignIn, "a1", open: false)
        s.set(.cantSignIn, "a1", open: false)
        #expect(!s.isOpen(.cantSignIn, "a1"))
        // Closing what was never opened leaves nothing behind.
        s.set(.cantSignIn, "a2", open: false)
        #expect(s == AgentsPaneSession())
    }
}
