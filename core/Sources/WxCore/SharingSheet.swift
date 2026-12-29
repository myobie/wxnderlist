import Foundation
import GRDB

/// What the sharing sheet shows, on every client: one rule from the members and
/// who's looking (docs/ui-state.md). The Mac, the iPhone and the web draw this
/// and nothing else; `fixtures/sharing_sheet.json` holds the cases, and the
/// server's `Wx.SharingSheet` (the web's sheet) passes the same ones.
///
/// The sheet has two groups: the people (everyone on it, agents and waiting
/// invitations too, then Invite People and Add an Agent) and the link (owners and admins only).
/// Its bottom bar has Stop Sharing… for an owner, Leave… for anyone else.
public struct SharingSheet: Equatable, Sendable {
    public enum Subject: String, Equatable, Sendable { case list, folder }

    /// A membership, with what the sheet needs about its person.
    public struct Member: Equatable, Sendable {
        public var id: String
        public var userID: String
        public var name: String
        public var role: String
        public var canInvite: Bool
        public var accepted: Bool
        /// An agent: whose it is (its owner's user id and name); nil for a person.
        public var agentOwnerID: String?
        public var agentOwnerName: String?
        public var isAgent: Bool

        public init(id: String, userID: String, name: String, role: String, canInvite: Bool = false, accepted: Bool = true,
                    isAgent: Bool = false, agentOwnerID: String? = nil, agentOwnerName: String? = nil) {
            self.id = id; self.userID = userID; self.name = name; self.role = role; self.canInvite = canInvite
            self.accepted = accepted; self.isAgent = isAgent; self.agentOwnerID = agentOwnerID; self.agentOwnerName = agentOwnerName
        }
    }

