import Foundation
import GRDB

// What `wx mcp` offers and answers with: the same tools, descriptions and
// shapes as the server's remote MCP (`Wx.MCP`), computed from the local store.
// fixtures/mcp_tools.json holds both: tests on each side check against it.

extension Store {
    /// Rows remember when the server made and last changed them (every row on
    /// the wire carries created_at and updated_at). Rows saved before stay nil
    /// (not known) until they next change.
    static func registerTimesMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v20 created and updated times") { db in
            for table in ["lists", "tasks", "notes", "comments", "files", "subtasks", "links", "pages", "item_links"] {
                try db.alter(table: table) { t in
                    t.add(column: "created_at", .text)
                    t.add(column: "updated_at", .text)
                }
            }
        }
    }
}

/// The MCP tools: names, descriptions and input schemas (the server's `Wx.MCP.tools/0`).
public enum MCPTools {
    /// How much one answer holds (docs/limits.md).
    public static let page = 500
    public static let maxPage = 2000
    public static let comments = 100
    public static let activity = 50
    public static let maxActivity = 300
    public static let messages = 50
    public static let maxMessages = 200
    public static let searchLimit = 100
    /// The search tool's filters: give query or at least one of these.
    public static let searchFilters = ["list_id", "status", "starred", "assigned_to", "due_before", "due_after", "kind", "tag"]

    /// Only an agent has a work queue: a person's "check my inbox" reads their Inbox list.
    public static let agentOnly: Set<String> = ["work_queue", "claim"]

    /// A list's chat, where the server has them (`Store.listChatOn`).
    public static let chatOnly: Set<String> = ["chat", "message", "update_message", "delete_message"]

    public struct Tool: Sendable {
        public let name: String
        public let description: String
        public let properties: [String: JSONValue]
        public let required: [String]
        public let readOnly: Bool

        public var definition: JSONValue {
            [
                "name": .string(name), "description": .string(description),
                "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string))],
                "annotations": ["readOnlyHint": .bool(readOnly)],
            ]
        }
    }

    static func string(_ description: String) -> JSONValue { ["type": "string", "description": .string(description)] }
    static func bool(_ description: String) -> JSONValue { ["type": "boolean", "description": .string(description)] }
    static func integer(_ description: String) -> JSONValue { ["type": "integer", "description": .string(description)] }
    static let taskRef = string("A to-do: its id, its link (wx://task/…, or its address on the web) or its exact title.")
    static let listRef = string("A list: its id, its link (wx://list/…, or its address on the web) or its exact title.")

    static let times = "Times are ISO 8601 in UTC (like 2026-12-05T09:30:00.000Z); null means not set or not known."
    static let taskFields = "Each to-do: id, title, kind (todo, page, link or file; a link has its url), list and list_id, position (its order in the list), "
        + "completed, completed_at and completed_by/completed_by_id, starred, due_date (YYYY-MM-DD, a calendar day), "
        + "due_today and overdue (true only for an open to-do due today, or before today, in time_zone; a completed one is neither), "
        + "time_zone (the IANA zone today is reckoned in, like America/New_York), repeats, reminder (yours), "
        + "assigned_to/assignee_id, assigned_by/assigned_by_id and assigned_at, created_by/created_by_id, created_at, "
        + "updated_at (the to-do's own fields; a new comment doesn't change it), and counts (subtasks, subtasks_done, comments, links, files)."
    static let listFields = "Each list: id, title, inbox, shared, member_count, owner (id, name), my_role (owner, editor, commenter or viewer), "
        + "folder (id, title, shared), open and completed to-do counts, "
        + "created_by/created_by_id, created_at, and updated_at (the last change to the list or anything in it)."

    static func tool(_ name: String, _ description: String, _ properties: [String: JSONValue], _ required: [String], readOnly: Bool = false) -> Tool {
        Tool(name: name, description: description, properties: properties, required: required, readOnly: readOnly)
    }

