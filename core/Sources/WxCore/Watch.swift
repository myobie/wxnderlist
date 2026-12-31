import Foundation
import GRDB

/// The items and comments `wx watch` compares: what the store held before a
/// change and after it.
public struct WatchSnapshot: Sendable {
    public var tasks: [String: TaskRecord]
    public var comments: [String: CommentRecord]
    /// Invitations waiting for me (a list or a shared folder), by their membership's id.
    public var invitations: [String: Invitation]
    /// The comments that @mention me (Mention.inComment, as Activity's "mentioned you"), by id.
    public var mentioningMe: Set<String>
    /// Messages in lists' chats, by id, and the ones that mention me.
    public var messages: [String: MessageRecord]
    public var messagesToMe: Set<String>
    /// Those of them I haven't picked up or answered.
    public var messagesWaiting: Set<String>
    /// The lists' titles: a message has no to-do to name it by.
    public var listTitles: [String: String]

    /// A list or shared folder someone invited me to (my pending membership).
    public struct Invitation: Sendable, Equatable {
        public var id: String
        /// The list's id, or the shared folder's.
        public var targetID: String
        public var isFolder: Bool
        public var title: String
        public var invitedByID: String?

        public init(id: String, targetID: String, isFolder: Bool, title: String, invitedByID: String?) {
            self.id = id
            self.targetID = targetID
            self.isFolder = isFolder
            self.title = title
            self.invitedByID = invitedByID
        }
    }

    public init(tasks: [TaskRecord], comments: [CommentRecord], invitations: [Invitation] = [], mentioningMe: Set<String> = [],
                messages: [MessageRecord] = [], messagesToMe: Set<String> = [], messagesWaiting: Set<String> = [], listTitles: [String: String] = [:]) {
        self.messages = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.messagesToMe = messagesToMe
        self.messagesWaiting = messagesWaiting
        self.listTitles = listTitles
        self.mentioningMe = mentioningMe
        self.tasks = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.comments = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.invitations = Dictionary(invitations.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    }
}

/// What a watch had seen, kept on disk between runs of `wx watch --exit-on-event`: just what
/// `WatchEvent.between` needs of the older side.
public struct WatchMark: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var title: String
        public var assigneeID: String?
        public var completed: Bool
    }

    public var tasks: [String: Item]
    public var comments: Set<String>
    public var invitations: Set<String>
    /// Nil in one saved before there were chats: what's in them then isn't new, but for what waits for me.
    public var messages: Set<String>?

    public init(_ snapshot: WatchSnapshot) {
        tasks = snapshot.tasks.mapValues { Item(title: $0.title, assigneeID: $0.assigneeID, completed: $0.completed) }
        comments = Set(snapshot.comments.keys)
        invitations = Set(snapshot.invitations.keys)
        messages = Set(snapshot.messages.keys)
    }
}

extension Store {
    public func watchSnapshot() throws -> WatchSnapshot {
        let me = try currentUserID()
        let invitations: [WatchSnapshot.Invitation] = try read { db in
            guard let me else { return [] }
            var out: [WatchSnapshot.Invitation] = []
            for m in try MembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                guard let l = try ListRecord.fetchOne(db, key: m.listID) else { continue }
                out.append(.init(id: m.id, targetID: l.id, isFolder: false, title: l.title, invitedByID: m.invitedByID))
            }
            for m in try FolderMembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                guard let f = try SharedFolderRecord.fetchOne(db, key: m.sharedFolderID) else { continue }
                out.append(.init(id: m.id, targetID: f.id, isFolder: true, title: f.title, invitedByID: m.invitedByID))
            }
            return out
        }
        let comments = try fetchAll(CommentRecord.self)
        // Someone else's comment with "@<my name>" (Activity's rule): a mention of me.
        let myName = try me.flatMap { try fetch(UserRecord.self, id: $0)?.name } ?? ""
        var names: [String: [String]] = [:]
        func asksMe(_ text: String, inList list: String) throws -> Bool {
            guard !myName.isEmpty, text.contains("@") else { return false }
            if names[list] == nil { names[list] = try mentionNames(inList: list, me: me ?? "") }
            return ChatWork.asks(text, name: myName, names: names[list] ?? [])
        }
        let mentioningMe = Set(try comments.filter { try $0.authorID != me && asksMe($0.text, inList: $0.listID) }.map(\.id))
        // The same in lists' chats, by the rule of the agents' queue (ChatWork.asks).
        let messages = try listChatOn() ? fetchAll(MessageRecord.self) : []
        let messagesToMe = Set(try messages.filter { try $0.authorID != me && asksMe($0.text, inList: $0.listID) }.map(\.id))
        let answered = Set(messages.filter { $0.authorID == me }.compactMap(\.answersID))
        let waiting = Set(messages.filter { messagesToMe.contains($0.id) && !answered.contains($0.id) && $0.pickedUp?[me ?? ""] == nil }.map(\.id))
        let titles = messages.isEmpty ? [:] : Dictionary(try fetchAll(ListRecord.self).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return WatchSnapshot(tasks: try fetchAll(TaskRecord.self), comments: comments, invitations: invitations, mentioningMe: mentioningMe,
                             messages: messages, messagesToMe: messagesToMe, messagesWaiting: waiting, listTitles: titles)
    }
}

