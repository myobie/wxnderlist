import ArgumentParser
import Foundation
import WxCore

extension Session {
    func comment(_ query: String) throws -> CommentRecord {
        guard let c = try store.fetchAll(CommentRecord.self).first(where: { matchesID($0.id, query) }) else {
            throw CLIError("No comment matching \"\(query)\"")
        }
        return c
    }

    func file(_ query: String) throws -> FileRecord {
        let all = try store.fetchAll(FileRecord.self)
        guard let f = all.first(where: { matchesID($0.id, query) || $0.name == query }) else { throw CLIError("No file matching \"\(query)\"") }
        return f
    }
}

func ago(_ date: Date) -> String {
    let s = Int(-date.timeIntervalSinceNow)
    switch s {
    case ..<60: return "just now"
    case ..<3600: return "\(s / 60)m ago"
    case ..<86400: return "\(s / 3600)h ago"
    default: return "\(s / 86400)d ago"
    }
}

// MARK: - A to-do in full

struct ShowTask: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "task", abstract: "Show a to-do with its subtasks, page, files and comments.")
    @OptionGroup var common: Common
    @Argument var task: String

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.task(task)
            if common.json { return printJSON(.object(try json(t, s))) }
            print("\(t.completed ? "[x]" : "[ ]") \(t.title)  \(short(t.id))")
            var facts: [String] = []
            if t.starred { facts.append("★ starred") }
            if let due = t.dueDate { facts.append("due \(due)") }
            if let r = t.recurrenceType { facts.append("repeats every \(t.recurrenceInterval ?? 1) \(r)" + When.onDays(t.recurrenceDays) + (t.repeatsFromCompletion ? " from completion" : "")) }
            if t.assigneeID != nil { facts.append("assigned to \(s.userName(t.assigneeID))") }
            if let reminder = try s.store.reminder(forTask: t.id) { facts.append("reminder \(reminder.remindAt)") }
            if !facts.isEmpty { print("  " + facts.joined(separator: " · ")) }
            let subtasks = try s.store.subtasks(forTask: t.id)
            if !subtasks.isEmpty {
                print("\n  Subtasks (\(subtasks.filter(\.completed).count)/\(subtasks.count))")
                for (i, st) in subtasks.enumerated() { print("    \(i + 1). \(st.completed ? "[x]" : "[ ]") \(st.title)  \(short(st.id))") }
            }
            // The page: its writing, with its subtasks, files and links in place.
            if try s.store.page(forTask: t.id) != nil {
                print("\n  Page")
                for line in PageCommand.ShowPage.render(try s.store.drawPage(taskID: t.id)).components(separatedBy: "\n") { print("    \(line)") }
            }
            let files = try s.store.files(forTask: t.id)
            if !files.isEmpty {
                print("\n  Files")
                for f in files { print("    \(short(f.id))  \(f.name)  \(f.byteSize) bytes\(f.state == "ready" ? "" : "  (uploading)")") }
            }
            let comments = try s.store.comments(forTask: t.id)
            if !comments.isEmpty {
                print("\n  Comments")
                for c in comments {
                    let when = UUIDv7.date(of: c.id).map(ago) ?? ""
                    print("    \(s.userName(c.authorID)) · \(when)\(c.editedAt != nil ? " · edited" : "")  \(short(c.id))")
                    print("      \(c.text)")
                }
                try await s.engine.markRead(task: t.id)
                try await s.sync(common)
            }
        }
    }

    /// `--json`: one document: the to-do (as `wx tasks --json`), its subtasks, its page's text,
    /// its files and its comments.
    func json(_ t: TaskRecord, _ s: Session) throws -> [String: JSONValue] {
        var object = try s.taskJSON(t)
        object["subtasks"] = .array(try s.store.subtasks(forTask: t.id).map { .object(try s.subtaskJSON($0)) })
        object["page"] = try s.store.page(forTask: t.id).map { .string($0.plainText) } ?? .null
        object["files"] = .array(try s.store.files(forTask: t.id).map {
            .object(["id": .string($0.id), "short_id": .string(short($0.id)), "name": .string($0.name), "bytes": .number(Double($0.byteSize)), "state": .string($0.state)])
        })
        object["comments"] = .array(try s.store.comments(forTask: t.id).map {
            .object(["id": .string($0.id), "short_id": .string(short($0.id)), "author_id": .string($0.authorID),
                     "author": .string(s.userName($0.authorID)), "text": .string($0.text)])
        })
        return object
    }
}

// MARK: - Comments, activity, conversations

