import AppKit
import UniformTypeIdentifiers
import WxCore

extension NSPasteboard.PasteboardType {
    /// Dragged to-dos: their ids, joined by newlines.
    static let wxTasks = NSPasteboard.PasteboardType("wxnderlist.tasks")
    /// A dragged sidebar row (list or folder): its node id.
    static let wxSidebarItem = NSPasteboard.PasteboardType("wxnderlist.sidebar-item")
}

/// What a row's right-click menu acts on. The detail shows only for one selected to-do, and
/// right-clicking never opens it: with it closed (nothing selected, or several) a row outside
/// the selection is acted on alone, ringed, and not selected. A row in the selection: the
/// selection. Another row while the detail is open: that row, selected (the detail switches
/// to it, as a click would).
struct RowMenuTarget: Equatable {
    /// The to-dos the menu's commands act on.
    let ids: [String]
    /// The clicked row becomes the selection.
    let selects: Bool
    /// The row ringed while the menu is open (acted on alone, outside the selection).
    let ring: String?

    /// `clicked`: the to-do under the pointer (nil: not on a to-do).
    static func of(clicked: String?, selection: [String]) -> RowMenuTarget {
        guard let clicked, !selection.contains(clicked) else { return RowMenuTarget(ids: selection, selects: false, ring: nil) }
        let detailOpen = selection.count == 1
        return RowMenuTarget(ids: [clicked], selects: detailOpen, ring: detailOpen ? nil : clicked)
    }

    /// The row menu's last item: "Delete" for one (a to-do, page, link or file: the web's and
    /// the iPhone's word), "Delete 3 To-Dos" or "Delete 3 Items" for several (some not to-dos).
    static func deleteTitle(kinds: [TaskRecord.Kind]) -> String {
        if kinds.count <= 1 { return String(localized: "Delete") }
        return kinds.allSatisfy { $0 == .todo } ? String(localized: "Delete \(kinds.count) To-Dos") : String(localized: "Delete \(kinds.count) Items")
    }
}

/// Everything you can do to the selected to-dos: menu commands, shortcuts,
/// the context menu, drag to reorder and drag onto a list in the sidebar.
/// Commands act on every selected to-do (the row menu's on its target) and register an undo.
extension TaskListViewController: NSMenuItemValidation, NSMenuDelegate {
    var selectedTasks: [TaskRecord] { model.selectedTaskIDs.compactMap(model.task) }

    /// What a command acts on: the row menu's target when it's chosen from that menu
    /// (RowMenuTarget), otherwise (keys, the menu bar) the selection.
    func targetIDs(_ sender: Any?) -> [String] {
        guard let item = sender as? NSMenuItem, let menuTargetIDs, let rowMenu = table.menu else { return model.selectedTaskIDs }
        var root = item.menu
        while let parent = root?.supermenu { root = parent }
        return root === rowMenu ? menuTargetIDs : model.selectedTaskIDs
    }

    func targetTasks(_ sender: Any?) -> [TaskRecord] { targetIDs(sender).compactMap(model.task) }

    // MARK: Commands

    @objc func toggleCompleted(_ sender: Any?) {
        // Only to-dos complete (a page, link or file in the selection is left as it is).
        let tasks = targetTasks(sender).filter { $0.kind == .todo }
        guard !tasks.isEmpty else { return }
        // Complete all unless all already look done (completed, or ticked a moment ago).
        let done = tasks.contains { !TaskRowState(task: $0, pending: model.pendingCompletions).checked }
        if done { Sounds.play(.complete) }
        setCompleted(tasks.map(\.id), done)
    }

    func setCompleted(_ ids: [String], _ done: Bool) {
        if done { model.beginCompleting(ids, pause: Motion.completionPause) } else { model.reopen(ids) }
        model.registerCompletionUndo(ids, done: done, with: undoManager)
    }

    /// To-Do ▸ Show History.
    /// Pages, links and files among the selection become to-dos.
    @objc func turnIntoTodos(_ sender: Any?) {
        let ids = targetTasks(sender).filter { $0.kind != .todo }.map(\.id)
        model.perform { engine in for id in ids { try await engine.setKind(id, .todo) } }
    }

    /// Open to-dos among the selection become pages.
    @objc func turnIntoPages(_ sender: Any?) {
        let ids = openTodos(targetTasks(sender)).map(\.id)
        model.perform { engine in for id in ids { try await engine.setKind(id, .page) } }
    }

    /// The ones that can turn into a page (a completed to-do can't: pages don't complete).
    func openTodos(_ tasks: [TaskRecord]) -> [TaskRecord] {
        tasks.filter { TaskRowState(task: $0, pending: model.pendingCompletions).canTurnIntoPage }
    }

    @objc func showTaskHistory(_ sender: Any?) {
        guard model.selectedTaskIDs.count == 1, let task = model.task(model.selectedTaskIDs[0]) else { return }
        HistoryWindowController.show(model: model, .task(task.id), title: task.title)
    }

    /// To-Do ▸ Edit Title (also Return, or a double-click).
    @objc func editTitle(_ sender: Any?) {
        guard model.selectedTaskIDs.count == 1 else { return }
        NotificationCenter.default.post(name: .editTaskTitle, object: model)
    }

    @objc func toggleStarred(_ sender: Any?) {
        let tasks = targetTasks(sender)
        guard !tasks.isEmpty else { return }
        setStarred(tasks.map(\.id), tasks.contains { !$0.starred })
    }

    func setStarred(_ ids: [String], _ value: Bool) {
        model.changeStars(ids, to: value, undo: undoManager)
    }

    @objc func dueToday(_ sender: Any?) { setDue(Store.localDate(), sender) }
    @objc func dueTomorrow(_ sender: Any?) { setDue(Store.localDate(addingDays: 1), sender) }
    @objc func removeDueDate(_ sender: Any?) { setDue(nil, sender) }

    func setDue(_ due: String?, _ sender: Any?) {
        let before = targetTasks(sender).map { ($0.id, $0.dueDate) }
        guard !before.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { target in
            target.model.perform { engine in for (id, old) in before { try await engine.updateTask(id) { $0.dueDate = old } } }
        }
        undoManager?.setActionName(String(localized: "Change Due Date"))
        model.perform { engine in for (id, _) in before { try await engine.updateTask(id) { $0.dueDate = due } } }
    }

    @objc func deleteTasks(_ sender: Any?) {
        let ids = targetIDs(sender)
        guard !ids.isEmpty else { return }
        // The engine remembers deletes; undo brings them back (locally, or from the server once sent).
        undoManager?.registerUndo(withTarget: self) { target in
            target.model.perform { engine in for _ in ids { try await engine.undoDelete() } }
        }
        undoManager?.setActionName(ids.count == 1 ? "Delete To-Do" : "Delete \(ids.count) To-Dos")
        let deleted = ids.map { Toast.Item(id: $0, title: model.task($0)?.title ?? "to-do") }
        // What's deleted leaves the selection (a right-clicked row outside it leaves it as it is).
        if model.selectedTaskIDs.contains(where: ids.contains) { model.selectedTaskIDs.removeAll(where: ids.contains) }
        model.perform { engine in for id in ids { try await engine.deleteTask(id) } }
        model.say(.deleted(deleted))
    }

    /// Tags in these to-dos, for "Search #tag" in the context menu.
    func tags(of tasks: [TaskRecord]) -> [String] { Array(Set(tasks.flatMap { QuickAdd.hashtags(in: $0.title) })).sorted() }

    @objc func searchTag(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else { return }
        NotificationCenter.default.post(name: .searchFor, object: model.windowModel, userInfo: ["query": "#" + tag])
    }