/// Something that happened in a list, worked out from two snapshots: an item
/// added, a to-do completed or assigned, a comment, a rename. `byID` is who
/// did it, when the row says (nil for a rename: rows don't keep their editor).
public struct WatchEvent: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case newTask = "new-task", newPage = "new-page", newLink = "new-link", newFile = "new-file"
        case completed, assigned, comment, renamed
        /// Someone @mentioned me: in a comment on any to-do in my lists (it's a comment event too), or in
        /// a list's chat (a message event too).
        case mentioned
        /// A message in a list's chat.
        case message
        /// Someone invited me to a list or a shared folder (see `wx invites`, `wx accept`).
        case invited

        /// By name; "new-note" is what new-page was called.
        public init?(rawValue: String) {
            guard let kind = Self.allCases.first(where: { $0.rawValue == (rawValue == "new-note" ? "new-page" : rawValue) }) else { return nil }
            self = kind
        }
    }

    public var kind: Kind
    public var taskID: String
    public var listID: String
    /// The item's title as it is now.
    public var title: String
    public var byID: String?
    /// Who the to-do is assigned to now.
    public var assigneeID: String?
    public var commentID: String?
    /// A chat message's id. It has no to-do: taskID is empty, title the list's.
    public var messageID: String?
    /// A comment's text, or a message's.
    public var text: String?
    /// An invitation's id (my membership; `wx accept` takes it), and whether it's to a shared folder.
    public var invitationID: String?
    public var isFolder = false

    public init(kind: Kind, taskID: String, listID: String, title: String, byID: String? = nil,
                assigneeID: String? = nil, commentID: String? = nil, text: String? = nil) {
        self.kind = kind
        self.taskID = taskID
        self.listID = listID
        self.title = title
        self.byID = byID
        self.assigneeID = assigneeID
        self.commentID = commentID
        self.text = text
    }

    /// What changed from `old` to `new`, oldest first (ids are UUIDv7). A to-do
    /// added already assigned is both new-task and assigned, so a watch for
    /// assignments sees it.
    public static func between(_ old: WatchSnapshot, _ new: WatchSnapshot) -> [WatchEvent] { between(WatchMark(old), new) }

    public static func between(_ old: WatchMark, _ new: WatchSnapshot) -> [WatchEvent] {
        var events: [WatchEvent] = []
        for (id, task) in new.tasks.sorted(by: { $0.key < $1.key }) {
            let added: Kind = switch task.kind {
            case .todo: .newTask
            case .page: .newPage
            case .link: .newLink
            case .file: .newFile
            }
            let event = { (kind: Kind, by: String?) in
                WatchEvent(kind: kind, taskID: id, listID: task.listID, title: task.title, byID: by, assigneeID: task.assigneeID)
            }
            guard let before = old.tasks[id] else {
                events.append(event(added, task.createdByID))
                if task.assigneeID != nil { events.append(event(.assigned, task.assignedByID ?? task.createdByID)) }
                if task.completed { events.append(event(.completed, task.completedByID)) }
                continue
            }
            if before.title != task.title { events.append(event(.renamed, nil)) }
            if task.assigneeID != nil, before.assigneeID != task.assigneeID { events.append(event(.assigned, task.assignedByID)) }
            if task.completed, !before.completed { events.append(event(.completed, task.completedByID)) }
        }
        // An invitation: taskID is empty, listID the list's (or the shared folder's) id.
        for (id, invitation) in new.invitations.sorted(by: { $0.key < $1.key }) where !old.invitations.contains(id) {
            var event = WatchEvent(kind: .invited, taskID: "", listID: invitation.targetID, title: invitation.title, byID: invitation.invitedByID)
            event.invitationID = id
            event.isFolder = invitation.isFolder
            events.append(event)
        }
        for (id, comment) in new.comments.sorted(by: { $0.key < $1.key }) where !old.comments.contains(id) {
            let task = new.tasks[comment.taskID]
            for kind in new.mentioningMe.contains(id) ? [Kind.comment, .mentioned] : [.comment] {
                events.append(WatchEvent(kind: kind, taskID: comment.taskID, listID: comment.listID, title: task?.title ?? "",
                                         byID: comment.authorID, assigneeID: task?.assigneeID, commentID: id, text: comment.text))
            }
        }
        for (id, message) in new.messages.sorted(by: { $0.key < $1.key }) where old.messages.map({ !$0.contains(id) }) ?? new.messagesWaiting.contains(id) {
            for kind in new.messagesToMe.contains(id) ? [Kind.message, .mentioned] : [.message] {
                var event = WatchEvent(kind: kind, taskID: "", listID: message.listID, title: new.listTitles[message.listID] ?? "", byID: message.authorID, text: message.text)
                event.messageID = id
                events.append(event)
            }
        }
        return events
    }
}

