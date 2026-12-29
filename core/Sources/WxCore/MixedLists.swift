import Foundation
import GRDB

/// Two items linked ("related"). The link belongs to the list of the item it
/// was made on (`taskID`, `listID`) and syncs with that list. The other item
/// may be in another list (`otherListID`: where it was when linked), one the
/// person making the link could see then. Only ids are kept, never a title:
/// each device finds the other item in its own store (`Store.relatedItems`).
public struct ItemLinkRecord: SyncRecord {
    public static let entityType = EntityType.itemLink
    public static let databaseTableName = "item_links"
    public static let editableFields: [String] = []
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var taskID: String
    public var otherTaskID: String
    public var listID: String
    /// The other item's list when it was linked (the server sets it). Nil on
    /// links saved before links could cross lists: those are in the same list.
    public var otherListID: String?
    public var createdByID: String?

    public init(id: String, revision: Int, taskID: String, otherTaskID: String, listID: String, otherListID: String? = nil, createdByID: String?) {
        self.id = id
        self.revision = revision
        self.taskID = taskID
        self.otherTaskID = otherTaskID
        self.listID = listID
        self.otherListID = otherListID
        self.createdByID = createdByID
    }

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision
        case taskID = "task_id"
        case otherTaskID = "other_task_id"
        case listID = "list_id"
        case otherListID = "other_list_id"
        case createdByID = "created_by_id"
    }
}

/// An item linked to another, as this device can see it (`Store.relatedItems`).
public struct RelatedItem: Sendable {
    public enum State: String, Sendable {
        /// The other item is here: in this list, or another list you can open.
        case linked
        /// It's in a list you can't open: the link shows, never what it's to.
        case unavailable
        /// It was in a list you can open and isn't there any more.
        case gone
    }

    public var link: ItemLinkRecord
    /// The other item (nil unless `linked`).
    public var item: TaskRecord?
    /// The other item's list when it's in another list (nil in the same list).
    public var list: ListRecord?
    public var state: State
    /// A link made on an item in another list, to this one: "Linked from <item> in <list>".
    public var isFrom: Bool

    /// What a row says when the item can't be shown.
    public static let unavailableText = "An item in a list you can't see"
    public static let goneText = "An item that's no longer available"

    /// The row's text: the item's title, or what's known about it.
    public var title: String {
        switch state {
        case .linked: item?.title ?? ""
        case .unavailable: Self.unavailableText
        case .gone: Self.goneText
        }
    }
}

/// What "Link an Item" offers (`Store.linkCandidates`).
public struct LinkCandidates: Sendable {
    /// Items, with their list when it isn't the to-do's own: this list's first.
    public var items: [(item: TaskRecord, list: ListRecord?)]
    /// The to-do's list is yours alone (your Inbox, or no one else in it and not
    /// in a shared folder): every list is searched at once.
    public var isPrivate: Bool
    /// Other lists are in `items` (private, or "Other lists" was chosen).
    public var everywhere: Bool

    public init(items: [(item: TaskRecord, list: ListRecord?)], isPrivate: Bool, everywhere: Bool) {
        self.items = items
        self.isPrivate = isPrivate
        self.everywhere = everywhere
    }

    /// Said under a shared list's search, with its "Other lists" button.
    public static let otherListsNote = "People in this list who can't see the other list will see that there's a link, not what it's to."
}

/// Smart add in a mixed list (fixtures/mixed_add.json, shared with the
/// server's Wx.MixedAdd): "/todo" at the start makes a to-do of the rest, whatever
/// it holds (new lines become spaces). "page:" or "/page" at the start makes a page item (kind
/// page): all of the rest is its title, unless a ";" or a new line splits it, and
/// then what's after is its page's text. Text on several lines is a page item too
/// (a to-do's title is one line), split at the first new line. Nothing is cut or
/// guessed. A URL at the start or end becomes a link titled by the words beside it,
/// a standalone "!" stars it, anything else is a to-do read by QuickAdd, however long.
public struct MixedAdd: Sendable {
    public var kind: TaskRecord.Kind
    public var title: String
    public var url: String?
    /// A page item's page text, after the split (nil: none).
    public var page: String?
    public var starred: Bool
    /// For a to-do: its dates, reminder and repeat.
    public var quick: QuickAdd?