    /// One line per member: picture, name, what they can do, and (for people I
    /// manage) a ⋯ menu with the roles I may give and Remove….
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        public var userID: String
        public var name: String
        /// Beside the name: "Owner", "Can edit", "Agent · Can edit", "Invitation sent · Can view".
        public var detail: String
        public var role: String
        public var isMe: Bool
        public var isAgent: Bool
        public var isPending: Bool
        /// The ⋯ menu's roles, most access first; empty: no roles to pick.
        public var roles: [String]
        /// The ⋯ menu ends with Remove ⟨name⟩….
        public var removable: Bool
        public var hasMenu: Bool { !roles.isEmpty || removable }
    }

    /// The row after the people: Invite People (by email and your agents), or nothing.
    public enum Adding: String, Equatable, Sendable { case people, none }

    /// The bottom bar's red button.
    public enum Ending: Equatable, Sendable {
        case stopSharing
        case leave(membershipID: String)
    }

    public var subject: Subject
    /// "Share" for someone who can bring people in or manage them, "Sharing" for the rest.
    public var title: String
    /// The people group's heading: "Only You", "3 People".
    public var heading: String
    public var rows: [Row]
    public var adding: Adding
    /// Then Add an Agent: anyone who can edit may add their own (its menu has yours that aren't on it, and New Agent…).
    public var addsAgents: Bool
    /// Under the people, for someone who can't invite: "Only Sam can invite people."
    public var note: String?
    /// The roles I may invite people with, most access first (Invite People's "They Can").
    public var grantable: [String]
    /// Owners and admins see the Link group.
    public var managesLink: Bool
    public var ending: Ending?
    /// Seen through a shared folder: the folder holds the people, so nothing can be changed here.
    public var throughFolder: Bool

    /// The roles an invite link can join with (never admin: a link that leaks shouldn't hand out the right to manage people).
    public static let linkRoles = ["editor", "commenter", "viewer"]

    /// The sheet for `me`, from the list's (or folder's) members.
    ///
    /// - `hasLink`: a live invite link (Stop Sharing also turns it off).
    /// - `throughFolder`: a list in a shared folder; `members` are the folder's, shown read-only.
    public static func make(me: String, subject: Subject, members: [Member],
                            hasLink: Bool = false, throughFolder: Bool = false) -> SharingSheet {
        let live = members
        let mine = live.first { $0.userID == me }
        let myRole = mine?.accepted == true ? mine?.role : nil
        let myCanInvite = mine?.canInvite == true
        let canInvite = !throughFolder && Roles.canInvite(myRole, canInvite: myCanInvite)
        let canManage = !throughFolder && Roles.can(myRole, "manage_members")
        // Anyone who can edit may add their own agent (the server caps its role at editor).
        let canAddAgent = !throughFolder && Roles.can(myRole, "write_tasks")
        let grantable = Roles.grantable(by: myRole, canInvite: myCanInvite)

        let rows = sorted(live, me: me).map { m -> Row in
            let isMe = m.userID == me
            let mayManage = canManage && !isMe && Roles.canManage(myRole, target: m.role)
            var roles = mayManage ? grantable : []
            if m.isAgent { roles = roles.filter(Roles.forAgents.contains) }
            // A role I can't give (an admin looking at another admin's agent) still shows checked.
            if !roles.isEmpty && !roles.contains(m.role) { roles.insert(m.role, at: 0) }
            return Row(id: m.id, userID: m.userID, name: m.name, detail: detail(m, me: me), role: m.role, isMe: isMe,
                       isAgent: m.isAgent, isPending: !m.accepted, roles: roles,
                       // Your own agent is yours to take off, whatever your role.
                       removable: mayManage || (myRole != nil && !throughFolder && m.isAgent && m.agentOwnerID == me))
        }

        let others = live.contains { $0.userID != me }
        let ending: Ending? = {
            guard !throughFolder, let mine, mine.accepted else { return nil }
            if mine.role == "owner" { return others || hasLink ? .stopSharing : nil }
            return .leave(membershipID: mine.id)
        }()

        let adding: Adding = canInvite ? .people : .none
        return SharingSheet(
            subject: subject,
            title: canInvite || canManage ? "Share" : "Sharing",
            heading: rows.count <= 1 && rows.first?.isMe != false ? "Only You" : "\(rows.count) People",
            rows: rows,
            adding: adding,
            addsAgents: canAddAgent,
            note: canInvite || throughFolder || myRole == nil ? nil : whoInvites(live, me: me),
            grantable: canInvite ? grantable : [],
            managesLink: canManage,
            ending: ending,
            throughFolder: throughFolder)
    }

    /// Owner first, then people by name, then agents, then invitations waiting.
    static func sorted(_ members: [Member], me: String) -> [Member] {
        func rank(_ m: Member) -> Int { m.role == "owner" ? 0 : !m.accepted ? 3 : m.isAgent ? 2 : 1 }
        return members.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            let byName = a.name.localizedCaseInsensitiveCompare(b.name)
            return byName == .orderedSame ? a.id < b.id : byName == .orderedAscending
        }
    }

    /// What a row says beside the name.
    static func detail(_ m: Member, me: String) -> String {
        let role = Roles.title(m.role)
        if !m.accepted { return "Invitation sent · \(role)" }
        if m.isAgent {
            let whose: String = {
                if m.agentOwnerID == me { return "Your agent" }
                let first = m.agentOwnerName?.split(separator: " ").first.map(String.init) ?? ""
                return first.isEmpty ? "Agent" : "\(first)'s agent"
            }()
            return "\(whose) · \(role)"
        }
        return role
    }

    /// "Only Sam can invite people.", "Only Sam and Anna can…", "Only Sam, Anna and 2 others can…".
    static func whoInvites(_ members: [Member], me: String) -> String? {
        let names = sorted(members, me: me)
            .filter { !$0.isAgent && $0.userID != me && Roles.canInvite($0.role, canInvite: $0.canInvite, accepted: $0.accepted) }
            .map(\.name)
        switch names.count {
        case 0: return nil
        case 1: return "Only \(names[0]) can invite people."
        case 2: return "Only \(names[0]) and \(names[1]) can invite people."
        default:
            let rest = names.count - 2
            return "Only \(names[0]), \(names[1]) and \(rest) \(rest == 1 ? "other" : "others") can invite people."
        }
    }

    /// A role as a menu item says it: "Can Edit and Invite", "Can View".
    public static func menuTitle(_ role: String) -> String {
        switch role {
        case "admin": String(localized: "Can Edit and Invite")
        case "editor": String(localized: "Can Edit")
        case "commenter": String(localized: "Can Comment")
        case "viewer": String(localized: "Can View")
        default: Roles.title(role)
        }
    }

    /// A role as the link's "People Who Join Can" says it: "Edit", "Comment", "View".
    public static func verb(_ role: String) -> String {
        switch role {
        case "admin": String(localized: "Edit and Invite")
        case "editor": String(localized: "Edit")
        case "commenter": String(localized: "Comment")
        case "viewer": String(localized: "View")
        default: Roles.title(role)
        }
    }

    /// Stop sharing's alert: who loses access ("Anna, Max and Claude lose access, and the invite link stops working.").
    public func stopSharingMessage(hasLink: Bool) -> String {
        let names = rows.filter { !$0.isMe }.map(\.name)
        let who: String = switch names.count {
        case 0: ""
        case 1: "\(names[0]) loses access"
        case 2: "\(names[0]) and \(names[1]) lose access"
        case 3, 4: names.dropLast().joined(separator: ", ") + " and \(names.last!) lose access"
        default: "\(names.prefix(3).joined(separator: ", ")) and \(names.count - 3) others lose access"
        }
        let link = hasLink ? (who.isEmpty ? "The invite link stops working." : ", and the invite link stops working.") : (who.isEmpty ? "" : ".")
        let kept = subject == .folder ? " What they added stays in its lists." : " What they added stays in the list."
        return who + link + kept
    }
}