    public static let all: [Tool] = [
        tool("lists", "Every list (the Inbox first, then by title), the smart lists with their counts, and how many invitations are waiting (see invitations). " + listFields + " " + times,
             [:], [], readOnly: true),
        tool("list", "One list in full: what lists shows for it, plus its members (id, name, kind person or agent, role, and via: list, or folder when they're in it through its shared folder). " + times,
             ["list": listRef], ["list"], readOnly: true),
        tool("tasks", "The to-dos in a list (in its order) or a smart list. " + taskFields + " " + times,
             ["list": string("A list (id or title) or a smart list: today, tomorrow, starred, assigned, agents (to-dos assigned to your agents), all, completed."), "include_completed": bool("Include completed to-dos."),
              "limit": integer("At most this many (default \(page), at most \(maxPage))."),
              "offset": integer("Skip this many first (the next page, when you got limit of them).")],
             ["list"], readOnly: true),
        tool("task", "One to-do in full: everything tasks shows, plus its page (the to-do's own writing), subtasks (completed, position, created_by, times), "
             + "comments (the latest \(comments), oldest first: author/author_id, text, created_at, edited_at; comments_truncated when there are more), "
             + "files (name, bytes, type, state, uploaded_by, created_at), links (url, title, description, site_name, created_by, created_at), related items, and agent_status. " + times,
             ["task": taskRef], ["task"], readOnly: true),
        tool("file", "A file's contents (ids come from task's files): a picture as an image, text as text, any other file up to \(MCPFile.embedBytes / 1_000_000) MB embedded. "
             + "A bigger one answers with download_url, an address to fetch it from that works for an hour. Answers first with the file (id, name, bytes, type, task_id, list_id).",
             ["file": string("The file's id.")], ["file"], readOnly: true),
        tool("search", "Find to-dos across your lists: by words in their titles, pages and comments (query), by filters (a #hashtag is tag), or both. Give query or at least one filter. "
             + "Open to-dos only unless status says otherwise. At most \(searchLimit) results, with the same fields as tasks. " + times,
             ["query": string("Words to find."), "list_id": string("Only this list (its id, or its exact title)."),
              "status": ["type": "string", "enum": ["open", "completed", "all"], "description": "open (the default), completed or all."],
              "starred": bool("Only starred (true) or unstarred (false) to-dos."), "assigned_to": string("Only to-dos assigned to this person: a user id, or \"me\"."),
              "due_before": string("Only to-dos due on or before this day (YYYY-MM-DD)."), "due_after": string("Only to-dos due on or after this day (YYYY-MM-DD)."),
              "kind": ["type": "string", "enum": ["todo", "page", "link", "file"], "description": "Only this kind of item."],
              "tag": string("Only to-dos with this hashtag in their title, page or comments: #groceries or groceries (see tags).")],
             [], readOnly: true),
        tool("tags", "Every #hashtag in use across your lists (in titles, pages and comments), lowercase and in alphabetical order. Find what has one with search and tag.", [:], [], readOnly: true),
        tool("activity", "What happened, newest first, to a to-do (and its notes, comments, files, subtasks, links and page) or to a list (and everything in it). Give task or list. "
             + "Each entry: at, actor/actor_id, action (created, updated, deleted or restored), entity (task, list, note, comment, file, subtask, link or page), entity_id, task_id, "
             + "changes (field, from, to; long text cut short) and text (a sentence). " + times,
             ["task": taskRef, "list": listRef, "limit": integer("At most this many entries (default \(activity), at most \(maxActivity)).")], [], readOnly: true),
        tool("invitations", "Invitations waiting for you: lists and shared folders someone invited you to, oldest first. "
             + "Each invitation: id (for accept_invitation or decline_invitation), kind (list or folder), title, list_id (a list's) or folder_id (a folder's), "
             + "role (what you'd be: owner, editor, commenter or viewer), invited_by/invited_by_id, and invited_at. " + times,
             [:], [], readOnly: true),
        tool("add_task", "Add a to-do, or several at once (titles). Words in a title are understood (\"call mom tomorrow at 5pm\", \"every 2 weeks\", \"*\" stars). Set literal to keep it as is. "
             + "Answers with the new to-dos (added), with the same fields as tasks.",
             ["list": listRef, "title": string("The to-do."),
              "titles": ["type": "array", "items": ["type": "string"], "description": "Several to-dos, in order (instead of title)."],
              "literal": bool("Don't read dates or repeats from the titles.")],
             ["list"]),
        tool("update_task", "Change a to-do. Only the fields given change. Answers with the to-do (updated), with the same fields as tasks.",
             ["task": taskRef, "title": string("New title."), "due_date": string("YYYY-MM-DD, or \"none\"."), "starred": bool("Star or unstar."), "completed": bool("Complete or reopen."),
              "repeat": string("day, week, month or year, optionally :N (week:2), weekly on days (week:mon,thu or week:2:mon,thu), or \"none\"."),
              "repeat_from": string("What a repeat counts from: due (its due date, the usual) or completion (the day it's completed)."), "list": string("Move it to this list."),
              "reminder": string("ISO 8601 timestamp with zone or none."), "before": string("Place before this to-do id."), "after": string("Place after this to-do id."),
              "assignee": string("Assign it to a member of its list (a name, \"me\" for yourself, or \"none\"). An agent hands work back by assigning the person who assigned it.")],
             ["task"]),
        tool("work_queue", "Your work queue as an agent (not anyone's Inbox list; for that, use tasks with list Inbox): to-dos assigned to you, and comments asking you something, that you haven't answered yet. "
             + "Each item: task_id, title, list/list_id, due_date, task_created_at, trigger, reason, at (when it was assigned, or the comment was written), comment (id, author/author_id, text, created_at) and session_url. "
             + "chat: messages in lists' chats that mention you (message_id, list/list_id, author/author_id, text, at), on a server that has chats. "
             + "Claim each one before you start on it. " + times,
             [:], [], readOnly: true),
        tool("claim", "Start on an item from your work queue, so no one else starts it too. Fails if someone already has. Give task and trigger, or message.",
             ["task": taskRef, "trigger": string("The item's trigger, from the work queue."), "session_url": string("Where you're working on it (your claude.ai session link), if you know."),
              "message": string("A chat message's id (message_id), instead of task and trigger.")],
             []),
        tool("add_link", "Add a link to a to-do (a web page, a pull request, your claude.ai session). Answers with its id (added_link) and the link.",
             ["task": taskRef, "url": string("The address."), "title": string("What it is.")], ["task", "url"]),
        tool("delete_task", "Delete a to-do.", ["task": taskRef], ["task"]),
        tool("trash", "What was deleted and can still be put back, newest first: items from the lists you're in, and the lists and shared folders you own. "
             + "Each: id (for put_back), kind (todo, page, link, file, list or folder), title, about (where it was, who deleted it, how many days it stays) and can_put_back.",
             ["limit": integer("At most this many (default \(page), at most \(maxPage)).")], [], readOnly: true),
        tool("put_back", "Take something out of the Trash (see trash): it's back where it was, with everything in it. Answers with it (put_back).",
             ["item": string("Its id, from trash.")], ["item"]),
        tool("create_list", "Create a list. Lists hold to-dos, and pages and links as items beside them. "
             + "An agent making a list for someone (a packing list, groceries, steps to follow) gives for: it becomes theirs, and the agent can fill it in (in your own person's sidebar at once; anyone else is invited to it and accepts). "
             + "Without for, an agent's list is for the person the agent belongs to. "
             + "Answers with the list (created), with the same fields as lists.",
             ["title": string("The list's name."), "for": string("Agents: who it's for (the person who asked: a name, as the task tool shows it). Leave it out for the person you belong to.")], ["title"]),
        tool("add_item", "Add a page or a link as an item of its own in a list. Use add_task for to-dos. Answers with the item (added), with the same fields as tasks.",
             ["list": listRef, "kind": ["type": "string", "enum": ["page", "link"], "description": "page (writing: its title and text) or link (a web page)."],
              "title": string("The item's title (for a link, what it is)."), "text": string("A page's text, in Markdown, as write_page takes it."), "url": string("A link's address.")],
             ["list", "kind", "title"]),
        tool("comment", "Comment on a to-do. Answers with its id (added_comment) and the comment (author, text, created_at).",
             ["task": taskRef, "text": string("The comment.")], ["task", "text"]),
        tool("write_page", "Write on a to-do's page (its own writing), at the end: after its last words, or after everything when it ends with a subtask, file or link. Makes the page if it has none. "
             + "The text is Markdown, one item per line, with real line breaks between lines (a newline character, not a backslash and an n): \"# \"/\"## \" headings, **bold**, *italic*, `code`, \"- \"/\"1. \" lists, \"> \" quotes, \"[ ] title\" (or \"[x] \") a subtask, an address alone on its line a link, \"---\" a divider, ``` fences kept as written. "
             + "Merges with anyone typing in it. Answers with the page (id, text, created_by, created_at, updated_at), as task shows it.",
             ["task": taskRef, "text": string("What to write, in Markdown: one item per line.")], ["task", "text"]),
        tool("replace_in_page", "Replace words on a to-do's page: old must be in its writing exactly once, inside one block (it may span lines); an empty new deletes them. "
             + "Nothing is written when old matches 0 or several times (the error says how many). Merges with anyone typing in it. Answers with the page (id, text, created_by, created_at, updated_at), as task shows it.",
             ["task": taskRef, "old": string("The words to find, exactly as written."), "new": string("What goes in their place (empty: delete them).")], ["task", "old", "new"]),
        tool("add_subtask", "Add a subtask to a to-do (one level deep: a title and a checkbox), at the end of its page. Answers with the subtask (id, title, completed, position, created_by, created_at, updated_at).",
             ["task": taskRef, "title": string("The subtask.")], ["task", "title"]),
        tool("update_subtask", "Rename, tick or untick a subtask (get ids from the task tool). Answers with the subtask.",
             ["subtask": string("The subtask's id."), "title": string("A new title."), "completed": bool("Ticked or not.")], ["subtask"]),
        tool("delete_subtask", "Delete a subtask.", ["subtask": string("The subtask's id.")], ["subtask"]),
        tool("accept_invitation", "Accept an invitation (from invitations): the list or shared folder joins your lists. Answers with the invitation (accepted).",
             ["invitation": string("The invitation's id.")], ["invitation"]),
        tool("decline_invitation", "Decline an invitation (from invitations). Answers with the invitation (declined).",
             ["invitation": string("The invitation's id.")], ["invitation"]),
        tool("update_list", "Rename a list or move it to a folder by id. Moving into or out of a shared folder changes access.",
             ["list": string("List id or title."), "title": string("New title."), "folder": string("Destination folder id or none to leave the folder.")], ["list"]),
        tool("delete_list", "Delete a list and its contents.",
             ["list": string("List id or title.")], ["list"]),
        tool("create_folder", "Create a private or shared folder.",
             ["title": string("Folder name."), "shared": bool("Make a shared folder.")], ["title"]),
        tool("invite", "Invite someone by email to a list or shared folder. Give exactly one destination.",
             ["list": string("List id or title."), "folder": string("Shared folder id."), "email": string("Email address."), "role": string("Role, default editor.")], ["email"]),
        tool("remove_member", "Remove a member from a list or shared folder.",
             ["list": string("List id or title."), "folder": string("Shared folder id."), "user": string("Member user id.")], ["user"]),
        tool("set_role", "Change a member’s role in a list or shared folder.",
             ["list": string("List id or title."), "folder": string("Shared folder id."), "user": string("Member user id."), "role": string("owner, admin, editor, commenter or viewer.")], ["user","role"]),
        tool("update_comment", "Edit your own comment.",
             ["comment": string("Comment id."), "text": string("New text.")], ["comment","text"]),
        tool("delete_comment", "Delete your own comment.",
             ["comment": string("Comment id.")], ["comment"]),
        tool("chat", "A list's chat: its latest messages, oldest first. Answers with list, list_id, messages (id, author/author_id, text, created_at, edited_at, answers: the id of the message it answers) and more (true when there are older ones). " + times,
             ["list": listRef, "limit": integer("At most this many (default \(messages), at most \(maxMessages))."), "before": string("Only messages before this one (its id), for older ones.")], ["list"], readOnly: true),
        tool("message", "Write in a list's chat: everyone on the list sees it. For something about one to-do, comment on it instead. Answers with its id (added_message) and the message.",
             ["list": listRef, "text": string("The message."), "answers": string("The id of the message this answers. An agent answering one from its work queue always gives it.")], ["list", "text"]),
        tool("update_message", "Edit your own chat message.", ["message": string("Message id."), "text": string("New text.")], ["message", "text"]),
        tool("delete_message", "Delete your own chat message.", ["message": string("Message id.")], ["message"]),
        tool("delete_link", "Remove a link from a to-do.",
             ["link": string("Link id.")], ["link"]),
        tool("delete_file", "Remove an attachment from a to-do.",
             ["file": string("File id.")], ["file"]),
        tool("attach_file", "Attach base64 data up to 4 MB. For larger files send byte_size instead, PUT bytes to upload_url, then call again with file to finish.",
             ["task": string("To-do id, link or title."), "name": string("File name."), "content_type": string("MIME type."), "data": string("Base64 file contents."), "byte_size": ["type": "integer", "description": "Upload size in bytes."], "file": string("Pending file id to finish.")], []),
    ]