    /// The title and page text of a page item: split at the first `separators`
    /// character (";" and a new line after "page:"; only a new line otherwise),
    /// each trimmed. No title before it: the page text is the title.
    public static func split(_ text: String, at separators: Set<Character>) -> (title: String, page: String?) {
        guard let cut = text.firstIndex(where: { separators.contains($0) }) else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let title = text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        let page = text[text.index(after: cut)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return (page, nil) }
        return (title, page.isEmpty ? nil : page)
    }

    public static func parse(_ input: String, now: Date = Date(), timeZone: TimeZone = .current, dates: QuickAdd.Dates = .read,
                             languages: [String] = Locale.preferredLanguages) -> MixedAdd {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var starred = false
        if text == "!" || text.hasPrefix("! ") { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces); starred = true }
        if text.hasSuffix(" !") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces); starred = true }

        if let rest = prefix("/todo", of: text), !rest.isEmpty {
            let quick = QuickAdd.reading(rest.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                                         dates: dates, now: now, timeZone: timeZone, languages: languages)
            return MixedAdd(kind: .todo, title: quick.title, url: nil, page: nil, starred: starred || quick.starred, quick: quick)
        }
        if let rest = pagePrefix(text), !rest.isEmpty {
            let (title, page) = split(rest, at: [";", "\n"])
            return MixedAdd(kind: .page, title: title, url: nil, page: page, starred: starred, quick: nil)
        }
        if text.contains("\n") {
            let (title, page) = split(text, at: ["\n"])
            return MixedAdd(kind: .page, title: title, url: nil, page: page, starred: starred, quick: nil)
        }
        if let range = text.range(of: #"https?://\S+"#, options: .regularExpression),
           range.lowerBound == text.startIndex || range.upperBound == text.endIndex {
            let url = String(text[range])
            var rest = text
            rest.removeSubrange(range)
            rest = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return MixedAdd(kind: .link, title: rest.isEmpty ? host(url) : rest, url: url, page: nil, starred: starred, quick: nil)
        }
        let quick = QuickAdd.reading(text, dates: dates, now: now, timeZone: timeZone, languages: languages)
        return MixedAdd(kind: .todo, title: quick.title, url: nil, page: nil, starred: starred || quick.starred, quick: quick)
    }

    /// The address the add field shows a preview card for while it's typed (before adding):
    /// what adding would make a link of (an http(s) address at the start or end).
    public static func previewAddress(_ input: String) -> String? {
        let parsed = parse(input, dates: .tapped(nil))
        guard parsed.kind == .link, let url = parsed.url, URL(string: url)?.host() != nil else { return nil }
        return url
    }

    /// What follows "page:" or "/page" (then a space, a colon, a new line or nothing), any case
    /// (a line break right after it goes with it: it doesn't split).
    static func pagePrefix(_ text: String) -> String? {
        if text.lowercased().hasPrefix("page:") { return text.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines) }
        return prefix("/page", of: text)
    }

    /// What follows a command such as "/page" (then a space, a colon, a new line or nothing), any case.
    static func prefix(_ command: String, of text: String) -> String? {
        let rest = text.dropFirst(command.count)
        guard text.lowercased().hasPrefix(command), rest.first.map({ $0 == " " || $0 == ":" || $0 == "\n" }) ?? true else { return nil }
        return String(rest.drop(while: { $0 == ":" })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func host(_ url: String) -> String {
        guard let range = url.range(of: #"^https?://[^/?#]+"#, options: .regularExpression) else { return url }
        var host = String(url[range])
        host = host.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension Store {
    /// Rows saved before mixed lists have no kind or mixed flag (the walk only
    /// refetches what changed): fill them in with what unset means.
    static func registerKindBackfillMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v14 kind and mixed backfill") { db in
            try db.execute(sql: "UPDATE tasks SET kind = 'todo' WHERE kind IS NULL")
            try db.execute(sql: "UPDATE lists SET mixed = 0 WHERE mixed IS NULL")
        }
    }

    /// A note item is a page item now: rows saved as "note" say "page" (the
    /// server rewrote its own the same way, without new revisions).
    static func registerPageKindMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v23 note kind is page") { db in
            try db.execute(sql: "UPDATE tasks SET kind = 'page' WHERE kind = 'note'")
            // The copies three-way merges start from, so a merge doesn't see a change nobody made.
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.kind', 'page') WHERE json_extract(json, '$.kind') = 'note'")
        }
    }

    static func registerMixedListsMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v10 mixed lists") { db in
            try db.alter(table: "lists") { t in t.add(column: "mixed", .boolean) }
            try db.alter(table: "tasks") { t in
                t.add(column: "kind", .text)
                t.add(column: "url", .text)
            }
            try db.create(table: "item_links") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("other_task_id", .text).notNull().indexed()
                t.column("list_id", .text).notNull().indexed()
                t.column("created_by_id", .text)
            }
        }
    }

    static func registerItemLinkOtherListMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v21 item links to other lists") { db in
            try db.alter(table: "item_links") { t in t.add(column: "other_list_id", .text) }
        }
    }

    /// Items linked to this one that are here to show (either way round), with their
    /// links: `relatedItems(to:)` less the ones that can't be shown.
    public func linkedItems(to taskID: String) throws -> [(link: ItemLinkRecord, item: TaskRecord)] {
        try relatedItems(to: taskID).compactMap { r in r.item.map { (r.link, $0) } }
    }

    /// Items linked to this one, as this device can see them, in the order they were linked.
    ///
    /// A link made on this item shows: its item when it's here (in this list, or
    /// another list you've accepted); "in a list you can't see" when it isn't
    /// (never its title, even if an invitation brought its list down); "no longer
    /// available" when it was in a list you can open and isn't there. A link in
    /// this list whose item went away doesn't show, as always.
    ///
    /// A link made on another item, to this one, shows only if that item is in a
    /// list you can open (its link lives there): from this list, the same as one
    /// made here (links in a list are two-way); from another list, "Linked from".
    public func relatedItems(to taskID: String) throws -> [RelatedItem] {
        guard let me = try fetch(TaskRecord.self, id: taskID) else { return [] }
        let open = Dictionary(try lists().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func canOpen(_ listID: String) -> Bool { listID == me.listID || open[listID] != nil }
        return try read { db in
            // SQL, not GRDB's expressions: in a Debug build those take 20 KB of stack a level, and the iPhone
            // reads this deep inside a screen being drawn (the main thread has 1 MB).
            let links = try ItemLinkRecord.filter(sql: "task_id = ? OR other_task_id = ?", arguments: [taskID, taskID]).order(sql: "id").fetchAll(db)
            return try links.compactMap { link -> RelatedItem? in
                if link.taskID == taskID {
                    if let other = try TaskRecord.fetchOne(db, key: link.otherTaskID) {
                        guard canOpen(other.listID) else { return RelatedItem(link: link, item: nil, list: nil, state: .unavailable, isFrom: false) }
                        return RelatedItem(link: link, item: other, list: other.listID == me.listID ? nil : open[other.listID], state: .linked, isFrom: false)
                    }
                    let was = link.otherListID ?? link.listID
                    if was == link.listID || was == me.listID { return nil }
                    return RelatedItem(link: link, item: nil, list: nil, state: open[was] != nil ? .gone : .unavailable, isFrom: false)
                }
                guard let source = try TaskRecord.fetchOne(db, key: link.taskID), canOpen(source.listID) else { return nil }
                if source.listID == me.listID { return RelatedItem(link: link, item: source, list: nil, state: .linked, isFrom: false) }
                return RelatedItem(link: link, item: source, list: open[source.listID], state: .linked, isFrom: true)
            }
        }
    }

    /// Whether a list is yours alone: your Inbox, or not in a shared folder and no
    /// one else in it (your own agents don't count, as for the shared mark).
    public func isPrivateToMe(_ listID: String) throws -> Bool {
        guard let list = try fetch(ListRecord.self, id: listID) else { return false }
        if list.isInbox { return true }
        guard list.sharedFolderID == nil else { return false }
        return (try memberCounts()[listID] ?? 1) <= 1
    }

    /// Whether `linkCandidates` in every list would find anything, without reading them all.
    public func hasLinkCandidates(for taskID: String) throws -> Bool {
        guard let task = try fetch(TaskRecord.self, id: taskID) else { return false }
        let linked = Set(try relatedItems(to: taskID).compactMap { $0.item?.id }).union([taskID])
        let lists = Set(try lists().map(\.id)).union([task.listID])
        func marks(_ count: Int) -> String { Array(repeating: "?", count: count).joined(separator: ", ") }
        return try read { db in
            try TaskRecord.filter(sql: "list_id IN (\(marks(lists.count))) AND completed = 0 AND id NOT IN (\(marks(linked.count)))",
                                  arguments: StatementArguments(Array(lists) + Array(linked))).limit(1).fetchOne(db) != nil
        }
    }

    /// What a to-do can be linked to ("Link an Item"): open items that aren't it
    /// and aren't linked to it yet. Its own list's items, then (when its list is
    /// yours alone, or `otherLists`) the open items in every other list you can
    /// open, each with its list. Newest first (ids are UUIDv7); with a query,
    /// titles starting with it first, then titles containing it, then items
    /// whose notes or comments match (local search), and within each this list first.
    public func linkCandidates(for taskID: String, matching query: String = "", otherLists: Bool = false) throws -> LinkCandidates {
        guard let task = try fetch(TaskRecord.self, id: taskID) else { return LinkCandidates(items: [], isPrivate: false, everywhere: false) }
        let isPrivate = try isPrivateToMe(task.listID)
        let everywhere = isPrivate || otherLists
        let linked = Set(try relatedItems(to: taskID).compactMap { $0.item?.id })
        let others = everywhere ? try lists().filter { $0.id != task.listID } : []
        let byID = Dictionary(others.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let all = try read { db in
            try TaskRecord.filter(([task.listID] + others.map(\.id)).contains(Column("list_id")) && Column("completed") == false).fetchAll(db)
        }
        let items = all.filter { $0.id != taskID && !linked.contains($0.id) }.sorted { $0.id > $1.id }
        func here(_ item: TaskRecord) -> Int { item.listID == task.listID ? 0 : 1 }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ranked: [TaskRecord]
        if q.isEmpty {
            ranked = items.enumerated().sorted { (here($0.element), $0.offset) < (here($1.element), $1.offset) }.map(\.element)
        } else {
            let found = Set(try search(q, limit: 200).map(\.task.id))
            let typed = q.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            func rank(_ item: TaskRecord) -> Int? {
                let title = item.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                if title.hasPrefix(typed) { return 0 }
                if title.contains(typed) { return 1 }
                if found.contains(item.id) { return 2 }
                return nil
            }
            ranked = items.enumerated()
                .compactMap { pair in rank(pair.element).map { (pair.element, $0, here(pair.element), pair.offset) } }
                .sorted { ($0.1, $0.2, $0.3) < ($1.1, $1.2, $1.3) }
                .map(\.0)
        }
        return LinkCandidates(items: ranked.map { ($0, byID[$0.listID]) }, isPrivate: isPrivate, everywhere: everywhere)
    }
}

extension SyncEngine {
    /// "Turn into to-do" (or into a page): only to-dos keep a tick.
    public func setKind(_ taskID: String, _ kind: TaskRecord.Kind) throws {
        try edit(TaskRecord.self, taskID) {
            $0.kind = kind
            if kind != .todo { $0.completed = false }
        }
    }

    /// Adds an item to a list from what was typed (MixedAdd): a link, a
    /// page item (its text on its page), or a to-do with dates and reminder.
    /// Follows the same settings as adding a to-do: smart dates, new items at
    /// the top, and "@Name" assigning a to-do to that member.
    /// `starred` and `assigneeID`: what the add field's Star and Assign chips chose.
    /// `smart`: added in a smart list, it gets what that list shows, whatever its kind:
    /// Today and Tomorrow a due date (unless one was typed), Starred a star, Assigned you.
    /// `filter`: the list's filter pill; a tag picked gives the new item that tag
    /// (ItemFilter.adding), so it stays in view. Not a link: its title is its page's, later. Not
    /// in Completed: a new to-do doesn't show there.
    @discardableResult
    public func addItem(_ text: String, toList listID: String, now: Date = Date(), dates: QuickAdd.Dates = .read,
                        starred: Bool = false, assigneeID: String? = nil, smart: Store.SmartList? = nil,
                        filter: ItemFilter? = nil) throws -> TaskRecord {
        var parsed = MixedAdd.parse(text, now: now, dates: dates, languages: store.dateLanguages())
        parsed.starred = parsed.starred || starred || smart == .starred
        if parsed.kind == .todo, dates == .read, (try? store.setting("smart_dates")) == "false" {
            // Smart dates off: no date reading, so "tomorrow" stays in the title.
            var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.hasPrefix("! ") { title = String(title.dropFirst(2)) }
            if title.hasSuffix(" !") { title = String(title.dropLast(2)) }
            parsed.title = title
            parsed.quick = nil
        }
        var assignee: String?
        if parsed.kind == .todo, let found = try? store.mention(parsed.title, inList: listID) {
            parsed.title = found.title
            assignee = found.assigneeID
        }
        if let filter, parsed.kind != .link, smart != .completed { parsed.title = filter.adding(parsed.title) }
        if smart == .assigned, assignee == nil { assignee = try store.currentUserID() }
        if let assigneeID { assignee = assigneeID }
        var task = try createTask(listID: listID, title: parsed.title, starred: parsed.starred,
                                  dueDate: parsed.quick?.dueDate ?? smart?.dueDate(today: Store.localDate(now)))
        if parsed.kind != .todo || parsed.url != nil || assignee != nil {
            try edit(TaskRecord.self, task.id) {
                $0.kind = parsed.kind
                $0.url = parsed.url
                if let assignee { $0.assigneeID = assignee }
            }
        }
        if let quick = parsed.quick, quick.recurrenceType != nil {
            try edit(TaskRecord.self, task.id) {
                $0.recurrenceType = quick.recurrenceType
                $0.recurrenceInterval = quick.recurrenceInterval
                $0.recurrenceDays = quick.recurrenceType == "week" ? quick.recurrenceDays : nil
            }
        }
        // A page item's text is its page (the detail page is every item's detail).
        if let page = parsed.page { _ = try editPage(taskID: task.id, [.append([.text(page)])]) }
        if let at = parsed.quick?.remindAt { try setReminder(task: task.id, at: at) }
        task = try self.task(task.id)
        return task
    }

    /// A dropped file becomes a file item (titled by its name) with the file attached.
    @discardableResult
    public func addFileItem(toList listID: String, path: String, contentType: String) throws -> TaskRecord {
        let name = (path as NSString).lastPathComponent
        let task = try createTask(listID: listID, title: name)
        try edit(TaskRecord.self, task.id) { $0.kind = .file }
        _ = try attachFile(to: task.id, path: path, contentType: contentType)
        return try self.task(task.id)
    }

    /// Links an item to another (no-op if they're already linked). The link
    /// belongs to `a`'s list. `b` may be in another list you can open (accepted,
    /// not only invited): the server checks the same, once, when it's made.
    @discardableResult
    public func linkItems(_ a: String, _ b: String) throws -> ItemLinkRecord? {
        guard a != b else { throw EngineError.invalid("An item can't be linked to itself") }
        let first = try task(a), second = try task(b)
        if first.listID != second.listID, !(try store.lists().contains { $0.id == second.listID }) {
            throw EngineError.invalid("You can only link to items in lists you can see")
        }
        if try store.linkedItems(to: a).contains(where: { $0.item.id == b }) { return nil }
        let link = ItemLinkRecord(id: UUIDv7.generate(), revision: 0, taskID: a, otherTaskID: b, listID: first.listID,
                                  otherListID: second.listID, createdByID: userID)
        try insertNew(link)
        return link
    }

    public func unlink(_ linkID: String) throws {
        try deleteEntity(ItemLinkRecord.self, linkID)
    }
}

extension SyncEngine {
    /// A link item added as a bare address is titled by its host ("github.com"): this gives it the
    /// page's own title once the page has been read. Only items whose title is still their host change, so a name someone gave one stays;
    /// it's an ordinary rename, so every device (and the web) shows it. At most `limit` pages a call.
    public func titleLinkItemsFromPages(inList listID: String, previews: LinkPreviews = .shared, limit: Int = 20) async {
        let waiting = ((try? store.tasks(inList: listID)) ?? []).filter(Self.titledByHost).prefix(limit)
        for item in waiting { await titleLinkItemFromPage(item.id, previews: previews) }
    }

    public func titleLinkItemFromPage(_ id: String, previews: LinkPreviews = .shared) async {
        guard let item = try? store.fetch(TaskRecord.self, id: id), Self.titledByHost(item), let url = item.url else { return }
        let found = await previews.preview(url)
        guard let title = found.preview.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              title.caseInsensitiveCompare(item.title) != .orderedSame else { return }
        // Renamed while the page was read: their name stays.
        guard let now = try? store.fetch(TaskRecord.self, id: id), Self.titledByHost(now) else { return }
        try? edit(TaskRecord.self, id) { $0.title = String(title.prefix(250)) }
    }

    /// Refresh Link Details (a link item's menu): reads its page again, not what was kept, and
    /// takes the page's title now, even over a name someone gave it (it was asked for). False:
    /// the page gave no title (it couldn't be read, or says nothing), and nothing changed.
    @discardableResult
    public func refreshLinkItem(_ id: String, previews: LinkPreviews = .shared) async -> Bool {
        guard let item = try? store.fetch(TaskRecord.self, id: id), item.isWebLink, let url = item.url else { return false }
        let found = await previews.preview(url, fresh: true)
        #if canImport(ImageIO)
        if previews === LinkPreviews.shared { LinkMarks.shared.forget(url) }
        #endif
        guard let title = found.preview.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return false }
        let clipped = String(title.prefix(250))
        if clipped != item.title { try? edit(TaskRecord.self, id) { $0.title = clipped } }
        return true
    }

    /// A web link item whose title is just its address's host.
    static func titledByHost(_ task: TaskRecord) -> Bool {
        guard task.isWebLink, !task.completed, let url = task.url else { return false }
        return task.title == MixedAdd.host(url)
    }
}

extension TaskRecord {
    /// A link item to a web page (not an email): it has a page to read, and its menu offers Refresh Link Details.
    public var isWebLink: Bool {
        guard kind == .link, let url = url?.lowercased() else { return false }
        return url.hasPrefix("http://") || url.hasPrefix("https://")
    }
}