extension SharingSheet.Member {
    /// From a list membership and the people in the store.
    public init(_ m: MembershipRecord, users: [String: UserRecord]) {
        let user = users[m.userID]
        self.init(id: m.id, userID: m.userID, name: user?.name ?? "Someone", role: m.role, canInvite: m.canInvite, accepted: m.isAccepted,
                  isAgent: user?.isAgent == true, agentOwnerID: user?.ownerID, agentOwnerName: user?.ownerID.flatMap { users[$0]?.name })
    }

    public init(_ m: FolderMembershipRecord, users: [String: UserRecord]) {
        let user = users[m.userID]
        self.init(id: m.id, userID: m.userID, name: user?.name ?? "Someone", role: m.role, canInvite: m.canInvite, accepted: m.isAccepted,
                  isAgent: user?.isAgent == true, agentOwnerID: user?.ownerID, agentOwnerName: user?.ownerID.flatMap { users[$0]?.name })
    }
}

/// One suggestion in Invite People: one of your agents not on it yet, or
/// someone you share another list or folder with, most recent first.
public struct InviteSuggestion: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case person(email: String)
        case agent(id: String)
    }
    public var id: String { userID }
    public var userID: String
    public var name: String
    public var kind: Kind
    /// Under the name: "in Groceries", "Your agent".
    public var context: String

    public init(userID: String, name: String, kind: Kind, context: String) {
        self.userID = userID; self.name = name; self.kind = kind; self.context = context
    }

    public var isAgent: Bool { if case .agent = kind { true } else { false } }
}

