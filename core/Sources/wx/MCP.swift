import ArgumentParser
import Foundation
import WxCore

/// `wx mcp`: a Model Context Protocol server over stdio, so a local agent
/// (Claude Code, Claude Desktop, anything that speaks MCP) can read and edit
/// your to-dos. It runs on WxCore like every other command: tools act on the
/// local store, and it syncs before reading and after writing, so offline
/// edits queue up as usual. The agent acts as the signed-in user.
///
/// The tools, their descriptions and what they answer with are the server's
/// remote MCP's (`Wx.MCP`; `MCPTools` and `MCPAnswers` in WxCore,
/// fixtures/mcp_tools.json).
///
/// Newline-delimited JSON-RPC 2.0 on stdin/stdout; nothing else may be
/// written to stdout. Add it to an MCP client as: `wx mcp --profile <name>`.
struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp", abstract: "Serve MCP over stdio so a local agent can use your lists (acts as you).")
    @OptionGroup var common: Common

    func run() async throws {
        let server = MCPServer(session: try await Session.open(common), common: common)
        #if canImport(Darwin)
        let lines = FileHandle.standardInput.bytes.lines
        #else
        // Linux's FileHandle has no `bytes`: lines read on a thread of their own.
        let lines = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine(strippingNewline: true) { continuation.yield(line) }
                continuation.finish()
            }
        }
        #endif
        for try await line in lines {
            guard let data = line.data(using: .utf8), let message = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                send(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            if let reply = await server.handle(message) { send(reply) }
        }
        await server.session.close()
    }

    func send(_ value: JSONValue) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}

struct ToolError: Error { let message: String }

final class MCPServer: @unchecked Sendable {
    let session: Session
    let common: Common
    var store: Store { session.store }
    var engine: SyncEngine { session.engine }

    init(session: Session, common: Common) {
        self.session = session
        self.common = common
    }

    /// Only an agent has a work queue (work_queue, claim), as on the server.
    var isAgent: Bool {
        guard let me = try? store.currentUserID(), let user = try? store.fetch(UserRecord.self, id: me) else { return false }
        return user.isAgent
    }

    /// Whether lists have chats, as the server last said.
    var chatsOn: Bool { (try? store.listChatOn()) ?? false }

    /// Handles one JSON-RPC message; nil for notifications.
    func handle(_ message: JSONValue) async -> JSONValue? {
        let id = message["id"]
        let method = message["method"]?.stringValue ?? ""
        guard let id else { return nil }  // a notification (e.g. notifications/initialized)
        func result(_ r: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": r] }
        switch method {
        case "initialize":
            let requested = message["params"]?["protocolVersion"]?.stringValue ?? "2025-06-18"
            return result([
                "protocolVersion": .string(requested),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "wxnderlist", "version": .string(WxVersion.number)],
                "instructions": .string(MCPInstructions.text(chats: chatsOn)),
            ])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["tools": .array(MCPTools.offered(toAgent: isAgent, chats: chatsOn).map(\.definition))])
        case "tools/call":
            let name = message["params"]?["name"]?.stringValue ?? ""
            let args = message["params"]?["arguments"]?.objectValue ?? [:]
            if name == "file" {
                // What the file is, then its contents as MCP content (MCPFile), as the server answers.
                do {
                    let (value, blocks) = try await file(args["file"]?.stringValue ?? "")
                    let data = try JSONEncoder.pretty.encode(value)
                    return result(["content": .array([["type": "text", "text": .string(String(decoding: data, as: UTF8.self))]] + blocks), "structuredContent": value, "isError": false])
                } catch {
                    return result(["content": [["type": "text", "text": .string(Self.describe(error))]], "isError": true])
                }
            }
            do {
                let output = try await call(name, args)
                let data = try JSONEncoder.pretty.encode(output)
                // Text for the model, and the same as structured content (which must be an object).
                let structured: JSONValue = if case .object = output { output } else { ["results": output] }
                return result(["content": [["type": "text", "text": .string(String(decoding: data, as: UTF8.self))]], "structuredContent": structured, "isError": false])
            } catch {
                return result(["content": [["type": "text", "text": .string(Self.describe(error))]], "isError": true])
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Method not found: \(method)")]]
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case let e as ToolError: e.message
        case let e as MCPError: e.message
        case let e as CLIError: e.description
        case let e as ApiError: "The server refused (\(e.status)): \(e.body)"
        case SyncEngine.EngineError.offline: "That needs the server, and this device is offline."
        case SyncEngine.EngineError.notFound(let id): "Not found: \(id)"
        default: unreachable(error) ?? "\(error)"
        }
    }

