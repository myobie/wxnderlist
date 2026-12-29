import Foundation
import Testing
@testable import WxCore

/// fixtures/sharing_sheet.json: the same cases the web's Wx.SharingSheet passes.
struct SharingSheetFixture: Decodable {
    struct Member: Decodable {
        let id: String
        let user_id: String
        let name: String
        let role: String
        let accepted: Bool
        let can_invite: Bool
        let is_agent: Bool
        let agent_owner_id: String?
        let agent_owner_name: String?
        var member: SharingSheet.Member {
            .init(id: id, userID: user_id, name: name, role: role, canInvite: can_invite, accepted: accepted,
                  isAgent: is_agent, agentOwnerID: agent_owner_id, agentOwnerName: agent_owner_name)
        }
    }
    struct Row: Decodable, Equatable {
        let id: String
        let detail: String
        let is_me: Bool
        let roles: [String]
        let removable: Bool
    }
    enum Ending: Decodable, Equatable {
        case stopSharing, leave(String), none
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .none } else if let s = try? c.decode(String.self), s == "stop_sharing" { self = .stopSharing } else {
                self = .leave(try c.decode([String: String].self)["leave"] ?? "")
            }
        }
    }
    struct Expect: Decodable {
        let title: String
        let heading: String
        let adding: String
        let agents: Bool
        let note: String?
        let manages_link: Bool
        let ending: Ending?
        let through_folder: Bool
        let rows: [Row]
    }
    struct Case: Decodable {
        let name: String
        let me: String
        let subject: String
        let has_link: Bool?
        let through_folder: Bool?
        let members: [Member]
        let expect: Expect?
        let message: String?

        var sheet: SharingSheet {
            SharingSheet.make(me: me, subject: SharingSheet.Subject(rawValue: subject)!, members: members.map(\.member),
                              hasLink: has_link ?? false, throughFolder: through_folder ?? false)
        }
    }
    let cases: [Case]
    let stop_sharing: [Case]
}

@Suite struct SharingSheetTests {
    @Test func theSharedFixtures() throws {
        let f = try Fixtures.load("sharing_sheet.json", as: SharingSheetFixture.self)
        #expect(!f.cases.isEmpty)
        for c in f.cases {
            let sheet = c.sheet, e = try #require(c.expect)
            #expect(sheet.title == e.title, "\(c.name)")
            #expect(sheet.heading == e.heading, "\(c.name)")
            #expect(sheet.adding.rawValue == e.adding, "\(c.name)")
            #expect(sheet.addsAgents == e.agents, "\(c.name)")
            #expect(sheet.note == e.note, "\(c.name)")
            #expect(sheet.managesLink == e.manages_link, "\(c.name)")
            #expect(sheet.throughFolder == e.through_folder, "\(c.name)")
            let ending: SharingSheetFixture.Ending = switch sheet.ending {
            case .stopSharing?: .stopSharing
            case .leave(let id)?: .leave(id)
            case nil: .none
            }
            #expect(ending == (e.ending ?? SharingSheetFixture.Ending.none), "\(c.name)")
            let rows = sheet.rows.map { SharingSheetFixture.Row(id: $0.id, detail: $0.detail, is_me: $0.isMe, roles: $0.roles, removable: $0.removable) }
            #expect(rows == e.rows, "\(c.name)")
        }
        for c in f.stop_sharing {
            #expect(c.sheet.stopSharingMessage(hasLink: c.has_link ?? false) == c.message, "\(c.name)")
        }
    }

    @Test func linksNeverJoinAsAdmin() {
        #expect(SharingSheet.linkRoles == ["editor", "commenter", "viewer"])
        #expect(SharingSheet.linkRoles.map(SharingSheet.verb) == ["Edit", "Comment", "View"])
        #expect(Roles.choosable.map(SharingSheet.menuTitle) == ["Can Edit and Invite", "Can Edit", "Can Comment", "Can View"])
    }

    @Test func tokensFromWhatsTyped() {
        let suggestions = [
            InviteSuggestion(userID: "c", name: "Claude", kind: .agent(id: "c"), context: "Your agent"),
            InviteSuggestion(userID: "p", name: "Paul Weber", kind: .person(email: "paul@example.com"), context: "in Groceries"),
        ]
        #expect(InviteTokens.token(for: " claude ", suggestions: suggestions) == .agent(id: "c", name: "Claude"))
        #expect(InviteTokens.token(for: "PAUL@example.com,", suggestions: suggestions) == .person(email: "paul@example.com", name: "Paul Weber"))
        #expect(InviteTokens.token(for: "paul weber", suggestions: suggestions) == .person(email: "paul@example.com", name: "Paul Weber"))
        #expect(InviteTokens.token(for: "lena@example.com", suggestions: suggestions) == .email("lena@example.com"))
        #expect(InviteTokens.token(for: " , ", suggestions: suggestions) == nil)
        // A completion, or an address pasted from Mail: the address decides.
        #expect(InviteTokens.token(for: "Paul Weber <paul@example.com>", suggestions: suggestions) == .person(email: "paul@example.com", name: "Paul Weber"))
        #expect(InviteTokens.token(for: "Lena <lena@example.com>", suggestions: suggestions) == .email("lena@example.com"))
        #expect(InviteTokens.looksLikeEmail("lena@example.com") && !InviteTokens.looksLikeEmail("lena") && !InviteTokens.looksLikeEmail("a b@c.d"))
        #expect(InviteTokens.agentRole("admin") == "editor" && InviteTokens.agentRole("viewer") == "viewer")
    }