/// Which events `wx watch` prints. Nil means any; an empty set matches nothing.
public struct WatchFilter: Sendable, Equatable {
    public var listIDs: Set<String>?
    public var kinds: Set<WatchEvent.Kind>?
    /// Who did it. An event nobody is known to have done (a rename) never matches.
    public var byIDs: Set<String>?
    /// Leave out what this person did (yourself, say).
    public var notByID: String?
    /// Whom the to-do is assigned to now.
    public var assigneeIDs: Set<String>?

    public init(listIDs: Set<String>? = nil, kinds: Set<WatchEvent.Kind>? = nil, byIDs: Set<String>? = nil,
                notByID: String? = nil, assigneeIDs: Set<String>? = nil) {
        self.listIDs = listIDs
        self.kinds = kinds
        self.byIDs = byIDs
        self.notByID = notByID
        self.assigneeIDs = assigneeIDs
    }

    /// The same for the same filter in any run, so each watch finds its own mark.
    public var key: String {
        func part(_ name: String, _ values: (some Sequence<String>)?) -> String { "\(name)=\(values.map { $0.sorted().joined(separator: ",") } ?? "*")" }
        let text = [part("lists", listIDs), part("kinds", kinds?.map(\.rawValue)), part("by", byIDs), part("not", notByID.map { [$0] }), part("to", assigneeIDs)].joined(separator: ";")
        // FNV-1a: Swift's own hashes differ in every run.
        let hash = text.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    public func matches(_ event: WatchEvent) -> Bool {
        // An invitation is to a list you aren't in yet, so naming lists doesn't leave it out.
        if let listIDs, event.kind != .invited, !listIDs.contains(event.listID) { return false }
        // Whoever watches comments hears a chat message to them too: agents set up before there were chats, or
        // before `mentioned`, watch for comments only.
        let kindIsWatched = kinds.map { $0.contains(event.kind) || (event.kind == .mentioned && event.messageID != nil && $0.contains(.comment)) } ?? true
        if !kindIsWatched { return false }
        if let byIDs, !event.byID.map(byIDs.contains).orFalse { return false }
        if let notByID, event.byID == notByID { return false }
        // A mention is of me whoever the to-do is assigned to (or nobody): --assignee doesn't leave it out.
        if let assigneeIDs, event.kind != .mentioned, !event.assigneeID.map(assigneeIDs.contains).orFalse { return false }
        return true
    }
}

private extension Optional where Wrapped == Bool {
    var orFalse: Bool { self ?? false }
}