    @objc func moveToList(_ sender: NSMenuItem) {
        guard let listID = sender.representedObject as? String else { return }
        move(targetIDs(sender), to: listID)
    }

    func move(_ ids: [String], to listID: String) {
        let before = ids.compactMap(model.task).map { ($0.id, $0.listID) }.filter { $0.1 != listID }
        guard !before.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { target in
            target.model.say(nil)
            target.model.perform { engine in for (id, old) in before { try await engine.moveTask(id, toList: old) } }
        }
        undoManager?.setActionName(String(localized: "Move"))
        model.perform { engine in for (id, _) in before { try await engine.moveTask(id, toList: listID) } }
        model.sayMoved(before.map(\.0), to: listID)
    }

    /// ⌘C with to-dos selected copies them as a Markdown task list (`- [ ] title`, `- [x]`
    /// when done), their subtasks indented under them (TaskMarkdown). More than that: export.
    @objc func copy(_ sender: Any?) {
        guard let text = try? model.store.markdown(forTasks: targetTasks(sender)), !text.isEmpty else { return }
        TaskLinks.pasteboard.clearContents()
        TaskLinks.pasteboard.setString(text, forType: .string)
    }

    /// Copy Link: wx://task/<id> for one, "Title — link" lines for several (TaskLinks).
    @objc func copyLink(_ sender: Any?) { TaskLinks.copy(targetTasks(sender), model: model) }

    /// Refresh Link Details: the page read again; its title replaces the item's. A page that
    /// can't be read says so (nothing changes).
    @objc func refreshLinkDetails(_ sender: Any?) {
        guard let item = targetTasks(sender).first(where: \.isWebLink) else { return }
        let engine = model.engine, model = model
        Task { @MainActor in
            guard await engine.refreshLinkItem(item.id) == false else { return }
            model.say(.problem(String(localized: "Couldn't read that page")))
        }
    }

    /// ⌘V pastes lines of text as new to-dos (as typed: a star and tags read, no dates).
    @objc func paste(_ sender: Any?) {
        guard let text = TaskLinks.pasteboard.string(forType: .string) else { return }
        // Without their list marks: what ⌘C copies pastes back as the same titles.
        for line in text.split(whereSeparator: \.isNewline) {
            if let title = TaskMarkdown.title(fromLine: String(line)) { model.addTask(title, dates: .tapped(nil)) }
        }
    }

    /// The open list's link (ListLink): the ⋯ menu, and File ▸ Copy Link to List.
    @objc func copyListLink(_ sender: Any?) {
        guard case .list(let id) = model.selection, let list = model.list(id) else { return }
        TaskLinks.copy(list, model: model)
    }