struct CommentCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "comment", abstract: "Comment on a to-do, or edit / delete a comment.",
        subcommands: [AddComment.self, EditComment.self, RemoveComment.self], defaultSubcommand: AddComment.self)

    struct AddComment: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Comment on a to-do.")
        @OptionGroup var common: Common
        @Argument var task: String
        @Argument var text: String
        func run() async throws {
            try await withSession(common) { s in
                do {
                    try await s.sync(common)
                } catch {
                    // A failed preflight must not lose a comment on a known to-do.
                    // Never guess a title on a stale store or queue past an authorization refusal.
                    guard (error as? ApiError)?.isRefusal != true,
                          let cached = try? s.task(task), cached.id == task else { throw error }
                    try await s.engine.addComment(to: cached.id, text: text)
                    FileHandle.standardError.write(Data("Comment saved locally. The next sync will send it.\n".utf8))
                    return
                }
                try await s.engine.addComment(to: try s.task(task).id, text: text)
                await s.syncSaved(common)
            }
        }
    }

    struct EditComment: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "edit", abstract: "Edit one of your comments.")
        @OptionGroup var common: Common
        @Argument var comment: String
        @Argument var text: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.editComment(try s.comment(comment).id, text: text)
                try await s.sync(common)
            }
        }
    }

    struct RemoveComment: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rm", abstract: "Delete a comment.")
        @OptionGroup var common: Common
        @Argument var comment: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.deleteComment(try s.comment(comment).id)
                try await s.sync(common)
            }
        }
    }
}

struct Activity: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "What others have done on your lists, newest first, after how many are new (• marks them). Marks it all read.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let unread = try s.store.unreadActivityCount()
            print(unread == 0 ? "Nothing new." : "\(unread) new")
            for item in try s.store.activity() {
                let who = s.userName(item.actorID)
                let what: String =
                    switch item.kind {
                    case .created: "added \"\(item.text)\""
                    case .completed: "completed \"\(item.text)\""
                    case .commented: "commented \"\(item.text)\""
                    case .mentioned: "mentioned you: \"\(item.text)\""
                    case .answered: "answered you: \"\(item.text)\""
                    case .assigned: "assigned you \"\(item.text)\""
                    case .joined: "joined \(item.listTitle ?? "a list")"
                    case .invited: "invited you to \(item.text)"
                    case .deleted: "deleted \"\(item.text)\""
                    case .changed: "changed \"\(item.text)\": \(item.detail ?? "")"
                    }
                print("\(item.unread ? "•" : " ") \(ago(item.at))  \(who) \(what)")
            }
            try await s.engine.markActivityRead()
            try await s.sync(common)
        }
    }
}

struct Conversations: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "To-dos with comments, most recent first.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for c in try s.store.conversations() {
                let last = c.comments.last!
                print("\(c.unread > 0 ? "•\(c.unread)" : "  ")  \(short(c.task.id))  \(c.task.title)  — \(s.userName(last.authorID)): \(last.text)")
            }
        }
    }
}

// MARK: - Files

struct Attach: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Attach a file to a to-do. It uploads on the next sync.")
    @OptionGroup var common: Common
    @Argument var task: String
    @Argument var path: String
    @Option(help: "MIME type (guessed from the extension otherwise).") var type: String?
    func run() async throws {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: full) else { throw CLIError("No file at \(path)") }
        let mime = type ?? Self.guess(full)
        try await withSession(common) { s in
            try await s.sync(common)
            let file = try await s.engine.attachFile(to: try s.task(task).id, path: full, contentType: mime)
            try await s.sync(common)
            print("Attached \(file.name) (\(short(file.id)))")
        }
    }

    static func guess(_ path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "pdf": "application/pdf"
        case "txt", "md": "text/plain"
        case "json": "application/json"
        default: "application/octet-stream"
        }
    }
}

struct Files: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show a to-do's files.")
    @OptionGroup var common: Common
    @Argument var task: String
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for f in try s.store.files(forTask: try s.task(task).id) {
                print("\(short(f.id))  \(f.name)  \(f.byteSize) bytes  \(f.contentType)\(f.state == "ready" ? "" : "  (uploading)")")
            }
        }
    }
}

struct Download: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Download an attached file.")
    @OptionGroup var common: Common
    @Argument var file: String
    @Option(help: "Where to save it (defaults to its name in the current folder).") var to: String?
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let f = try s.file(file)
            let dest = to ?? f.safeName
            let url = URL(fileURLWithPath: dest)
            // Its own name never replaces a file that's here; --to says you mean it.
            if to == nil, FileManager.default.fileExists(atPath: url.path) {
                throw CLIError("There's already a file \"\(dest)\" here. Save it somewhere else with --to <path>.")
            }
            try await s.engine.downloadFile(f, to: url)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("Saved \(dest) (\(size) bytes)")
        }
    }
}