    /// The tools offered to this user: an agent's work queue only to agents, a list's chat only where there are chats.
    public static func offered(toAgent isAgent: Bool, chats: Bool) -> [Tool] {
        all.filter { (isAgent || !agentOnly.contains($0.name)) && (chats || !chatOnly.contains($0.name)) }
    }

    /// `limit` as the tools read it: the default when missing, between 1 and `most`.
    public static func clamp(_ value: JSONValue?, _ fallback: Int, _ most: Int) -> Int {
        let n = value?.intValue ?? value?.stringValue.flatMap { Int($0) } ?? fallback
        return min(max(n, 1), most)
    }
}

/// A tool's answer when it can't do what was asked: the message is for the model.
public struct MCPError: Error, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// The shapes the MCP tools answer with, read from the local store.
public struct MCPAnswers {
    public let store: Store
    let me: String
    let users: [String: UserRecord]
    let listByID: [String: ListRecord]
    /// The zone "today" is reckoned in (the device's), and today in it (YYYY-MM-DD).
    let timeZone: TimeZone
    let today: String

    public init(store: Store, timeZone: TimeZone = .current, now: Date = Date()) throws {
        self.store = store
        self.timeZone = timeZone
        today = Self.day(now, in: timeZone)
        me = try store.currentUserID() ?? ""
        users = Dictionary(try store.fetchAll(UserRecord.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        listByID = Dictionary(try store.fetchAll(ListRecord.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Values

    /// A server time as the tools write it: ISO 8601 in UTC, to the millisecond
    /// ("2026-12-05T09:30:00.000Z"). Null when unknown.
    public static func iso(_ text: String?) -> JSONValue {
        guard let text, !text.isEmpty else { return .null }
        // The server's own UTC times ("…:00.123456Z", "…:00Z"): cut to milliseconds as written, no rounding.
        if text.hasSuffix("Z"), text.count >= 20 {
            let body = text.dropLast()
            let seconds = body.prefix(19)
            if seconds.count == 19, seconds.dropFirst(10).first == "T" {
                let fraction = body.dropFirst(19)
                if fraction.isEmpty || (fraction.first == "." && fraction.dropFirst().allSatisfy(\.isNumber)) {
                    let digits = String(fraction.dropFirst()).padding(toLength: 3, withPad: "0", startingAt: 0)
                    return .string("\(seconds).\(digits.prefix(3))Z")
                }
            }
        }
        guard let date = Store.parseServerTime(text) else { return .null }
        return iso(date)
    }

    public static func iso(_ date: Date) -> JSONValue {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        let ms = (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000
        return .string(f.string(from: Date(timeIntervalSince1970: ms)))
    }

    /// A calendar day (YYYY-MM-DD) in a zone.
    public static func day(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func optional(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
    static func number(_ n: Int) -> JSONValue { .number(Double(n)) }

    /// A person's name for an id: null for no one, "Someone" for someone this device doesn't know.
    func person(_ id: String?) -> JSONValue {
        guard let id else { return .null }
        return .string(users[id]?.name ?? "Someone")
    }

    func listTitle(_ list: ListRecord) -> String { list.isInbox ? "Inbox" : list.title }

    // MARK: To-dos

    struct Counts {
        var subtasks = 0, subtasksDone = 0, comments = 0, links = 0, files = 0
        var json: JSONValue {
            ["subtasks": MCPAnswers.number(subtasks), "subtasks_done": MCPAnswers.number(subtasksDone),
             "comments": MCPAnswers.number(comments), "links": MCPAnswers.number(links), "files": MCPAnswers.number(files)]
        }
    }

    /// What each to-do needs besides itself, read once for all of them.
    func counts(_ ids: [String]) throws -> [String: Counts] {
        guard !ids.isEmpty else { return [:] }
        var out = Dictionary(ids.map { ($0, Counts()) }, uniquingKeysWith: { a, _ in a })
        try store.read { db in
            let wanted = Set(ids)
            for row in try Row.fetchAll(db, sql: "SELECT task_id, COUNT(*) AS n, SUM(CASE WHEN completed THEN 1 ELSE 0 END) AS done FROM subtasks GROUP BY task_id") {
                let id: String = row["task_id"]
                guard wanted.contains(id) else { continue }
                out[id]?.subtasks = row["n"]
                out[id]?.subtasksDone = row["done"] ?? 0
            }
            for (table, key) in [("comments", \Counts.comments), ("links", \Counts.links), ("files", \Counts.files)] {
                for row in try Row.fetchAll(db, sql: "SELECT task_id, COUNT(*) AS n FROM \(table) GROUP BY task_id") {
                    let id: String = row["task_id"]
                    guard wanted.contains(id) else { continue }
                    out[id]?[keyPath: key] = row["n"]
                }
            }
        }
        return out
    }

    /// My reminders, by to-do.
    func reminders() throws -> [String: String] {
        try store.read { db in
            Dictionary(try ReminderRecord.filter(Column("user_id") == me).fetchAll(db).map { ($0.taskID, $0.remindAt) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// To-dos with the fields `tasks` answers with.
    public func tasks(_ tasks: [TaskRecord]) throws -> [JSONValue] {
        let counts = try counts(tasks.map(\.id))
        let reminders = try reminders()
        return try tasks.map { try summary($0, counts: counts[$0.id] ?? Counts(), reminder: reminders[$0.id]) }
    }

    public func task(_ task: TaskRecord) throws -> JSONValue { try tasks([task])[0] }

    func summary(_ t: TaskRecord, counts: Counts, reminder: String?) throws -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(t.id),
            "title": .string(t.title),
            "kind": .string(t.kind.rawValue),
            "list": listByID[t.listID].map { .string(listTitle($0)) } ?? .null,
            "list_id": .string(t.listID),
            "position": .string(t.position),
            "completed": .bool(t.completed),
            "completed_at": Self.iso(t.completedAt),
            "completed_by": person(t.completedByID),
            "completed_by_id": Self.optional(t.completedByID),
            "starred": .bool(t.starred),
            "due_date": Self.optional(t.dueDate),
            // Open to-dos only: a completed one is never due today or overdue. Days compare as text (YYYY-MM-DD).
            "due_today": .bool(!t.completed && t.dueDate.map { $0 == today } == true),
            "overdue": .bool(!t.completed && t.dueDate.map { $0 < today } == true),
            "time_zone": .string(timeZone.identifier),
            "repeats": t.recurrenceType.map { .string("every \(t.recurrenceInterval ?? 1) \($0)" + When.onDays(t.recurrenceDays) + (t.repeatsFromCompletion ? " from completion" : "")) } ?? .null,
            "reminder": Self.iso(reminder),
            "agent_status": try store.agentStatus(for: t).map { .string($0.rawValue) } ?? .null,
            "assigned_to": person(t.assigneeID),
            "assignee_id": Self.optional(t.assigneeID),
            "assigned_by": person(t.assignedByID),
            "assigned_by_id": Self.optional(t.assignedByID),
            "assigned_at": Self.iso(t.assignedAt),
            "created_by": person(t.createdByID),
            "created_by_id": Self.optional(t.createdByID),
            "created_at": Self.iso(t.createdAt),
            "updated_at": Self.iso(t.updatedAt),
            "counts": counts.json,
        ]
        if let url = t.url { o["url"] = .string(url) }
        return .object(o)
    }

    /// One to-do in full (the `task` tool).
    public func detail(_ t: TaskRecord) throws -> JSONValue {
        guard case .object(var o) = try task(t) else { return .null }
        let all = try store.comments(forTask: t.id)
        o["page"] = try store.page(forTask: t.id).map(page) ?? .null
        o["subtasks"] = .array(try store.subtasks(forTask: t.id).map(subtask))
        o["comments"] = .array(all.suffix(MCPTools.comments).map(comment))
        o["files"] = .array(try store.files(forTask: t.id).map(file))
        o["links"] = .array(try store.links(forTask: t.id).map(link))
        o["related"] = .array(try store.linkedItems(to: t.id).map { l, other in
            ["id": .string(other.id), "title": .string(other.title), "kind": .string(other.kind.rawValue), "list_id": .string(other.listID), "linked_at": Self.iso(l.createdAt)]
        })
        if all.count > MCPTools.comments { o["comments_truncated"] = true }
        return .object(o)
    }

    public func subtask(_ s: SubtaskRecord) -> JSONValue {
        ["id": .string(s.id), "title": .string(s.title), "completed": .bool(s.completed), "position": .string(s.position),
         "created_by": person(s.createdByID), "created_by_id": Self.optional(s.createdByID), "created_at": Self.iso(s.createdAt), "updated_at": Self.iso(s.updatedAt)]
    }

    /// A page as the task tool shows it (and write_page answers).
    public func page(_ p: PageRecord) -> JSONValue {
        ["id": .string(p.id), "text": .string(p.plainText), "created_by": person(p.createdByID), "created_by_id": Self.optional(p.createdByID),
         "created_at": Self.iso(p.createdAt), "updated_at": Self.iso(p.updatedAt)]
    }

    public func comment(_ c: CommentRecord) -> JSONValue {
        ["id": .string(c.id), "author": person(c.authorID), "author_id": .string(c.authorID), "text": .string(c.text),
         "created_at": Self.iso(c.createdAt), "edited_at": Self.iso(c.editedAt)]
    }

    public func message(_ m: MessageRecord) -> JSONValue {
        ["id": .string(m.id), "author": person(m.authorID), "author_id": .string(m.authorID), "text": .string(m.text),
         "created_at": Self.iso(m.createdAt), "edited_at": Self.iso(m.editedAt), "answers": Self.optional(m.answersID)]
    }

    /// A list's chat (the `chat` tool): its latest messages before `before`, oldest first.
    public func chat(_ list: ListRecord, limit: Int, before: String?) throws -> JSONValue {
        let all = try store.messages(inList: list.id).filter { m in before.map { m.id < $0 } ?? true }
        return ["list": .string(listTitle(list)), "list_id": .string(list.id), "messages": .array(all.suffix(limit).map(message)), "more": .bool(all.count > limit)]
    }

    /// One chat message in the work queue.
    public func chatItem(_ i: ChatWorkItem) -> JSONValue {
        ["message_id": .string(i.messageID), "list_id": .string(i.listID), "list": .string(i.list), "text": .string(i.text),
         "author": .string(i.author), "author_id": .string(i.authorID), "at": Self.iso(i.at), "reason": .string(i.reason)]
    }

    public func file(_ f: FileRecord) -> JSONValue {
        ["id": .string(f.id), "name": .string(f.name), "bytes": Self.number(f.byteSize), "type": .string(f.contentType), "state": .string(f.state),
         "uploaded_by": person(f.uploaderID), "uploaded_by_id": .string(f.uploaderID), "created_at": Self.iso(f.createdAt), "updated_at": Self.iso(f.updatedAt)]
    }

    public func link(_ l: LinkRecord) -> JSONValue {
        ["id": .string(l.id), "url": .string(l.url), "title": Self.optional(l.title), "description": Self.optional(l.description), "site_name": Self.optional(l.siteName),
         "position": .string(l.position), "created_by": person(l.createdByID), "created_by_id": Self.optional(l.createdByID),
         "created_at": Self.iso(l.createdAt), "updated_at": Self.iso(l.updatedAt)]
    }

    // MARK: Lists

    /// Includes members inherited from the list's shared folder.
    public func memberUsers(ofList id: String) throws -> [UserRecord] {
        guard let list = try store.fetch(ListRecord.self, id: id) else { return [] }
        return try members(list).compactMap { users[$0.userID] }
    }

    struct Member {
        let userID: String
        let role: String
        let via: String
    }

    /// The list's own members, then anyone in it only through its shared folder.
    func members(_ list: ListRecord) throws -> [Member] {
        let own = try store.memberships(ofList: list.id).filter(\.isAccepted).map { Member(userID: $0.userID, role: $0.role, via: "list") }
        let folder = try list.sharedFolderID.map { try store.memberships(ofFolder: $0).filter(\.isAccepted).map { Member(userID: $0.userID, role: $0.role, via: "folder") } } ?? []
        var seen = Set<String>()
        return (own + folder).filter { seen.insert($0.userID).inserted }
    }

    /// Lists with the fields `lists` answers with.
    public func list(_ l: ListRecord) throws -> JSONValue {
        let members = try members(l)
        let owner = members.first { $0.role == "owner" }
        let mine = members.first { $0.userID == me }
        // Shared: someone besides me in it, through the list or its shared folder (my own agents don't count).
        let shared = members.contains { m in
            guard m.userID != me else { return false }
            guard let u = users[m.userID] else { return true }
            return !(u.isAgent && u.ownerID == me)
        }
        let counts = try store.read { db in
            try Row.fetchAll(db, sql: "SELECT completed, COUNT(*) AS n FROM tasks WHERE list_id = ? GROUP BY completed", arguments: [l.id])
                .reduce(into: (open: 0, completed: 0)) { acc, row in
                    if row["completed"] as Bool { acc.completed += row["n"] as Int } else { acc.open += row["n"] as Int }
                }
        }
        return [
            "id": .string(l.id),
            "title": .string(listTitle(l)),
            "inbox": .bool(l.isInbox),
            "shared": .bool(shared),
            "member_count": Self.number(members.count),
            "owner": owner.map { ["id": .string($0.userID), "name": person($0.userID)] } ?? .null,
            "my_role": mine.map { .string($0.role) } ?? .null,
            "folder": try folder(l),
            "open": Self.number(counts.open),
            "completed": Self.number(counts.completed),
            "created_by": person(l.createdByID),
            "created_by_id": Self.optional(l.createdByID),
            "created_at": Self.iso(l.createdAt),
            "updated_at": Self.iso(l.updatedAt),
        ]
    }

    func folder(_ l: ListRecord) throws -> JSONValue {
        if let id = l.sharedFolderID, let f = try store.fetch(SharedFolderRecord.self, id: id) {
            return ["id": .string(f.id), "title": .string(f.title), "shared": true]
        }
        let mine = try store.memberships(ofList: l.id).first { $0.userID == me }
        if let id = mine?.privateFolderID, let f = try store.fetch(PrivateFolderRecord.self, id: id) {
            return ["id": .string(f.id), "title": .string(f.title), "shared": false]
        }
        return .null
    }

    /// One list with its members (the `list` tool).
    public func listDetail(_ l: ListRecord) throws -> JSONValue {
        guard case .object(var o) = try list(l) else { return .null }
        o["members"] = .array(try members(l).map { m in
            ["id": .string(m.userID), "name": person(m.userID), "kind": users[m.userID].map { .string($0.kind ?? "person") } ?? .null,
             "role": .string(m.role), "via": .string(m.via)]
        })
        return .object(o)
    }

    /// The `lists` tool: every list (the Inbox first, then by title), the smart lists, and waiting invitations.
    public func lists() throws -> JSONValue {
        let readable = try store.lists().sorted { a, b in
            a.isInbox != b.isInbox ? a.isInbox : listTitle(a) < listTitle(b)
        }
        let smart = try [Store.SmartList.today, .tomorrow, .starred, .assigned].map { kind -> JSONValue in
            ["name": .string(kind.rawValue), "count": Self.number(try store.smartList(kind, today: today).count)]
        }
        let invitations = try store.read { db in
            try Int.fetchOne(db, sql: """
                SELECT (SELECT COUNT(*) FROM list_memberships m JOIN lists l ON l.id = m.list_id WHERE m.user_id = :me AND m.status = 'pending')
                     + (SELECT COUNT(*) FROM folder_memberships m JOIN shared_folders f ON f.id = m.shared_folder_id WHERE m.user_id = :me AND m.status = 'pending')
                """, arguments: ["me": me]) ?? 0
        }
        return ["lists": .array(try readable.map(list)), "smart_lists": .array(smart), "invitations": Self.number(invitations)]
    }

    // MARK: Search

    /// The search tool: to-dos in my lists matching query (words in titles,
    /// pages and comments), the filters, or both; open ones unless status says
    /// otherwise; at most `MCPTools.searchLimit`. `listID` is the list_id filter,
    /// already found by the caller.
    public func search(_ a: [String: JSONValue], listID: String?) throws -> [TaskRecord] {
        let query = a["query"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        guard query != nil || MCPTools.searchFilters.contains(where: { a[$0] != nil && a[$0] != .null }) else {
            throw MCPError("Give query, or at least one filter (\(MCPTools.searchFilters.joined(separator: ", "))).")
        }
        var keep: [(TaskRecord) -> Bool] = []
        if let starred = a["starred"], starred != .null {
            guard let b = starred.boolValue else { throw MCPError("starred is true or false") }
            keep.append { $0.starred == b }
        }
        if let who = a["assigned_to"], who != .null {
            guard let id = who.stringValue, !id.isEmpty else { throw MCPError("assigned_to is a user id, or \"me\"") }
            let user = id == "me" ? me : id
            keep.append { $0.assigneeID == user }
        }
        for (key, before) in [("due_before", true), ("due_after", false)] {
            guard let value = a[key], value != .null else { continue }
            guard let day = value.stringValue, Self.isDay(day) else { throw MCPError("\(key) must be a day (YYYY-MM-DD)") }
            keep.append { t in t.dueDate.map { before ? $0 <= day : $0 >= day } ?? false }
        }
        if let kind = a["kind"], kind != .null {
            // "note" is what a page item was called.
            guard let k = kind.stringValue.flatMap(TaskRecord.Kind.init(rawValue:)) else { throw MCPError("kind is todo, page, link or file") }
            keep.append { $0.kind == k }
        }
        if let tag = a["tag"], tag != .null {
            let raw = (tag.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            let bare = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
            guard QuickAdd.hashtags(in: "#" + bare) == [bare.lowercased()] else { throw MCPError("tag is a hashtag, like #groceries") }
            let tagged = Set(try store.tagged(bare.lowercased()).map(\.id))
            keep.append { tagged.contains($0.id) }
        }
        let status: JSONValue = a["status"] ?? .null
        switch status == .null ? "open" : status.stringValue ?? "" {
        case "open": keep.append { !$0.completed }
        case "completed": keep.append { $0.completed }
        case "all": break
        default: throw MCPError("status is open, completed or all")
        }
        if let listID { keep.append { $0.listID == listID } }

        let found: [TaskRecord]
        if let query {
            found = try store.search(query, limit: MCPTools.maxPage).map(\.task)
        } else {
            let open = Set(try store.lists().map(\.id))
            found = try store.read { db in try TaskRecord.fetchAll(db) }.filter { open.contains($0.listID) }
                .sorted { ($0.completed ? 1 : 0, $0.position, $0.id) < ($1.completed ? 1 : 0, $1.position, $1.id) }
        }
        return Array(found.filter { t in keep.allSatisfy { $0(t) } }.prefix(MCPTools.searchLimit))
    }

    static func isDay(_ s: String) -> Bool {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return s.count == 10 && f.date(from: s) != nil
    }

    // MARK: Invitations

    /// My pending invitations, oldest first, as the invitations tool answers with them.
    public func trash() throws -> [JSONValue] {
        try TrashContent.make(store).rows.map { ["id": .string($0.id), "kind": .string($0.what), "title": .string($0.title), "about": .string($0.about), "can_put_back": .bool($0.canPutBack)] }
    }

    public func invitations() throws -> [JSONValue] {
        try store.read { db in
            var out: [(String, JSONValue)] = []
            for m in try MembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                guard let l = try ListRecord.fetchOne(db, key: m.listID) else { continue }
                out.append((m.id, invitation(id: m.id, kind: "list", title: listTitle(l), listID: l.id, folderID: nil, role: m.role, invitedBy: m.invitedByID)))
            }
            for m in try FolderMembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                guard let f = try SharedFolderRecord.fetchOne(db, key: m.sharedFolderID) else { continue }
                out.append((m.id, invitation(id: m.id, kind: "folder", title: f.title, listID: nil, folderID: f.id, role: m.role, invitedBy: m.invitedByID)))
            }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    func invitation(id: String, kind: String, title: String, listID: String?, folderID: String?, role: String, invitedBy: String?) -> JSONValue {
        ["id": .string(id), "kind": .string(kind), "title": .string(title), "list_id": Self.optional(listID), "folder_id": Self.optional(folderID),
         "role": .string(role), "invited_by": person(invitedBy), "invited_by_id": Self.optional(invitedBy),
         "invited_at": UUIDv7.date(of: id).map(Self.iso) ?? .null]
    }

    // MARK: Activity and the work queue

    static let cut = 300

    static func cut(_ value: JSONValue?) -> JSONValue {
        guard let value else { return .null }
        if case .string(let s) = value, s.count > cut { return .string(String(s.prefix(cut)) + "…") }
        return value
    }

    /// History entries from the server (GET /history), as the `activity` tool answers with them.
    public static func activity(_ entries: [JSONValue], limit: Int) -> JSONValue {
        ["activity": .array(entries.prefix(limit).map { e in
            ["at": iso(e["at"]?.stringValue), "actor": e["actor"] ?? .null, "actor_id": e["actor_id"] ?? .null, "action": e["action"] ?? .null,
             "entity": e["entity"] ?? .null, "entity_id": e["entity_id"] ?? .null, "task_id": e["task_id"] ?? .null, "text": cut(e["text"]),
             "changes": .array((e["changes"]?.arrayValue ?? []).map { c in ["field": c["field"] ?? .null, "from": cut(c["from"]), "to": cut(c["to"])] })]
        })]
    }

    /// One work queue item, with what the store knows about its to-do and comment.
    public func workItem(_ i: AgentWorkItem) throws -> JSONValue {
        let task = try store.fetch(TaskRecord.self, id: i.taskID)
        let comment = try i.commentID.flatMap { try store.fetch(CommentRecord.self, id: $0) }
        let commentJSON: JSONValue =
            if let comment { self.comment(comment) }
            else if let text = i.comment { ["id": Self.optional(i.commentID), "author": .string(i.commentAuthor ?? "Someone"), "author_id": .null, "text": .string(text), "created_at": .null, "edited_at": .null] }
            else { .null }
        return [
            "task_id": .string(i.taskID),
            "title": .string(i.title),
            "list": Self.optional(i.list),
            "list_id": Self.optional(task?.listID),
            "due_date": Self.optional(task?.dueDate),
            "task_created_at": Self.iso(task?.createdAt),
            "trigger": .string(i.trigger),
            "reason": .string(i.reason),
            "at": i.comment != nil ? Self.iso(comment?.createdAt) : Self.iso(task?.assignedAt),
            "comment": commentJSON,
            "session_url": Self.optional(i.sessionURL),
        ]
    }
}


/// The file tool's answer (the server's `Wx.MCP` "file"): what the file is, then its
/// contents as MCP content: a picture as an image, text as text, any other file
/// embedded (a resource with its bytes), or, when it's too big to send, an address.
public enum MCPFile {
    /// Sent in the answer up to this (base64 makes it a third bigger); bigger ones get a link.
    public static let embedBytes = 10_000_000
    /// Pictures: what models take as an image (about 5 MB).
    public static let imageBytes = 5_000_000
    static let images: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]
    static let texts: Set<String> = ["application/json", "application/xml", "application/x-yaml", "application/yaml",
                                     "application/javascript", "application/x-sh", "application/sql"]

    public static func isImage(_ f: FileRecord) -> Bool { images.contains(f.contentType) }
    static func isText(_ f: FileRecord) -> Bool { f.contentType.hasPrefix("text/") || texts.contains(f.contentType) }

    /// Too big to send in the answer: answer with a download address instead.
    public static func linksInstead(_ f: FileRecord) -> Bool { f.byteSize > embedBytes || (isImage(f) && f.byteSize > imageBytes) }

    public static func value(_ f: FileRecord) -> [String: JSONValue] {
        ["id": .string(f.id), "name": .string(f.name), "bytes": .number(Double(f.byteSize)), "type": .string(f.contentType), "task_id": .string(f.taskID), "list_id": .string(f.listID)]
    }

    public static func block(_ f: FileRecord, _ data: Data) -> JSONValue {
        if isImage(f) { return ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(f.contentType)] }
        if isText(f), let text = String(data: data, encoding: .utf8) { return ["type": "text", "text": .string(text)] }
        return ["type": "resource", "resource": ["uri": .string("wx://file/\(f.id)"), "mimeType": .string(f.contentType), "blob": .string(data.base64EncodedString())]]
    }
}