    @objc func copyListAsText(_ sender: Any?) {
        guard case .list(let id) = model.selection, let text = try? model.store.listAsText(id) else { return }
        TaskLinks.pasteboard.clearContents()
        TaskLinks.pasteboard.setString(text, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) { table.selectAll(sender) }

    @objc func setSort(_ sender: NSMenuItem) {
        guard case .list(let id) = model.selection, let sort = sender.representedObject as? String else { return }
        model.perform { try await $0.setSort(listID: id, sort) }
    }

    /// The open list is the Inbox (never shared).
    var isInbox: Bool {
        guard case .list(let id) = model.selection else { return false }
        return ((try? model.store.fetch(ListRecord.self, id: id)) ?? nil)?.isInbox == true
    }

    var currentSort: String {
        guard case .list(let id) = model.selection else { return "shared" }
        return ((try? model.store.preference(forList: id)) ?? nil)?.sort ?? "shared"
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // The row menu's items act on its target; the menu bar's on the selection.
        let selectedTasks = targetTasks(item)
        let hasSelection = !selectedTasks.isEmpty
        switch item.action {
        case #selector(newPage(_:)):
            // Page items live in mixed lists.
            return model.currentMixedList != nil
        case #selector(toggleCompleted(_:)):
            // The same rule the action uses: ticked-but-not-written counts as done. Only to-dos complete.
            let todos = selectedTasks.filter { $0.kind == .todo }
            item.title = !todos.isEmpty && todos.allSatisfy { TaskRowState(task: $0, pending: model.pendingCompletions).checked } ? "Uncomplete" : "Complete"
            return !todos.isEmpty
        case #selector(toggleStarred(_:)):
            item.title = !selectedTasks.isEmpty && selectedTasks.allSatisfy(\.starred) ? "Unstar" : "Star"
            return hasSelection
        case #selector(removeDueDate(_:)):
            return selectedTasks.contains { $0.dueDate != nil }
        case #selector(turnIntoTodos(_:)):
            let count = selectedTasks.filter { $0.kind != .todo }.count
            item.title = count > 1 ? String(localized: "Turn Into To-Dos") : String(localized: "Turn Into To-Do")
            return count > 0
        case #selector(turnIntoPages(_:)):
            let count = openTodos(selectedTasks).count
            item.title = count > 1 ? String(localized: "Turn Into Pages") : String(localized: "Turn Into Page")
            return count > 0
        case #selector(copyLink(_:)):
            return hasSelection
        case #selector(refreshLinkDetails(_:)):
            return selectedTasks.count == 1 && selectedTasks[0].isWebLink
        case #selector(dueToday(_:)), #selector(dueTomorrow(_:)), #selector(deleteTasks(_:)),
             #selector(copy(_:)), #selector(moveToList(_:)):
            return hasSelection
        case #selector(paste(_:)):
            return model.listForNewTasks != nil && TaskLinks.pasteboard.string(forType: .string) != nil
        case #selector(toggleShowCompleted(_:)):
            item.title = completedOpen ? "Hide Completed To-Dos" : "Show Completed To-Dos"
            return true
        case #selector(setSort(_:)):
            // The Inbox can't be shared: one manual order ("Manual Order"), no "My Own Order".
            let value = item.representedObject as? String
            let inInbox = isInbox
            switch value {
            case "shared":
                item.title = inInbox ? String(localized: "Manual Order") : String(localized: "Shared Order")
                item.state = currentSort == "shared" || (inInbox && currentSort == "manual") ? .on : .off
            case "manual":
                item.isHidden = inInbox
                item.state = currentSort == "manual" ? .on : .off
            default:
                item.state = value == currentSort ? .on : .off
            }
            if case .list = model.selection { return true }
            return false
        case #selector(copyListAsText(_:)), #selector(copyListLink(_:)):
            if case .list = model.selection { return true }
            return false
        default:
            return true
        }
    }

    // MARK: Context menu

    /// Right-click ▸ Assign To ▸ a person (no one: Unassign), for every to-do the menu acts on.
    @objc func assignSelected(_ sender: NSMenuItem) {
        let assignee = sender.representedObject as? String
        for id in targetIDs(sender) {
            model.perform { try await $0.updateTask(id) { $0.assigneeID = assignee } }
        }
    }

    /// Add Robin… in Assign To, in a list with no agents.
    @objc func offerAgent(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? AgentOfferPick else { return }
        Agents.pick(pick.offer, inList: pick.listID, then: .assign(pick.taskIDs), model: model)
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { prepareRowMenu(menu, clickedRow: table.clickedRow) }

    /// The menu has closed; its chosen command comes after this, so the target stays (until it opens again).
    func menuDidClose(_ menu: NSMenu) { menuRingID = nil }

    /// Rings the row the open menu acts on alone (or none).
    func ringMenuTarget() {
        table.enumerateAvailableRowViews { view, row in
            guard let view = view as? TaskRowView, rows.indices.contains(row), case .task(let t) = rows[row] else { return }
            view.menuTarget = t.id == menuRingID
        }
    }

    /// The row menu for a right-click on `clickedRow` (-1: not on a row): see RowMenuTarget.
    func prepareRowMenu(_ menu: NSMenu, clickedRow row: Int) {
        menu.removeAllItems()
        let clicked: String? = if rows.indices.contains(row), case .task(let t) = rows[row] { t.id } else { nil }
        let target = RowMenuTarget.of(clicked: clicked, selection: model.selectedTaskIDs)
        if target.selects { table.selectRowIndexes([row], byExtendingSelection: false) }
        menuTargetIDs = target.ids
        menuRingID = target.ring
        let selectedTasks = target.ids.compactMap(model.task)
        guard !selectedTasks.isEmpty else { return }
        // A page, link or file can become a to-do (the detail's ⋯ has the same).
        let notTodos = selectedTasks.filter { $0.kind != .todo }
        if !notTodos.isEmpty {
            menu.addItem(withTitle: notTodos.count == 1 ? String(localized: "Turn Into To-Do") : String(localized: "Turn Into To-Dos"), action: #selector(turnIntoTodos(_:)), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        // Only to-dos complete: no Complete when none of the selection is one.
        let completable = selectedTasks.contains { $0.kind == .todo }
        for (title, action) in (completable ? [("Complete", #selector(toggleCompleted(_:)))] : []) + [("Star", #selector(toggleStarred(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        let open = openTodos(selectedTasks)
        if !open.isEmpty {
            menu.addItem(withTitle: open.count == 1 ? String(localized: "Turn Into Page") : String(localized: "Turn Into Pages"), action: #selector(turnIntoPages(_:)), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        let dated = selectedTasks.contains { $0.dueDate != nil }
        for (title, action) in [("Due Today", #selector(dueToday(_:))), ("Due Tomorrow", #selector(dueTomorrow(_:)))] + (dated ? [("Remove Due Date", #selector(removeDueDate(_:)))] : []) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        // Assign To (when they're all in one list: its people are the choices).
        let people = NSMenu()
        if fillAssign(people, for: selectedTasks) {
            let assign = NSMenuItem(title: String(localized: "Assign To"), action: nil, keyEquivalent: "")
            assign.submenu = people
            menu.addItem(assign)
        }
        menu.addItem(.separator())
        let move = NSMenuItem(title: String(localized: "Move to List"), action: nil, keyEquivalent: "")
        let lists = NSMenu()
        fillMove(lists)
        move.submenu = lists
        menu.addItem(move)
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Copy Link"), action: #selector(copyLink(_:)), keyEquivalent: "").target = self
        // A web link item: read its page again (its title, picture and description).
        if selectedTasks.count == 1, selectedTasks[0].isWebLink {
            menu.addItem(withTitle: String(localized: "Refresh Link Details"), action: #selector(refreshLinkDetails(_:)), keyEquivalent: "").target = self
        }
        fillTags(menu, for: selectedTasks)
        menu.addItem(.separator())
        menu.addItem(withTitle: RowMenuTarget.deleteTitle(kinds: selectedTasks.map(\.kind)), action: #selector(deleteTasks(_:)), keyEquivalent: "").target = self
    }

    // The row menu's Assign To, Move to List and Search #tag; the menu bar's To-Do menu fills its
    // own from these, for the selection (SelectionSubmenus).

    /// The people of the list these to-dos are all in (false, nothing added: they're in several).
    @discardableResult
    func fillAssign(_ people: NSMenu, for tasks: [TaskRecord]) -> Bool {
        guard let listID = tasks.first?.listID, tasks.allSatisfy({ $0.listID == listID }) else { return false }
        for person in TaskDetailViewController.assignable(inList: listID, model: model) {
            let item = people.addItem(withTitle: person.name, action: #selector(assignSelected(_:)), keyEquivalent: "")
            item.attributedTitle = person.member.owner == nil ? nil : person.member.attributed(font: .menuFont(ofSize: 0), color: .labelColor, ownerColor: .secondaryLabelColor)
            item.representedObject = person.id
            item.target = self
            item.state = tasks.allSatisfy({ $0.assigneeID == person.id }) ? .on : .off
        }
        for offer in Agents.offers(inList: listID, model: model)?.offers ?? [] {
            let item = people.addItem(withTitle: offer.title, action: #selector(offerAgent(_:)), keyEquivalent: "")
            item.representedObject = AgentOfferPick(offer: offer, listID: listID, taskIDs: tasks.map(\.id))
            item.target = self
        }
        if tasks.contains(where: { $0.assigneeID != nil }) {
            people.addItem(.separator())
            people.addItem(withTitle: String(localized: "Unassign"), action: #selector(assignSelected(_:)), keyEquivalent: "").target = self
        }
        return true
    }

    func fillMove(_ lists: NSMenu) {
        // As the sidebar has them: a folder's name (not a choice), its lists set in under it.
        for group in (try? model.store.listGroups()) ?? [] {
            if let folder = group.folder {
                let name = lists.addItem(withTitle: folder.title, action: nil, keyEquivalent: "")
                name.image = NSImage.icon("folder", side: 16)
                name.isEnabled = false
            }
            for list in group.lists {
                let item = lists.addItem(withTitle: list.isInbox ? "Inbox" : list.title, action: #selector(moveToList(_:)), keyEquivalent: "")
                item.representedObject = list.id
                item.target = self
                item.indentationLevel = group.folder == nil ? 0 : 1
            }
        }
    }

    func fillTags(_ menu: NSMenu, for tasks: [TaskRecord]) {
        for tag in tags(of: tasks) {
            let item = menu.addItem(withTitle: "Search #\(tag)", action: #selector(searchTag(_:)), keyEquivalent: "")
            item.representedObject = tag
            item.target = self
        }
    }

    // MARK: Drag and drop

    /// Files dropped or picked (the add field.s + menu): in a mixed list each
    /// becomes a file item; in a to-do list, a to-do titled by the file with it attached.
    @discardableResult
    func addFiles(_ files: [URL]) -> Bool {
        guard !files.isEmpty, let listID = model.listForNewTasks else { return false }
        let mixed = model.currentMixedList != nil
        for file in files.prefix(50) {
            let path = file.path, type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let title = file.deletingPathExtension().lastPathComponent
            model.perform { engine in
                if mixed {
                    _ = try await engine.addFileItem(toList: listID, path: path, contentType: type)
                } else {
                    let todo = try await engine.createTask(listID: listID, title: title)
                    _ = try await engine.attachFile(to: todo.id, path: path, contentType: type)
                }
            }
        }
        Sounds.play(.add)
        return true
    }

    /// + ▸ Choose File…: pick files to add.
    @objc func pickFilesToAdd(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: view.window ?? NSApp.mainWindow ?? NSWindow()) { [weak self] response in
            if response == .OK { self?.addFiles(panel.urls) }
        }
    }

    /// Links become to-dos titled by the page (the link on its page); text adds
    /// one to-do per line.
    func addDropped(_ pasteboard: NSPasteboard) -> Bool {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return addFiles(files) }
        let all = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: false]) as? [URL] ?? []
        let messages = all.filter { $0.scheme == "message" }
        let urls = all.filter { $0.scheme?.hasPrefix("http") == true }
        if !messages.isEmpty {
            guard let listID = model.listForNewTasks else { return false }
            for url in messages {
                var item = MailDrop.item(for: url) ?? SharedInbox.Item(title: "Email", url: url.absoluteString, linkTitle: nil, siteName: "Mail")
                item.listID = listID
                ServicesProvider.add(item, model: model)
            }
            return true
        }
        if !urls.isEmpty {
            guard let listID = model.listForNewTasks else { return false }
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("wx-drop-\(UUID().uuidString)")
            for url in urls {
                if var item = SharedInbox.Item.from(text: pasteboard.string(forType: .string).flatMap { $0 == url.absoluteString ? nil : $0 }, url: url.absoluteString) {
                    item.listID = listID
                    try? SharedInbox.add(item, base: base)
                }
            }
            model.perform { engine in
                defer { try? FileManager.default.removeItem(at: base) }
                let added = try await engine.importShared(into: listID, base: base)
                await engine.describeLinks(of: added)
            }
            Sounds.play(.add)
            return true
        }
        guard let text = pasteboard.string(forType: .string) else { return false }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        for line in lines.prefix(200) { model.addTask(line, dates: .tapped(nil)) }
        Sounds.play(.add)
        return true
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        // The rows can change under a drag that's starting (a sync, a new list): a row that's gone drags nothing.
        guard rows.indices.contains(row), case .task(let t) = rows[row] else { return nil }
        let item = NSPasteboardItem()
        item.setString(t.id, forType: .wxTasks)
        item.setString(t.title, forType: .string)
        dragSections[t.id] = t.section
        // Its picture now, while the row's still drawn: by the time the drag begins, nothing is left
        // to take a picture of. (On macOS 27.2 the table has already hidden the row here: see dragImage.)
        if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false), let image = Self.dragImage(of: rowView) {
            dragPictures[t.id] = (rowView.frame, image)
        }
        return item
    }

    /// A row's drag picture and where it starts: the one taken as the drag started, or else the row now.
    func dragPicture(row: Int) -> (frame: NSRect, image: NSImage)? {
        if rows.indices.contains(row), case .task(let t) = rows[row], let taken = dragPictures[t.id] { return taken }
        // No such row (an empty list): asking the table for one would raise.
        guard (0..<table.numberOfRows).contains(row), let rowView = table.rowView(atRow: row, makeIfNecessary: false), let image = Self.dragImage(of: rowView) else { return nil }
        return (rowView.frame, image)
    }

    /// The drag image is the whole row, card and all (by default AppKit draws only
    /// the cell's views, so the title floats without its card).
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        endLanding()
        draggingBegan()
        if let window = tableView.window {
            dragStart = tableView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        }
        let dragged = Array(rowIndexes)
        // Each to-do's row and card, in one frame for the whole drag (DragLook.Morph).
        var rowPictures: [(id: String, title: String, frame: NSRect, image: NSImage)] = []
        for row in dragged {
            guard rows.indices.contains(row), case .task(let t) = rows[row], let picture = dragPicture(row: row) else { continue }
            rowPictures.append((t.id, t.title, picture.frame, picture.image))
        }
        let palette = model.palette
        let width = DragLook.stackWidth(titleWidths: rowPictures.map { DragLook.titleWidth($0.title, palette: palette) })
        let cardSize = NSSize(width: width, height: DragLook.compactHeight)
        let start = dragStart ?? .zero
        dragMorphs = [:]
        for (index, picture) in rowPictures.enumerated() {
            dragMorphs[picture.id] = DragLook.Morph(
                rowFrame: picture.frame, rowImage: picture.image,
                cardFrame: DragLook.compactFrame(index: index, cardSize: cardSize, pointer: start, flipped: tableView.isFlipped),
                cardImage: DragLook.compactPicture(title: picture.title, palette: palette, width: width))
        }
        dragProgress = 0
        dragPlace = .list
        dragSession = session
        dragBeganAt = CACurrentMediaTime()
        lifted = false
        lastMoved = .zero
        session.draggingFormation = .none
        // Let go where nothing takes them, they land like any drop (endedAt); AppKit's own way
        // back fades them out before their rows show.
        session.animatesToStartingPositionsOnCancelOrFail = false
        showDragLook(session, moved: .zero)
        startMorph()
    }

    /// While a drag is over the list, the table draws the dragged items again (the gap feedback
    /// asks it to): by default from each row's cell view, and the drag has hidden those rows (the
    /// gap), so only the gap would show. Here
    /// each item gets back the picture taken as the drag started, held where the pointer took it
    /// (back from the sidebar's compact cards, DragLook).
    func tableView(_ tableView: NSTableView, updateDraggingItemsForDrag draggingInfo: NSDraggingInfo) {
        // To-dos dragged from a list draw themselves, over this one or another (draggingMoved): restyled here, they jump.
        if (draggingInfo.draggingSource as? TaskTableView)?.list?.draggingFromList == true { return }
        let pictures = dragPictures
        draggingInfo.draggingFormation = .none
        let moved = dragStart.map { start -> CGVector in
            let pointer = tableView.convert(draggingInfo.draggingLocation, from: nil)
            return CGVector(dx: pointer.x - start.x, dy: pointer.y - start.y)
        }
        draggingInfo.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            Self.restorePicture(of: item, from: pictures, moved: moved)
        }
    }

    /// A dragged item carrying a to-do (`.wxTasks`) whose picture was taken shows that picture
    /// (the whole row, card and all): moved as far as the pointer has since the drag began
    /// (`moved`), or where the item is now. Anything else is left as it is.
    static func restorePicture(of item: NSDraggingItem, from pictures: [String: (frame: NSRect, image: NSImage)], moved: CGVector? = nil) {
        guard let id = (item.item as? NSPasteboardItem)?.string(forType: .wxTasks), let picture = pictures[id] else { return }
        let frame = moved.map { picture.frame.offsetBy(dx: $0.dx, dy: $0.dy) } ?? NSRect(origin: item.draggingFrame.origin, size: picture.frame.size)
        item.setDraggingFrame(frame, contents: picture.image)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.isEmpty, landing == nil, let window = table.window, let moved = dragMoved(to: window.convertPoint(fromScreen: screenPoint)) {
            beginLanding(moved: moved)
        }
        draggingEnded()
    }

    /// The pointer moved (TaskTableView, the drag's source). Clearly over the sidebar, each to-do
    /// morphs into its compact card, stacked under the pointer; clearly back over the list, into
    /// its row again (DragLook). The list owns the look: neither destination restyles it.
    func draggingMoved(_ session: NSDraggingSession, to screenPoint: NSPoint) {
        guard draggingFromList, let window = table.window else { return }
        session.draggingFormation = .none
        let inWindow = window.convertPoint(fromScreen: screenPoint)
        dragPlace = DragLook.nextPlace(dragPlace, pointerX: inWindow.x, sidebarEdge: sidebarEdge())
        // Drawn every move: left alone, AppKit shrinks the items to nothing between the
        // list and the sidebar, where neither takes the drag.
        if let moved = dragMoved(to: inWindow) { showDragLook(session, moved: moved) }
    }

    /// How far the pointer (window coordinates) is from where the drag was pressed.
    func dragMoved(to inWindow: NSPoint) -> CGVector? {
        dragStart.map { start in
            let pointer = table.convert(inWindow, from: nil)
            return CGVector(dx: pointer.x - start.x, dy: pointer.y - start.y)
        }
    }

    /// Draws the dragged rows frame by frame while they catch up with the pointer or morph, and
    /// keeps what's drawn under them where they are, until the drag ends.
    func startMorph() {
        guard morphTimer == nil else { return }
        lastMorphTick = CACurrentMediaTime()
        // Common modes: a drag runs the run loop in its event-tracking mode.
        let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(morphTick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        morphTimer = timer
    }

    /// One frame: progress eases toward the place's look, each item drawn there.
    @objc func morphTick() {
        guard let session = dragSession, let window = table.window,
              let moved = dragMoved(to: window.convertPoint(fromScreen: NSEvent.mouseLocation)) else { stopMorph(); return }
        let now = CACurrentMediaTime()
        let progress = DragLook.step(dragProgress, toward: dragPlace, elapsed: now - lastMorphTick)
        let lifting = now - dragBeganAt < DragLook.liftDuration + DragLook.liftOverlap
        let changes = progress != dragProgress || lifting || !lifted
        dragProgress = progress
        // Drawn every move otherwise (draggingMoved).
        if changes { showDragLook(session, moved: moved) }
        if !lifting { showUnderneath(moved: moved, elapsed: now - lastMorphTick) }
        lastMorphTick = now
        lastMoved = moved
    }

    func stopMorph() {
        morphTimer?.invalidate()
        morphTimer = nil
    }

    /// Each dragged to-do drawn at the morph's progress, in its frame for the whole drag. While they
    /// lift, they're drawn in the list's own window and the drag's pictures are empty: AppKit keeps
    /// those at the pointer, and moves them a frame before it draws them again. On macOS 26 that's
    /// so for the whole drag (`DragLook.systemPlacesPictures`).
    func showDragLook(_ session: NSDraggingSession, moved: CGVector) {
        let morphs = dragMorphs, progress = dragProgress, palette = model.palette
        let elapsed = CACurrentMediaTime() - dragBeganAt
        let lifting = !DragLook.drawnBy(elapsed: elapsed, quick: false, systemPlaces: systemPlacesPictures).drag
        session.enumerateDraggingItems(options: [], for: table, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            guard let id = (item.item as? NSPasteboardItem)?.string(forType: .wxTasks), let morph = morphs[id] else { return }
            item.setDraggingFrame(morph.frame(moved: moved), contents: lifting ? NSImage(size: morph.frame.size) : morph.picture(progress, palette: palette))
        }
        // Both for a moment as the drag's pictures take over, so there's no frame with neither.
        lifted = elapsed >= DragLook.liftDuration
        if !systemPlacesPictures || elapsed < DragLook.liftDuration + DragLook.liftOverlap { showLift(moved: DragLook.lifted(moved, elapsed: elapsed)) }
    }

    /// The same to-dos right under the drag's own pictures, unless the pointer is quick (they'd trail
    /// it): AppKit takes its pictures away as the button comes up, before it says so, and a drop would
    /// have a frame with neither.
    func showUnderneath(moved: CGVector, elapsed: TimeInterval) {
        let step = hypot(moved.dx - lastMoved.dx, moved.dy - lastMoved.dy)
        let quick = DragLook.isQuick(step: step, elapsed: elapsed)
        if DragLook.drawnBy(elapsed: .infinity, quick: quick, systemPlaces: systemPlacesPictures).window { showLift(moved: moved) } else { endLift() }
    }

    /// The dragged to-dos on their way from their rows to the pointer, above everything in the window.
    func showLift(moved: CGVector) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, morph) in dragMorphs { drawLift(id, morph, dragProgress, moved: moved) }
        CATransaction.commit()
    }

    @discardableResult
    func drawLift(_ id: String, _ morph: DragLook.Morph, _ progress: CGFloat, moved: CGVector, turning: DragLook.Turn? = nil) -> CALayer? {
        guard let view = table.window?.contentView, let over = view.layer else { return nil }
        let scale = view.window?.backingScaleFactor ?? 2
        let layer = liftLayers[id] ?? CALayer()
        if layer.superlayer == nil {
            layer.zPosition = 1000
            over.addSublayer(layer)
            liftLayers[id] = layer
        }
        layer.contentsScale = scale
        if let turning {
            layer.contents = morph.picture(progress, turning: turning, palette: model.palette).layerContents(forContentsScale: scale)
            layer.setValue(nil, forKey: "progress")
            layer.frame = view.convertToLayer(view.convert(NSRect(origin: morph.frame(moved: moved).origin, size: morph.room(turning)), from: table))
            return layer
        }
        // Drawn anew only when it looks different.
        if layer.contents == nil || layer.value(forKey: "progress") as? CGFloat != progress {
            layer.contents = morph.picture(progress, palette: model.palette).layerContents(forContentsScale: scale)
            layer.setValue(progress, forKey: "progress")
        }
        layer.frame = view.convertToLayer(view.convert(morph.frame(moved: moved), from: table))
        return layer
    }

    func endLift() {
        liftLayers.values.forEach { $0.removeFromSuperlayer() }
        liftLayers = [:]
    }

    /// Dropped to-dos between being let go and lying in their rows: drawn in the window where the
    /// drag's pictures were, then on their way to their rows, which stay unseen until they're there.
    struct Landing {
        let morphs: [String: DragLook.Morph]
        /// Where they were let go: the list they came from, or one beside it.
        let page: TaskListViewController
        /// How far they were from where the drag began as they were let go, and how much of a card.
        let released: CGVector
        let progress: CGFloat
        let selection: Selection?
        /// When they set off: once the list has drawn its rows in their new order.
        var began: CFTimeInterval?
        /// Each one's way: from where, to where, since when. A new one, from where it is by then,
        /// when its row moves on the way (a sync).
        var ways: [String: (from: CGVector, to: CGVector, since: CFTimeInterval)] = [:]
        var timer: Timer?
        /// Rows that look different from what was dragged (another width, the list's
        /// name): each to-do turns into its row on the way.
        var rows: [String: NSImage] = [:]
    }

    /// The dragged to-dos were let go over the list: they stay drawn where they are as the drag's
    /// own pictures go away.
    func beginLanding(moved: CGVector, on page: TaskListViewController? = nil, holding: Bool = false) {
        guard !dragMorphs.isEmpty else { return }
        let page = page ?? self
        stopMorph()
        let elapsed = CACurrentMediaTime() - dragBeganAt
        landing = Landing(morphs: dragMorphs, page: page, released: DragLook.lifted(moved, elapsed: elapsed), progress: dragProgress, selection: model.selection)
        if holding {
            holdPicture()
            holdPicture(of: page)
        }
        drawLanding()
        CATransaction.flush()
    }

    struct HeldPicture {
        let page: TaskListViewController
        let layer: CALayer
        /// Where each row showed, from the top of what's seen.
        let tops: [String: CGFloat]
    }

    /// The list looks as it does now, its gap open, until `releasePicture`: after a drop the table
    /// closes its gap on its own, over a few frames, and the rows around would drift and jump back.
    func holdPicture(of held: TaskListViewController? = nil) {
        let page = held ?? self, table = page.table
        guard !heldPictures.contains(where: { $0.page === page }), let view = table.window?.contentView, let over = view.layer, let clip = table.enclosingScrollView?.contentView else { return }
        let scale = view.window?.backingScaleFactor ?? 2, seen = table.visibleRect
        let layer = CALayer()
        layer.zPosition = 999
        layer.masksToBounds = true
        // Each row where it shows: one the gap is still moving is on its way (its frame says where it'll be).
        for shown in table.subviews where !shown.isHidden && shown.alphaValue > 0 {
            let frame = shown.frame.offsetBy(dx: 0, dy: Self.underWay(shown, in: table))
            guard frame.intersects(seen), let image = Self.dragImage(of: shown) else { continue }
            let row = CALayer()
            row.contentsScale = scale
            row.contents = image.layerContents(forContentsScale: scale)
            row.frame = NSRect(x: frame.minX - seen.minX, y: seen.maxY - frame.maxY, width: frame.width, height: frame.height)
            layer.addSublayer(row)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = view.convertToLayer(view.convert(seen, from: table))
        over.addSublayer(layer)
        clip.alphaValue = 0
        CATransaction.commit()
        var tops: [String: CGFloat] = [:]
        table.enumerateAvailableRowViews { row, index in
            if page.rows.indices.contains(index), !row.isHidden { tops[page.rows[index].key] = row.frame.minY + Self.underWay(row, in: table) - seen.minY }
        }
        heldPictures.append(HeldPicture(page: page, layer: layer, tops: tops))
    }

    /// How far below its place a view shows while the table moves it there.
    static func underWay(_ view: NSView, in table: NSView) -> CGFloat {
        guard let layer = view.layer, let shown = layer.presentation() else { return 0 }
        let down = table.convertToLayer(NSPoint(x: 0, y: 1)).y - table.convertToLayer(.zero).y
        return (shown.position.y - layer.position.y) * (down < 0 ? -1 : 1)
    }

    func releasePicture() {
        guard !heldPictures.isEmpty else { return }
        let held = heldPictures
        heldPictures = []
        for picture in held {
            // The list they left still has their gap: its rows go to their places now, not at the table's next turn.
            picture.page.table.tile()
            picture.page.table.layoutSubtreeIfNeeded()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for picture in held {
            picture.page.table.enclosingScrollView?.contentView.alphaValue = 1
            picture.layer.removeFromSuperlayer()
            slideRows(from: picture)
        }
        CATransaction.commit()
    }

    /// Rows that aren't where the picture had them (the gap was still opening) slide there while the dropped to-dos land, instead of jumping.
    private func slideRows(from picture: HeldPicture) {
        guard !Motion.reduced else { return }
        for (row, away) in Self.moved(picture.tops, on: picture.page) {
            let table = picture.page.table, view = table.rowView(atRow: row, makeIfNecessary: false)
            // A row view just made has its layer only once it draws.
            view?.wantsLayer = true
            guard let layer = view?.layer else { continue }
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = table.convertToLayer(NSPoint(x: 0, y: away)).y - table.convertToLayer(.zero).y
            slide.toValue = 0
            slide.duration = DragLook.landDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(slide, forKey: "drop")
        }
    }

    /// The rows that show at another height than `tops` has them, and how far from it that is.
    static func moved(_ tops: [String: CGFloat], on page: TaskListViewController) -> [Int: CGFloat] {
        var moved: [Int: CGFloat] = [:]
        let table = page.table
        table.enumerateAvailableRowViews { _, row in
            guard page.rows.indices.contains(row), let was = tops[page.rows[row].key] else { return }
            let away = was - (table.rect(ofRow: row).minY - table.visibleRect.minY)
            if abs(away) >= 1 { moved[row] = away }
        }
        return moved
    }

    /// The list has its rows: the dropped to-dos set off for theirs.
    func setOffLanding() {
        guard let landing else { return }
        // Its rows are there from the first frame, for a to-do that turns into its row.
        landing.page.table.layoutSubtreeIfNeeded()
        self.landing?.began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(landingTick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.landing?.timer = timer
        drawLanding()
    }

    @objc func landingTick() { drawLanding() }

    /// The row each landing to-do goes to: of several (a to-do in two sections), the nearest.
    func landingRows() -> [String: Int] {
        guard let landing else { return [:] }
        let table = landing.page.table
        var found: [String: Int] = [:]
        for (i, row) in landing.page.rows.enumerated() where i < table.numberOfRows {
            guard case .task(let t) = row, let morph = landing.morphs[t.id] else { continue }
            let y = morph.frame.minY + morph.row.minY + landing.released.dy
            func away(_ row: Int) -> CGFloat { abs(landingPlace(row, landing).minY - y) }
            if let other = found[t.id], away(other) <= away(i) { continue }
            found[t.id] = i
        }
        return found
    }

    /// A row's place where they land, in the coordinates of the table they came from.
    private func landingPlace(_ row: Int, _ landing: Landing) -> NSRect {
        table.convert(landing.page.table.rect(ofRow: row), from: landing.page.table)
    }

    /// The landing as it is now: each to-do on its way, its row unseen. Over once they're all there,
    /// or the list shows something else.
    func drawLanding() {
        guard let landing else { return }
        let table = landing.page.table
        guard landing.selection == model.selection, table.window != nil, !table.isHiddenOrHasHiddenAncestor, self.table.window != nil else { endLanding(); return }
        let reduced = Motion.reduced, now = CACurrentMediaTime()
        let takes = reduced ? DragLook.landHold : DragLook.landDuration
        let places = landingRows()
        if let began = landing.began {
            for (id, row) in places {
                guard let morph = landing.morphs[id] else { continue }
                let place = landingPlace(row, landing)
                if landing.rows[id] == nil, landing.page !== self || place.size != morph.row.size, let image = landedImage(row, of: table) { self.landing?.rows[id] = image }
                let to = CGVector(dx: place.minX - morph.frame.minX - morph.row.minX, dy: place.minY - morph.frame.minY - morph.row.minY)
                guard let way = landing.ways[id] else { self.landing?.ways[id] = (landing.released, to, began); continue }
                if way.to != to { self.landing?.ways[id] = (DragLook.landed(from: way.from, to: way.to, elapsed: now - way.since, reduced: reduced), to, now) }
            }
            // A row that keeps moving isn't waited for.
            let there = places.keys.allSatisfy { now - (self.landing?.ways[$0]?.since ?? began) >= takes }
            if there || now - began > 1 { endLanding(); return }
        }
        let ways = self.landing?.ways ?? [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let unseen = Set(places.values)
        table.enumerateAvailableRowViews { view, row in view.alphaValue = unseen.contains(row) ? 0 : 1 }
        for (id, morph) in landing.morphs {
            guard let began = landing.began else { drawLift(id, morph, landing.progress, moved: landing.released); continue }
            // Not in the list any more (moved to another, completed elsewhere): nowhere to land.
            guard let row = places[id], let way = ways[id] else { liftLayers.removeValue(forKey: id)?.removeFromSuperlayer(); continue }
            let moved = DragLook.landed(from: way.from, to: way.to, elapsed: now - way.since, reduced: reduced)
            let progress = reduced ? 0 : DragLook.step(landing.progress, toward: .list, elapsed: now - began)
            let turning = self.landing?.rows[id].map { DragLook.Turn(row: $0, share: reduced ? 1 : CGFloat((now - began) / takes)) }
            let layer = drawLift(id, morph, progress, moved: moved, turning: turning)
            // Its row is scrolled out of sight: it fades on the way instead of crossing the window's edge.
            let seen = table.visibleRect.intersects(table.rect(ofRow: row))
            layer?.opacity = seen ? 1 : reduced ? 0 : Float(1 - DragLook.eased(CGFloat((now - began) / takes)))
        }
        CATransaction.commit()
    }

    /// A row they land in as it looks once it shows.
    private func landedImage(_ row: Int, of table: NSTableView) -> NSImage? {
        guard let view = table.rowView(atRow: row, makeIfNecessary: false) else { return nil }
        let alpha = view.alphaValue
        view.alphaValue = 1
        defer { view.alphaValue = alpha }
        view.layoutSubtreeIfNeeded()
        return Self.dragImage(of: view)
    }

    /// Every row seen, no to-do left over them: whatever ends the landing.
    func endLanding() {
        releasePicture()
        guard let ended = landing else { return }
        ended.timer?.invalidate()
        landing = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ended.page.table.enumerateAvailableRowViews { view, _ in view.alphaValue = 1 }
        endLift()
        CATransaction.commit()
    }

    /// The sidebar's right edge in the window's coordinates, or nil when it isn't showing.
    func sidebarEdge() -> CGFloat? {
        guard let content = table.window?.contentView else { return nil }
        func outline(in view: NSView) -> NSOutlineView? {
            if let found = view as? NSOutlineView { return found }
            for sub in view.subviews { if let found = outline(in: sub) { return found } }
            return nil
        }
        guard let sidebar = outline(in: content), !sidebar.isHiddenOrHasHiddenAncestor else { return nil }
        let shown = sidebar.enclosingScrollView ?? sidebar
        guard shown.visibleRect.width > 0 else { return nil }
        return shown.convert(shown.bounds, to: nil).maxX
    }

    /// The list holds its rows still while they're dragged (`draggingFromList`).
    func draggingBegan() {
        draggingFromList = true
        for page in besides { page.heldForDrag = true }
    }

    /// The other lists open in the window.
    private var besides: [TaskListViewController] { (listPages?.pages ?? []).filter { $0 !== self } }

    /// However a drag ends: every row shows, then the list draws what the store holds now
    /// (the drop's own reorder, and whatever arrived while the drag was under way). Drawn once
    /// the table has closed its gap, after this: rows moved while it closes leave a gap behind
    /// and push the last row out.
    func draggingEnded() {
        dragPictures = [:]
        dragSections = [:]
        dragStart = nil
        stopMorph()
        dragSession = nil
        dragMorphs = [:]
        dragPlace = .list
        dragProgress = 0
        if landing == nil { endLift() }
        letGo(waitingUntil: CACurrentMediaTime() + 0.25)
    }

    /// The list stops holding still once the drop is written: several to-dos are written one after
    /// the other, and drawn in between their neighbours would jump.
    private func letGo(waitingUntil deadline: CFTimeInterval) {
        // Another drag has begun: it lets go when it ends.
        guard dragSession == nil else { return }
        if model.windowModel.writing > 0, CACurrentMediaTime() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in self?.letGo(waitingUntil: deadline) }
            return
        }
        draggingFromList = false
        // One the to-dos were dragged over had a gap too: all of them are drawn anew.
        let pages = [self] + besides
        for page in pages {
            page.heldForDrag = false
            page.drawsAtOnce = true
        }
        showDraggedRows()
        drawLanding()
        DispatchQueue.main.async { [weak self] in
            for page in pages {
                page.reload()
                page.drawsAtOnce = false
            }
            self?.setOffLanding()
            self?.releasePicture()
        }
    }

    /// The list hides rows while they're dragged (the gap) and shows them again only if the rows
    /// change: one dropped where it was, on a page or in the sidebar would stay hidden.
    /// However a drag ends, every row shows.
    func showDraggedRows() {
        for table in [table, landing?.page.table].compactMap({ $0 }) where !table.hiddenRowIndexes.isEmpty {
            table.unhideRows(at: table.hiddenRowIndexes, withAnimation: [])
        }
    }

    /// A picture of a row as it shows (card and all) to drag around. On macOS 27.2 the table hides
    /// a dragged row before it asks for its pasteboard item, and a hidden view caches as nothing:
    /// the picture would be blank. It's drawn as if shown.
    static func dragImage(of rowView: NSView) -> NSImage? {
        guard let rep = rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds) else { return nil }
        let hidden = rowView.isHidden
        rowView.isHidden = false
        rowView.cacheDisplay(in: rowView.bounds, to: rep)
        rowView.isHidden = hidden
        let image = NSImage(size: rowView.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// How much of a row's drag picture is drawn (0…1): nothing drawn and the dragged item
    /// vanishes while it's dragged (its own place in the list is left as a gap).
    static func drawnShare(_ image: NSImage) -> Double {
        guard let rep = image.representations.first as? NSBitmapImageRep, rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return 0 }
        var drawn = 0, total = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                total += 1
                if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { drawn += 1 }
            }
        }
        return total == 0 ? 0 : Double(drawn) / Double(total)
    }

    /// Reordering works in a list sorted by the shared order or by hand, not grouped;
    /// alphabetical, newest-first and due-date lists have no order to change.
    var canReorder: Bool {
        // Grouped (Group by), rows sit in sections: a drag would mean moving it to another
        // section (another date, person…), which isn't what a drag in the list does.
        if model.grouping != .ungrouped { return false }
        // Today and Tomorrow are ordered by position: a drag there moves it in its list too.
        if case .smart(let kind) = model.selection { return kind == .today || kind == .tomorrow }
        guard case .list = model.selection else { return false }
        return currentSort == "shared" || currentSort == "manual"
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        listPages?.dragged(over: info.draggingLocation)
        if let source = source(of: info) {
            let ids = draggedIDs(info)
            switch arrival(ids, above: row) {
            case .at(let row)?: tableView.setDropRow(row, dropOperation: .above)
            case .anywhere?: tableView.setDropRow(-1, dropOperation: .on)
            case nil: return []
            }
            return source.draggingFromList ? .move : []
        }
        // Text or links from another app: dropping adds them as to-dos.
        if info.draggingSource as? NSTableView !== table, model.listForNewTasks != nil,
           info.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSString.self], options: nil) {
            tableView.setDropRow(-1, dropOperation: .on)
            return .copy
        }
        // Grouped: onto another section, which changes the to-do so it belongs there. The gap opens where it will be.
        if model.grouping != .ungrouped, info.draggingSource as? NSTableView === table {
            let ids = draggedIDs(info)
            let above = op == .above ? row : row + 1
            guard let section = section(dropAt: tableView.convert(info.draggingLocation, from: nil), above: above) else { return [] }
            // Within its own section: it moves there (GroupReorder), where the gap is.
            if reordersWithin(ids, section) {
                tableView.setDropRow(above, dropOperation: .above)
                return .move
            }
            guard let landing = landingRow(ids, in: section) else { return [] }
            tableView.setDropRow(landing, dropOperation: .above)
            return .move
        }
        // Dragging in the list only reorders (an item dropped on another's page links them).
        guard canReorder, info.draggingSource as? NSTableView === table else { return [] }
        let openCount = rows.firstIndex { if case .task(let t) = $0 { t.completed } else { true } } ?? rows.count
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }
        return row <= openCount ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let ids = draggedIDs(info)
        guard !ids.isEmpty else { return addDropped(info.draggingPasteboard) }
        if let source = source(of: info) {
            guard take(ids, above: row) else { return false }
            if source.draggingFromList, let moved = source.dragMoved(to: info.draggingLocation) { source.beginLanding(moved: moved, on: self, holding: true) }
            return true
        }
        guard drop(ids, above: row) else { return false }
        if draggingFromList, let moved = dragMoved(to: info.draggingLocation) { beginLanding(moved: moved, holding: true) }
        return true
    }

    /// The list beside this one that to-dos are dragged from.
    private func source(of info: NSDraggingInfo) -> TaskListViewController? {
        guard let list = (info.draggingSource as? TaskTableView)?.list, list !== self, list.model.windowModel === model.windowModel,
              info.draggingPasteboard.types?.contains(.wxTasks) == true else { return nil }
        return list
    }

    /// Where to-dos from a list beside this one go.
    enum Arrival: Equatable {
        /// Above this row: the gap.
        case at(Int)
        /// Where this list's sorting or grouping puts them, or a smart list's rule.
        case anywhere
    }

    /// Nil: this list doesn't take them.
    func arrival(_ ids: [String], above row: Int) -> Arrival? {
        guard !ids.isEmpty, pendingInvitation == nil else { return nil }
        switch model.selection {
        case .list(let id)?:
            guard model.list(id) != nil else { return nil }
            if canReorder {
                let open = rows.firstIndex { if case .task(let t) = $0 { t.completed } else { true } } ?? rows.count
                return .at(row < 0 ? open : min(row, open))
            }
            return ids.contains { model.task($0)?.listID != id } ? .anywhere : nil
        case .smart(let kind)?: return SidebarViewController.applies(kind) ? .anywhere : nil
        default: return nil
        }
    }

    /// To-dos from a list beside this one, dropped above row `row`: they move here, to that place. In a
    /// smart list they become what it shows (starred, due today), as dropped on it in the sidebar.
    @discardableResult
    func take(_ ids: [String], above row: Int) -> Bool {
        guard let arrival = arrival(ids, above: row) else { return false }
        switch model.selection {
        case .smart(let kind)?: sidebar?.apply(kind, to: ids)
        case .list(let id)?:
            var placement = SyncEngine.Placement.bottom
            if case .at(let row) = arrival {
                let open = rows.compactMap { if case .task(let t) = $0, !t.completed { t.id } else { nil } }
                if let next = open.dropFirst(row).first(where: { !ids.contains($0) }) { placement = .before(next) }
            }
            model.windowModel.move(ids, toList: id, placement, privately: arrival != .anywhere && currentSort == "manual", undo: undoManager)
        default: return false
        }
        return true
    }

    /// To-dos dragged in the list, dropped above row `row`.
    private func drop(_ ids: [String], above row: Int) -> Bool {
        guard model.grouping != .ungrouped else { return reorder(ids, droppedAbove: row) }
        // The gap is in the section it was dropped on: within its own, it moves there.
        guard let section = section(dropAt: nil, above: row) else { return false }
        return reordersWithin(ids, section) ? reorder(ids, inSection: section, droppedAbove: row) : move(ids, toSection: section)
    }

    private func draggedIDs(_ info: NSDraggingInfo) -> [String] {
        info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: .wxTasks) } ?? []
    }

    /// The section a row is in (a heading: its own), or nil outside the sections (completed to-dos).
    func section(ofRow row: Int) -> String? {
        guard rows.indices.contains(row) else { return nil }
        if case .task(let t) = rows[row] { return t.section }
        guard case .header = rows[row], rows.indices.contains(row + 1), case .task(let t) = rows[row + 1] else { return nil }
        return t.section
    }

    /// The section under the pointer; in the gap (no row there), the one the gap is in: the row above it.
    func section(dropAt point: NSPoint?, above row: Int) -> String? {
        if let point, case let under = table.row(at: point), under >= 0 { return section(ofRow: under) }
        return section(ofRow: row - 1)
    }

    /// What dropping these to-dos on a section changes (none: it doesn't take them).
    func changes(_ ids: [String], toSection section: String) -> [(id: String, change: GroupChange)] {
        guard GroupReorder.between(smart: model.groupingSmart?.rawValue) else { return [] }
        let dragged = ids.compactMap { id in model.task(id).flatMap { t in dragSections[id].map { (task: t, from: $0) } } }
        return (try? model.store.groupDrop(dragged, on: section, by: model.grouping)) ?? []
    }

    /// The row a drop on a section lands at: where the list's order puts it there (last, when it
    /// moves to another list). Nil when the section doesn't take it.
    func landingRow(_ ids: [String], in section: String) -> Int? {
        guard let first = changes(ids, toSection: section).first else { return nil }
        let rowsIn = rows.indices.filter { if case .task(let t) = rows[$0] { t.section == section } else { false } }
        guard let top = rowsIn.first, let last = rowsIn.last else { return nil }
        if case .list = first.change { return last + 1 }
        let order = Dictionary(model.visibleTasks().open.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let place = order[first.id] else { return top }
        return rowsIn.first { if case .task(let t) = rows[$0] { (order[t.id] ?? 0) > place } else { false } } ?? last + 1
    }

    /// Dragged to-dos dropped on another section of a grouped list.
    @discardableResult
    func move(_ ids: [String], toSection section: String) -> Bool {
        let changes = changes(ids, toSection: section)
        guard !changes.isEmpty else { return false }
        model.perform { try await $0.apply(changes) }
        return true
    }

    /// Dragged to-dos all from this section, in a view where moving within a group is allowed.
    func reordersWithin(_ ids: [String], _ section: String) -> Bool {
        let smart: String? = if case .smart(let kind) = model.selection { kind.rawValue } else { nil }
        return !ids.isEmpty && ids.allSatisfy { dragSections[$0] == section }
            && GroupReorder.allowed(smart: smart, sort: currentSort, grouping: model.grouping)
    }

    /// Dragged to-dos dropped above row `row`, within their section: next to their neighbours there.
    @discardableResult
    func reorder(_ ids: [String], inSection section: String, droppedAbove row: Int) -> Bool {
        let inSection = rows.indices.compactMap { i -> (row: Int, id: String)? in
            if case .task(let t) = rows[i], !t.completed, t.section == section { (i, t.id) } else { nil }
        }
        let above = inSection.filter { $0.row < row }.count
        guard let first = GroupReorder.placement(section: inSection.map(\.id), dragged: ids, above: above) else { return false }
        place(ids, first)
        return true
    }

    /// Dragged items dropped above row `row` of the list (rows.count: at the end).
    @discardableResult
    func reorder(_ ids: [String], droppedAbove row: Int) -> Bool {
        let open = rows.compactMap { if case .task(let t) = $0, !t.completed { t.id } else { nil } }
        // Drop before the first open to-do at or after `row` that isn't being dragged.
        let target = open.dropFirst(min(row, open.count)).first { !ids.contains($0) }
        place(ids, target.map { .before($0) } ?? .bottom)
        return true
    }

    /// The first of these to-dos goes at `first`, each next one after the one before. Today and
    /// Tomorrow order by position across lists; another smart list (grouped by list) moves it in
    /// its list; a list sorted by me, in my own order.
    func place(_ ids: [String], _ first: SyncEngine.Placement) {
        let privately = currentSort == "manual" && { if case .list = model.selection { true } else { false } }()
        let smart: Store.SmartList? = if case .smart(let kind) = model.selection, kind == .today || kind == .tomorrow { kind } else { nil }
        model.perform { engine in
            var previous: String?
            for id in ids {
                let placement: SyncEngine.Placement = previous.map { .after($0) } ?? first
                if let smart { try await engine.reorderInSmartList(id, smart, placement) }
                else if privately { try await engine.reorderTaskPrivately(id, placement) } else { try await engine.reorderTask(id, placement) }
                previous = id
            }
        }
    }
}

extension TaskTableView {
    override func keyDown(with event: NSEvent) {
        guard let controller = delegate as? TaskListViewController else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 51, 117:  // delete, forward delete
            controller.deleteTasks(nil)
        case 36, 76 where event.modifierFlags.contains(.command):  // ⌘↩: complete
            controller.toggleCompleted(nil)
        case 36, 76:  // return, enter: edit the title
            if model?.selectedTaskIDs.count == 1 { NotificationCenter.default.post(name: .editTaskTitle, object: model) }
        case 49:  // space: Quick Look
            controller.quickLookSelected()
        case 53:  // esc: close the chat, then deselect, then close the last of several lists
            let pages = model?.pages ?? []
            if pages.contains(where: \.chatOpen) { model?.closeChats() }
            else if pages.allSatisfy({ $0.selectedTaskIDs.isEmpty && $0.openInTrash == nil }) { _ = model?.closeLastPage() }
            else { for page in pages { page.selectedTaskIDs = []; page.openInTrash = nil } }
        case _ where event.charactersIgnoringModifiers == "s" && event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            controller.toggleStarredSelected()
        case _ where event.characters == "?":
            HelpPanel.show(.shortcuts)
        default:
            super.keyDown(with: event)
        }
    }
}


extension TaskListViewController {
    /// Space: Quick Look the selected item's files (a file item, or any to-do with attachments).
    func quickLookSelected() {
        guard model.selectedTaskIDs.count == 1, let id = model.selectedTaskIDs.first else { return }
        let files = (try? model.store.files(forTask: id)) ?? []
        if files.isEmpty { return NSSound.beep() }
        QuickLooker.shared.show(files, model: model)
    }

    /// S: star or unstar the selection.
    func toggleStarredSelected() {
        let tasks = model.selectedTaskIDs.compactMap { model.task($0) }
        guard !tasks.isEmpty else { return }
        let value = !tasks.allSatisfy(\.starred)
        let ids = tasks.map(\.id)
        model.changeStars(ids, to: value)
    }
}