    @Test func completionsShowNameAndAddressLikeMail() {
        let suggestions = [
            InviteSuggestion(userID: "c", name: "Claude", kind: .agent(id: "c"), context: "Your agent"),
            InviteSuggestion(userID: "z", name: "Zora Quill", kind: .person(email: "zora@example.com"), context: "in Home"),
            InviteSuggestion(userID: "n", name: "Noel", kind: .person(email: "me@noel.example"), context: "in Wx"),
        ]
        #expect(InviteTokens.completions(for: "zo", suggestions: suggestions) == ["Zora Quill <zora@example.com>"])
        #expect(InviteTokens.completions(for: "qui", suggestions: suggestions) == ["Zora Quill <zora@example.com>"])
        #expect(InviteTokens.completions(for: "me@", suggestions: suggestions) == ["Noel <me@noel.example>"])
        #expect(InviteTokens.completions(for: "cl", suggestions: suggestions) == ["Claude"])
        #expect(InviteTokens.completions(for: " ", suggestions: suggestions).isEmpty)
        #expect(InviteTokens.completions(for: "zz", suggestions: suggestions).isEmpty)
        // Picking a completion makes that person's token.
        for c in InviteTokens.completions(for: "z", suggestions: suggestions) {
            #expect(InviteTokens.token(for: c, suggestions: suggestions) == .person(email: "zora@example.com", name: "Zora Quill"))
        }
    }

    @Test func whatAFailedInviteSays() {
        let lena = InviteTokens.Token.email("lena@example.com")
        #expect(InviteTokens.message(for: lena, error: ApiError(status: 404, body: ["error": "not_found"]))
            == "Nobody uses lena@example.com for Wxnderlist yet. Ask them to sign up first, or send them the invite link.")
        #expect(InviteTokens.message(for: .person(email: "p@x.y", name: "Paul"), error: ApiError(status: 422, body: ["error": "already_member"]))
            == "Paul is already on it.")
        #expect(InviteTokens.message(for: lena, error: ApiError(status: 422, body: ["error": "invalid", "message": "They have too many invitations waiting"]))
            == "lena@example.com: They have too many invitations waiting")
        #expect(InviteTokens.message(for: lena, error: SyncEngine.EngineError.offline) == "You're offline. Invite lena@example.com once you're connected.")
    }

    @Test func suggestionsAreYourAgentsThenTheMostRecentlySharedWith() throws {
        let store = try Store()
        try store.write { db in
            try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('user_id', 'me')")
            for (id, name) in [("me", "Me"), ("bob", "Bob"), ("cat", "Cat"), ("ann", "Ann"), ("dan", "Dan")] {
                try UserRecord(id: id, revision: 1, rootID: nil, name: name, email: "\(id)@example.com").insert(db)
            }
            var bot = UserRecord(id: "bot", revision: 1, rootID: nil, name: "Claude", email: "")
            bot.kind = "agent"; bot.ownerID = "me"
            try bot.insert(db)
            try ListRecord(id: "l1", revision: 1, title: "Trip").insert(db)
            try ListRecord(id: "l2", revision: 1, title: "Home").insert(db)
            try ListRecord(id: "l3", revision: 1, title: "Groceries").insert(db)
            func member(_ id: String, _ user: String, _ list: String, _ status: String = "accepted") throws {
                try MembershipRecord(id: id, revision: 1, userID: user, listID: list, role: "editor", canInvite: false, status: status,
                                     invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
            // Ids sort by when (UUIDv7): Bob was shared with first (Trip), then Cat (Trip, later Groceries), Dan last but only invited.
            try member("01", "me", "l1"); try member("02", "bob", "l1"); try member("03", "cat", "l1")
            try member("04", "me", "l3"); try member("05", "cat", "l3"); try member("06", "dan", "l3", "pending")
            try member("07", "me", "l2"); try member("08", "ann", "l2"); try member("09", "bot", "l2")
        }
        let bot = try #require(try store.fetch(UserRecord.self, id: "bot"))
        let forHome = try store.inviteSuggestions(for: .list("l2"), agents: [bot])
        #expect(forHome.map(\.name) == ["Cat", "Bob"], "Claude and Ann are on Home already; Dan hasn't accepted")
        #expect(forHome.map(\.context) == ["in Groceries", "in Trip"])
        let forFolder = try store.inviteSuggestions(for: .folder("f"), agents: [bot], limit: 2)
        #expect(forFolder.map(\.name) == ["Claude", "Ann", "Cat"])
        #expect(forFolder.first?.kind == .agent(id: "bot") && forFolder.first?.context == "Your agent")
    }
}