extension Store {
    /// Invite People's suggestions: your `agents` not on it first, then up to
    /// `limit` people you share other lists or folders with, the most recently
    /// shared first (membership ids are UUIDv7, so they sort by when), each with
    /// where you share most recently ("in Groceries").
    public func inviteSuggestions(for target: InviteTarget, agents: [UserRecord] = [], limit: Int = 5) throws -> [InviteSuggestion] {
        try read { db in
            let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") ?? ""
            let already: Set<String>
            switch target {
            case .list(let id): already = Set(try String.fetchAll(db, sql: "SELECT user_id FROM list_memberships WHERE list_id = ?", arguments: [id]))
            case .folder(let id): already = Set(try String.fetchAll(db, sql: "SELECT user_id FROM folder_memberships WHERE shared_folder_id = ?", arguments: [id]))
            }
            let mine = agents.filter { !already.contains($0.id) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            // Each co-member's newest membership (list or folder) and where it is.
            let rows = try GRDB.Row.fetchAll(db, sql: """
                SELECT m.user_id AS user_id, m.id AS id, l.title AS title FROM list_memberships m JOIN lists l ON l.id = m.list_id
                  WHERE m.status = 'accepted' AND l.is_inbox = 0
                UNION ALL
                SELECT m.user_id, m.id, f.title FROM folder_memberships m JOIN shared_folders f ON f.id = m.shared_folder_id
                  WHERE m.status = 'accepted'
                """)
            var newest: [String: (id: String, title: String)] = [:]
            for row in rows {
                let user: String = row["user_id"], id: String = row["id"], title: String = row["title"]
                if user == me || already.contains(user) { continue }
                if let seen = newest[user], seen.id >= id { continue }
                newest[user] = (id, title)
            }
            let users = try UserRecord.fetchAll(db, keys: Array(newest.keys)).filter { !$0.isAgent && !$0.email.isEmpty }
            let people = users
                .sorted { a, b in
                    let x = newest[a.id]!.id, y = newest[b.id]!.id
                    return x == y ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending : x > y
                }
                .prefix(limit)
                .map { InviteSuggestion(userID: $0.id, name: $0.name, kind: .person(email: $0.email), context: "in \(newest[$0.id]!.title)") }
            return mine.map { InviteSuggestion(userID: $0.id, name: $0.name, kind: .agent(id: $0.id), context: "Your agent") } + people
        }
    }

    /// The sheet's members for a list or shared folder, with their people's names.
    public func sharingMembers(_ target: InviteTarget) throws -> [SharingSheet.Member] {
        switch target {
        case .list(let id):
            let rows = try memberships(ofList: id)
            let users = try peopleByID(Set(rows.map(\.userID)))
            return rows.map { SharingSheet.Member($0, users: users) }
        case .folder(let id):
            let rows = try memberships(ofFolder: id)
            let users = try peopleByID(Set(rows.map(\.userID)))
            return rows.map { SharingSheet.Member($0, users: users) }
        }
    }

    /// Users by id, with agents' owners too (for "Ann's agent").
    func peopleByID(_ ids: Set<String>) throws -> [String: UserRecord] {
        var users = Dictionary(try read { db in try UserRecord.fetchAll(db, keys: Array(ids)) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let owners = Set(users.values.compactMap(\.ownerID)).subtracting(users.keys)
        if !owners.isEmpty {
            for u in try read({ db in try UserRecord.fetchAll(db, keys: Array(owners)) }) { users[u.id] = u }
        }
        return users
    }
}

/// Invite People's To: field: what each token is, and what to say when one fails.
public enum InviteTokens {
    /// A typed token: an address, or a suggestion by name or address (case aside).
    public enum Token: Equatable, Sendable, Hashable {
        case email(String)
        case agent(id: String, name: String)
        case person(email: String, name: String)

        /// What the token shows.
        public var title: String {
            switch self {
            case .email(let e): e
            case .agent(_, let name), .person(_, let name): name
            }
        }
    }

    /// A suggestion as To:'s completion list shows it, as Mail does: "Zora Quill <zora@example.com>",
    /// an agent by name alone (agents have no address).
    public static func completion(_ suggestion: InviteSuggestion) -> String {
        switch suggestion.kind {
        case .person(let email): "\(suggestion.name) <\(email)>"
        case .agent: suggestion.name
        }
    }

    /// The completions for what's being typed: suggestions whose name, a word of it, or address
    /// starts with it (case aside), in the suggestions' order.
    public static func completions(for substring: String, suggestions: [InviteSuggestion]) -> [String] {
        let s = substring.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return [] }
        return suggestions.filter { suggestion in
            let name = suggestion.name.lowercased()
            if name.hasPrefix(s) || name.split(separator: " ").contains(where: { $0.hasPrefix(s) }) { return true }
            if case .person(let email) = suggestion.kind { return email.lowercased().hasPrefix(s) }
            return false
        }.map(completion)
    }

    /// What `text` (typed and finished with Return or a comma, or a completion picked) becomes.
    public static func token(for text: String, suggestions: [InviteSuggestion]) -> Token? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",;")))
        // "Name <address>" (a completion, or pasted from Mail): the address decides.
        if t.hasSuffix(">"), let open = t.lastIndex(of: "<") {
            let address = t[t.index(after: open)..<t.index(before: t.endIndex)].trimmingCharacters(in: .whitespaces)
            if !address.isEmpty { t = address }
        }
        guard !t.isEmpty else { return nil }
        for s in suggestions {
            switch s.kind {
            case .agent(let id) where s.name.caseInsensitiveCompare(t) == .orderedSame: return .agent(id: id, name: s.name)
            case .person(let email) where email.caseInsensitiveCompare(t) == .orderedSame || s.name.caseInsensitiveCompare(t) == .orderedSame:
                return .person(email: email, name: s.name)
            default: continue
            }
        }
        return .email(t)
    }

    public static func token(for suggestion: InviteSuggestion) -> Token {
        switch suggestion.kind {
        case .agent(let id): .agent(id: id, name: suggestion.name)
        case .person(let email): .person(email: email, name: suggestion.name)
        }
    }

    /// Whether an address looks like one (something@something.something, no spaces).
    public static func looksLikeEmail(_ text: String) -> Bool {
        text.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
    }

    /// The role an agent joins with when people are invited with `role` (agents join as editor at most).
    public static func agentRole(_ role: String) -> String { Roles.forAgents.contains(role) ? role : "editor" }

    /// What to say under To: when inviting `token` failed with `error`.
    /// After inviting: the addresses with no account that were emailed a link of their own (nil: none).
    public static func emailedNote(_ emails: [String]) -> String? {
        guard !emails.isEmpty else { return nil }
        return "Emailed an invitation to \(joinedList(emails)). They join with the link in it."
    }

    public static func message(for token: Token, error: Error) -> String {
        let who = token.title
        if let api = error as? ApiError {
            switch (api.status, api.code) {
            case (404, _): return "Nobody uses \(who) for Wxnderlist yet. Ask them to sign up first, or send them the invite link."
            case (_, "already_member"?): return "\(who) is already on it."
            case (403, _): return "You can't invite \(who) with that role."
            default: return "\(who): \(api.localizedDescription)"
            }
        }
        if case SyncEngine.EngineError.offline = error { return "You're offline. Invite \(who) once you're connected." }
        return "\(who): \(error.localizedDescription)"
    }
}