    // MARK: Tools

    /// Runs a tool. Writes sync afterwards, and the answer is read after that,
    /// so it carries the server's times (created_at, updated_at) when online.
    func call(_ name: String, _ a: [String: JSONValue]) async throws -> JSONValue {
        guard let tool = MCPTools.all.first(where: { $0.name == name }) else { throw ToolError(message: "Unknown tool \(name)") }
        try? await session.sync(common)
        let answer = try await perform(name, a)
        if !tool.readOnly {
            do { try await session.sync(common) } catch {
                return ["result": try answer(try MCPAnswers(store: store)), "note": .string("Saved on this device; it will sync later (\(Self.describe(error))).")]
            }
        }
        return try answer(try MCPAnswers(store: store))
    }

    typealias Answer = (MCPAnswers) throws -> JSONValue

    /// The file tool: a file in a list you're in, read from the server (wx mcp keeps no bytes).
    func file(_ id: String) async throws -> (JSONValue, [JSONValue]) {
        try? await session.sync(common)
        guard !id.isEmpty, let f = try store.fetch(FileRecord.self, id: id) else { throw ToolError(message: "No file \"\(id)\"") }
        guard f.state == "ready" else { throw ToolError(message: "\"\(f.name)\" hasn't finished uploading yet.") }
        var value = MCPFile.value(f)
        if MCPFile.linksInstead(f) {
            value["download_url"] = .string(try await engine.downloadURL(file: f.id).absoluteString)
            value["download_url_expires_in_seconds"] = 3600
            return (.object(value), [])
        }
        return (.object(value), [MCPFile.block(f, try await engine.fileData(f))])
    }

    func needsChats() throws {
        if !chatsOn { throw ToolError(message: "This server has no chats in lists.") }
    }

    func perform(_ name: String, _ a: [String: JSONValue]) async throws -> Answer {
        func arg(_ key: String) throws -> String {
            guard let v = a[key]?.stringValue, !v.isEmpty else { throw ToolError(message: "Missing \"\(key)\"") }
            return v
        }
        func reread(_ task: TaskRecord) throws -> TaskRecord { try store.fetch(TaskRecord.self, id: task.id) ?? task }

        switch name {
        case "lists":
            return { try $0.lists() }

        case "list":
            let list = try session.list(try arg("list"))
            return { try $0.listDetail(try self.store.fetch(ListRecord.self, id: list.id) ?? list) }

        case "tasks":
            let query = try arg("list")
            let tasks: [TaskRecord]
            if let kind = Store.SmartList(rawValue: query.lowercased()) {
                tasks = try store.smartList(kind)
            } else {
                let withCompleted = a["include_completed"]?.boolValue ?? false
                tasks = try store.sortedTasks(inList: try session.list(query).id).filter { withCompleted || !$0.completed }
            }
            let offset = max(a["offset"]?.intValue ?? 0, 0)
            let page = Array(tasks.dropFirst(offset).prefix(MCPTools.clamp(a["limit"], MCPTools.page, MCPTools.maxPage)))
            return { .array(try $0.tasks(page)) }

        case "task":
            let task = try session.task(try arg("task"))
            return { try $0.detail(task) }

        case "search":
            let listID = try a["list_id"]?.stringValue.map { try session.list($0).id }
            let tasks = try MCPAnswers(store: store).search(a, listID: listID)
            return { .array(try $0.tasks(tasks)) }

        case "tags":
            let tags = try store.tags()
            return { _ in ["tags": .array(tags.map(JSONValue.string))] }

        case "invitations":
            return { ["invitations": .array(try $0.invitations())] }

        case "accept_invitation", "decline_invitation":
            // The apps' own Accept and Decline: set my membership accepted, or remove it.
            let id = try arg("invitation")
            guard let invitation = try MCPAnswers(store: store).invitations().first(where: { $0["id"]?.stringValue == id }) else {
                throw ToolError(message: "No invitation \(id) (see invitations).")
            }
            let accept = name == "accept_invitation"
            switch (invitation["kind"]?.stringValue, accept) {
            case ("folder", true): try await engine.acceptFolderInvite(membershipID: id)
            case ("folder", false): try await engine.removeFolderMembership(id)
            case (_, true): try await engine.acceptInvite(membershipID: id)
            case (_, false): try await engine.removeMembership(id)
            }
            return { _ in [accept ? "accepted" : "declined": invitation] }

        case "activity":
            let limit = MCPTools.clamp(a["limit"], MCPTools.activity, MCPTools.maxActivity)
            let entries: [JSONValue]
            if let ref = a["task"]?.stringValue {
                entries = try await engine.historyObjects(task: try session.task(ref).id)
            } else if let ref = a["list"]?.stringValue {
                entries = try await engine.historyObjects(list: try session.list(ref).id)
            } else {
                throw ToolError(message: "Give task or list.")
            }
            return { _ in MCPAnswers.activity(entries, limit: limit) }

        case "add_task" where a["titles"]?.arrayValue?.isEmpty == false:
            // Several at once, in order (each after the last, whatever the top/bottom setting).
            let listID = try session.list(try arg("list")).id
            var added: [TaskRecord] = []
            for title in a["titles"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                added.append(try await add(title, listID: listID, literal: a["literal"]?.boolValue == true, atTop: false))
            }
            return { answers in ["added": .array(try answers.tasks(try added.map(reread)))] }

        case "add_task":
            let task = try await add(try arg("title"), listID: try session.list(try arg("list")).id, literal: a["literal"]?.boolValue == true, atTop: nil)
            return { ["added": try $0.task(try reread(task))] }

        case "update_task":
            let t = try session.task(try arg("task"))
            if a["before"] != nil && a["after"] != nil { throw ToolError(message: "Give before or after.") }
            if let at = a["reminder"]?.stringValue, at != "none", MCPAnswers.iso(at) == .null {
                throw ToolError(message: "Give an ISO 8601 reminder with time zone or none.")
            }
            var recurrence: When.Repeat?
            if let rep = a["repeat"]?.stringValue {
                guard let parsed = When.Repeat.parse(rep) else {
                    throw ToolError(message: "repeat must be day, week, month or year, optionally :N (1 to 99), weekly days like week:mon,thu or week:2:mon,thu, or none")
                }
                recurrence = parsed
            }
            let from = a["repeat_from"]?.stringValue
            if let from, from != "due", from != "completion" { throw ToolError(message: "repeat_from must be due or completion") }
            let title = a["title"]?.stringValue, due = a["due_date"]?.stringValue, starred = a["starred"]?.boolValue
            let finalRecurrence = recurrence
            if title != nil || due != nil || starred != nil || finalRecurrence != nil || from != nil {
                try await engine.updateTask(t.id) { r in
                    if let title { r.title = title }
                    if let due { r.dueDate = due == "none" ? nil : due }
                    if let starred { r.starred = starred }
                    if let finalRecurrence {
                        r.recurrenceType = finalRecurrence.type
                        r.recurrenceInterval = finalRecurrence.interval
                        r.recurrenceDays = finalRecurrence.days
                    }
                    if let from { r.recurrenceFrom = from == "completion" ? TaskRecord.fromCompletion : nil }
                    if r.recurrenceType == nil { r.recurrenceFrom = nil }
                }
            }
            if let completed = a["completed"]?.boolValue { try await engine.completeTask(t.id, completed) }
            if let list = a["list"]?.stringValue { try await engine.moveTask(t.id, toList: try session.list(list).id) }
            if let ref = a["assignee"]?.stringValue {
                let assignee: String?
                if ref == "none" || ref.isEmpty {
                    assignee = nil
                } else {
                    let wanted = ref.hasPrefix("@") ? String(ref.dropFirst()) : ref
                    let members = try MCPAnswers(store: store).memberUsers(ofList: reread(t).listID)
                    // "me": whoever is signed in (a person, or an agent as itself), on the list like anyone (the server's too).
                    let me = wanted.caseInsensitiveCompare("me") == .orderedSame ? session.profile.userID : nil
                    var matches = members.filter { $0.id == ref || $0.id == me || (me == nil && $0.name.caseInsensitiveCompare(wanted) == .orderedSame) }
                    if matches.isEmpty { matches = members.filter { $0.name.split(separator: " ").first.map(String.init)?.caseInsensitiveCompare(wanted) == .orderedSame } }
                    guard matches.count == 1 else { throw ToolError(message: matches.isEmpty ? "No member of this list called \"\(ref)\"" : "\"\(ref)\" matches \(matches.count) members; use their full name") }
                    assignee = matches[0].id
                }
                try await engine.updateTask(t.id) { $0.assigneeID = assignee }
            }
            if let at = a["reminder"]?.stringValue {
                if at == "none" { try await engine.clearReminder(task: t.id) }
                else { try await engine.setReminder(task: t.id, at: at) }
            }
            if let id = a["before"]?.stringValue { try await engine.reorderTask(t.id, .before(id)) }
            if let id = a["after"]?.stringValue { try await engine.reorderTask(t.id, .after(id)) }
            return { ["updated": try $0.task(try reread(t))] }

        case "update_list":
            let list = try session.list(try arg("list"))
            if let folder = a["folder"]?.stringValue {
                if folder == "none" {
                    if list.sharedFolderID != nil { try await engine.moveList(list.id, toSharedFolder: nil) }
                    else { try await engine.placeList(list.id, inPrivateFolder: nil) }
                } else {
                    switch try session.folder(folder) {
                    case .privateFolder(let f): try await engine.placeList(list.id, inPrivateFolder: f.id)
                    case .sharedFolder(let f): try await engine.moveList(list.id, toSharedFolder: f.id)
                    }
                }
            }
            if let title = a["title"]?.stringValue { try await engine.renameList(list.id, title: title) }
            return { _ in ["updated": .string(list.id)] }
        case "delete_list":
            let id = try session.list(try arg("list")).id
            try await engine.deleteList(id)
            return { _ in ["deleted": .string(id)] }
        case "create_folder":
            let title = try arg("title")
            let id: String
            if a["shared"]?.boolValue == true { id = try await engine.createSharedFolder(title: title).id }
            else { id = try await engine.createPrivateFolder(title: title).id }
            return { _ in ["folder": .string(id)] }
        case "invite", "remove_member", "set_role":
            guard (a["folder"] == nil) != (a["list"] == nil) else { throw ToolError(message: "Give a list or a shared folder.") }
            let role = name == "set_role" ? try arg("role") : a["role"]?.stringValue ?? "editor"
            let id: String
            if let folder = a["folder"]?.stringValue {
                if name == "invite" {
                    switch try await engine.inviteToFolder(email: arg("email"), folderID: folder, role: role) {
                    case .member(let m): id = m.id
                    case .emailed(let address): return { _ in ["emailed": .string(address)] }
                    }
                }
                else {
                    let user = try arg("user")
                    guard let m = try store.memberships(ofFolder: folder).first(where: { $0.userID == user }) else { throw ToolError(message: "No such member.") }
                    id = m.id
                    if name == "set_role" { try await engine.setRole(folderMembership: id, role: role) }
                    else { try await engine.removeFolderMembership(id) }
                }
            } else {
                let list = try session.list(try arg("list"))
                guard list.sharedFolderID == nil else { throw ToolError(message: "Manage members on the shared folder instead.") }
                if name == "invite" {
                    switch try await engine.invite(email: arg("email"), toList: list.id, role: role) {
                    case .member(let m): id = m.id
                    case .emailed(let address): return { _ in ["emailed": .string(address)] }
                    }
                }
                else {
                    let user = try arg("user")
                    guard let m = try store.memberships(ofList: list.id).first(where: { $0.userID == user }) else { throw ToolError(message: "No such member.") }
                    id = m.id
                    if name == "set_role" { try await engine.setRole(listMembership: id, role: role) }
                    else { try await engine.removeMembership(id) }
                }
            }
            return { _ in ["membership": .string(id)] }
        case "update_comment", "delete_comment":
            let id = try arg("comment")
            guard try store.fetch(CommentRecord.self, id: id)?.authorID == session.profile.userID else { throw ToolError(message: "Choose one of your own comments.") }
            if name == "update_comment" {
                try await engine.editComment(id, text: arg("text"))
                return { _ in ["updated": .string(id)] }
            }
            try await engine.deleteComment(id)
            return { _ in ["deleted": .string(id)] }
        case "chat":
            try needsChats()
            let list = try session.list(try arg("list"))
            let limit = MCPTools.clamp(a["limit"], MCPTools.messages, MCPTools.maxMessages)
            return { try $0.chat(list, limit: limit, before: a["before"]?.stringValue) }
        case "message":
            try needsChats()
            let list = try session.list(try arg("list")), answers = a["answers"]?.stringValue
            if let answers, try store.fetch(MessageRecord.self, id: answers)?.listID != list.id {
                throw ToolError(message: "No message \(answers) in this list's chat (answers takes a message's id).")
            }
            let message = try await engine.addMessage(toList: list.id, text: try arg("text"), answers: answers)
            return { ["added_message": .string(message.id), "message": $0.message(try self.store.fetch(MessageRecord.self, id: message.id) ?? message)] }
        case "update_message", "delete_message":
            try needsChats()
            let id = try arg("message")
            guard try store.fetch(MessageRecord.self, id: id)?.authorID == session.profile.userID else { throw ToolError(message: "Choose one of your own messages.") }
            if name == "update_message" {
                try await engine.editMessage(id, text: arg("text"))
                return { _ in ["updated": .string(id)] }
            }
            try await engine.deleteMessage(id)
            return { _ in ["deleted": .string(id)] }
        case "delete_link", "delete_file":
            let id = try arg(name == "delete_link" ? "link" : "file")
            if name == "delete_link" { try await engine.deleteLink(id) }
            else { try await engine.deleteFile(id) }
            return { _ in ["deleted": .string(id)] }
        case "attach_file":
            guard !session.profile.offline else { throw ToolError(message: "Uploads require a connection.") }
            var args = a
            if a["file"] == nil { args["task"] = .string(try session.task(try arg("task")).id) }
            let result = try await session.transport.request("POST", "/mcp_attachment", .object(args))
            return { _ in result }

        case "delete_task":
            let t = try session.task(try arg("task"))
            try await engine.deleteTask(t.id)
            return { _ in ["deleted": .string(t.title)] }

        case "trash":
            let limit = MCPTools.clamp(a["limit"], MCPTools.page, MCPTools.maxPage)
            return { ["trash": .array(Array(try $0.trash().prefix(limit)))] }

        case "put_back":
            let id = try arg("item")
            guard let item = try MCPAnswers(store: store).trash().first(where: { $0["id"]?.stringValue == id }) else {
                throw ToolError(message: "Nothing in the Trash with the id \(id) (see trash).")
            }
            guard item["can_put_back"] == true else { throw ToolError(message: "You can't do that on this list.") }
            try await engine.putBack(id)
            return { _ in ["put_back": item] }

        case "create_list":
            let title = try arg("title")
            // An agent's list with no `for` is for its own person: one only the agent could
            // see would never show in anyone's sidebar (the server does the same).
            let me = (try? store.me()) ?? nil
            let forWhom = a["for"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? (me?.isAgent == true ? me?.ownerID : nil)
            if let person = forWhom {
                let made = try await engine.makeListFor(person: person, title: title)
                return { answers in
                    guard let list = try self.store.fetch(ListRecord.self, id: made.listID), case .object(var o) = try answers.list(list) else {
                        var created: [String: JSONValue] = ["id": .string(made.listID), "title": .string(title), "for": .string(made.person)]
                        if made.invited { created["invited"] = .bool(true) }
                        return ["created": .object(created)]
                    }
                    o["for"] = .string(made.person)
                    // Someone other than the agent's person accepts it first (the server's answer too).
                    if made.invited { o["invited"] = .bool(true) }
                    return ["created": .object(o)]
                }
            }
            let list = try await engine.createList(title: title)
            return { ["created": try $0.list(try self.store.fetch(ListRecord.self, id: list.id) ?? list)] }

        case "add_item":
            let list = try session.list(try arg("list"))
            // "note" is what a page item was called (a client may still have the old tool list).
            let kind = try arg("kind") == "note" ? "page" : try arg("kind")
            guard kind == "page" || kind == "link" else { throw ToolError(message: "kind is page or link; a to-do is add_task.") }
            if kind == "link", a["url"]?.stringValue == nil { throw ToolError(message: "A link needs its url.") }
            let task = try await engine.createTask(listID: list.id, title: try arg("title"))
            if kind == "page" {
                try await engine.updateTask(task.id) { $0.kind = .page }
                // A page item's text is its page, written as write_page writes it (Markdown).
                if let text = a["text"]?.stringValue, !text.isEmpty { try await engine.writeAtEndOfPage(taskID: task.id, text: text) }
            } else {
                let url = try arg("url")
                try await engine.updateTask(task.id) { r in
                    r.kind = .link
                    r.url = url
                }
            }
            return { ["added": try $0.task(try reread(task))] }

        case "add_link":
            let link = try await engine.addLink(to: try session.task(try arg("task")).id, url: try arg("url"), title: a["title"]?.stringValue)
            return { ["added_link": .string(link.id), "link": $0.link(try self.store.fetch(LinkRecord.self, id: link.id) ?? link)] }

        case "work_queue", "inbox": // "inbox": its older name
            guard isAgent else { throw ToolError(message: "Only an agent has a work queue. Use an agent's MCP URL (Settings ▸ Agents).") }
            let items = try await engine.agentWorkQueue("me")
            return { answers in
                var value: [String: JSONValue] = ["waiting": .array(try items.tasks.map(answers.workItem))]
                if let chat = items.chat { value["chat"] = .array(chat.map(answers.chatItem)) }
                return .object(value)
            }

        case "claim":
            guard isAgent else { throw ToolError(message: "Only an agent claims work.") }
            if let id = a["message"]?.stringValue {
                let text = try store.fetch(MessageRecord.self, id: id)?.text ?? id
                do {
                    guard case .claimed = try await engine.pickUp(message: id) else { throw ToolError(message: "Someone else has already started this one; leave it.") }
                } catch let error as ApiError where error.status == 422 {
                    throw ToolError(message: "That message isn't waiting for you (see chat in the work queue).")
                }
                return { _ in ["claimed": .string(text)] }
            }
            guard a["task"] != nil, a["trigger"] != nil else { throw ToolError(message: "Give task and trigger, or message.") }
            let t = try session.task(try arg("task"))
            let trigger = try arg("trigger")
            guard let item = try await engine.agentWorkQueue("me").tasks.first(where: { $0.taskID == t.id && $0.trigger == trigger }) else {
                throw ToolError(message: "That isn't waiting for you (check the work queue for its trigger).")
            }
            switch try await engine.claimAgentWork("me", item: item, runner: "mcp", sessionURL: a["session_url"]?.stringValue) {
            case .claimed: return { _ in ["claimed": .string(t.title)] }
            case .taken: throw ToolError(message: "Someone else has already started this one; leave it.")
            }

        case "write_page":
            let task = try session.task(try arg("task"))
            try await engine.writeAtEndOfPage(taskID: task.id, text: try arg("text"))
            return { answers in
                guard let page = try self.store.page(forTask: task.id) else { throw ToolError(message: "Nothing to write.") }
                return answers.page(page)
            }

        case "replace_in_page":
            let task = try session.task(try arg("task"))
            guard let old = a["old"]?.stringValue else { throw ToolError(message: "Missing \"old\"") }
            guard let new = a["new"]?.stringValue else { throw ToolError(message: "Missing \"new\"") }
            let edits: [PageEdit]
            do { edits = try PageText.replacing(old, with: new, in: try store.page(forTask: task.id)?.blocks ?? []) } catch let error as PageReplaceError { throw ToolError(message: error.description) }
            try await engine.editPage(taskID: task.id, edits)
            return { answers in
                guard let page = try self.store.page(forTask: task.id) else { throw ToolError(message: "Nothing to write.") }
                return answers.page(page)
            }

        case "comment":
            let comment = try await engine.addComment(to: try session.task(try arg("task")).id, text: try arg("text"))
            return { ["added_comment": .string(comment.id), "comment": $0.comment(try self.store.fetch(CommentRecord.self, id: comment.id) ?? comment)] }

        case "add_subtask":
            let s = try await engine.addSubtaskOnPage(to: try session.task(try arg("task")).id, title: try arg("title"))
            return { ["added_subtask": $0.subtask(try self.store.fetch(SubtaskRecord.self, id: s.id) ?? s)] }

        case "update_subtask":
            let id = try arg("subtask")
            guard try store.fetch(SubtaskRecord.self, id: id) != nil else { throw ToolError(message: "No subtask \(id)") }
            if let title = a["title"]?.stringValue { try await engine.renameSubtask(id, title: title) }
            if let done = a["completed"]?.boolValue { try await engine.setSubtask(id, completed: done) }
            return { answers in
                guard let s = try self.store.fetch(SubtaskRecord.self, id: id) else { throw ToolError(message: "No subtask \(id)") }
                return ["updated_subtask": answers.subtask(s)]
            }

        case "delete_subtask":
            let id = try arg("subtask")
            try await engine.deleteSubtask(id)
            return { _ in ["deleted_subtask": .string(id)] }

        default:
            throw ToolError(message: "Unknown tool \(name)")
        }
    }

    /// Adds a to-do from a title read like quick add (unless literal): due date, repeat, star, reminder.
    /// `atTop` nil: where the user's setting puts new to-dos.
    func add(_ title: String, listID: String, literal: Bool, atTop: Bool?) async throws -> TaskRecord {
        let parsed = literal ? QuickAdd(title: title) : QuickAdd.parse(title)
        let task =
            if let atTop { try await engine.createTask(listID: listID, title: parsed.title, starred: parsed.starred, dueDate: parsed.dueDate, atTop: atTop) }
            else { try await engine.createTask(listID: listID, title: parsed.title, starred: parsed.starred, dueDate: parsed.dueDate) }
        if let type = parsed.recurrenceType {
            try await engine.updateTask(task.id) { r in
                r.recurrenceType = type
                r.recurrenceInterval = parsed.recurrenceInterval
                r.recurrenceDays = type == "week" ? parsed.recurrenceDays : nil
            }
        }
        if let at = parsed.remindAt { try await engine.setReminder(task: task.id, at: at) }
        return task
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }
}
