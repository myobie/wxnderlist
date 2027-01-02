import AppKit
import WxCore

/// What can be shared: a list (not in a shared folder) or a shared folder.
enum ShareTarget {
    case list(ListRecord)
    case folder(SharedFolderRecord)

    var title: String {
        switch self {
        case .list(let l): l.title
        case .folder(let f): f.title
        }
    }

    /// Which list or folder, whatever its current title or revision.
    var id: String {
        switch self {
        case .list(let l): "list:" + l.id
        case .folder(let f): "folder:" + f.id
        }
    }
}

/// The sidebar's context menu and folder commands.
extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        let node = outline.item(atRow: outline.clickedRow) as? SidebarNode
        menuRingID = node?.isHeader == false ? node?.id : nil
        fill(menu, for: node)
    }

    /// The menu has closed: no row is ringed.
    func menuDidClose(_ menu: NSMenu) { menuRingID = nil }

    /// The right-click menu for a sidebar row (nil: the empty space below the rows).
    func fill(_ menu: NSMenu, for node: SidebarNode?) {
        menu.removeAllItems()
        guard let node else {
            menu.addItem(withTitle: String(localized: "New List"), action: #selector(newList(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "New Folder"), action: #selector(newFolder(_:)), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "New Shared Folder"), action: #selector(newSharedFolder(_:)), keyEquivalent: "").target = self
            return
        }
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = node
        }
        let me = model.me
        // A list or smart list opens alone or beside the others.
        if node.selection != nil {
            func pick(_ title: String, _ action: Selector, _ symbol: String) {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = node
                item.image = NSImage.icon(symbol, side: 16)
            }
            let open = isOpen(node)
            if !open {
                pick(String(localized: "Open"), #selector(openOnly(_:)), node.symbol)
                pick(String(localized: "Open Beside"), #selector(toggleBeside(_:)), "plus")
            } else if !model.beside.isEmpty {
                pick(String(localized: "Show Only This"), #selector(openOnly(_:)), node.symbol)
                pick(String(localized: "Close"), #selector(toggleBeside(_:)), "xmark")
            }
            if !menu.items.isEmpty, case .list = node.kind { menu.addItem(.separator()) }
        }
        if node.isFolder, node.lists.count > 1 {
            add(String(localized: "Open Lists Side by Side"), #selector(openFolder(_:)))
            menu.addItem(.separator())
        }
        switch node.kind {
        case .list(let list):
            // The list's ⋯ menu without Group By and Sort By (WxCore ListMenu).
            for (i, section) in ListMenu.sidebarSections(menuSubject(list), chat: (try? model.store.hasChat(list: list.id)) == true, toFolder: canMoveToFolder(list), toSharedFolder: canMoveToSharedFolder(list)).enumerated() {
                if i > 0 { menu.addItem(.separator()) }
                for item in section {
                    let action: Selector? = switch item {
                    case .openInNewWindow: #selector(openInNewWindow(_:))
                    case .openChatInNewWindow: #selector(openChatInNewWindow(_:))
                    case .rename: #selector(renameItem(_:))
                    case .duplicate: #selector(duplicateItem(_:))
                    case .showHistory: #selector(showListHistory(_:))
                    case .share: #selector(shareItem(_:))
                    case .copyLink: #selector(copyListLink(_:))
                    case .copyAsText: #selector(copyItemAsText(_:))
                    case .shareAsText: #selector(shareItemAsText(_:))
                    case .leave: #selector(deleteItem(_:))
                    case .groupBy, .sortBy, .moveToFolder, .moveToSharedFolder, .editQuery, .useDefault, .saveSearch, .deleteSearch: nil
                    }
                    let menuItem = NSMenuItem(title: String(localized: String.LocalizationValue(item.title)), action: action, keyEquivalent: "")
                    menuItem.target = self
                    menuItem.representedObject = node
                    menuItem.image = NSImage.icon(item.symbol, side: 16)
                    menuItem.submenu = moveMenu(item, list: list)
                    menu.addItem(menuItem)
                }
            }
        case .privateFolder:
            add(String(localized: "New List in Folder"), #selector(newListInFolder(_:)))
            menu.addItem(.separator())
            add(String(localized: "Rename…"), #selector(renameItem(_:)))
            add(String(localized: "Share Folder…"), #selector(sharePrivateFolder(_:)))
            menu.addItem(.separator())
            add(String(localized: "Delete Folder…"), #selector(deleteItem(_:)))
        case .sharedFolder(let f):
            if canAddList(toSharedFolder: f.id) {
                add(String(localized: "New List in Folder"), #selector(newListInFolder(_:)))
                menu.addItem(.separator())
            }
            add(String(localized: "Rename…"), #selector(renameItem(_:)))
            add(String(localized: "Share…"), #selector(shareItem(_:)))
            menu.addItem(.separator())
            add(isFolderOwner(f.id) ? "Delete Folder…" : "Leave Folder…", #selector(deleteItem(_:)))
        case .invitation(let i):
            // Report or Block… whoever sent it; after blocking it's declined, so it closes if open.
            let model = model
            if let item = ReportDialog.item(TaskListViewController.invitationPrompt(i.membershipID, model: model), model: model, blocked: { model.leaveInvitation(i.membershipID) }) {
                menu.addItem(item)
            }
        case .smart:
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            add(String(localized: "Edit What It Shows…"), #selector(editQuery(_:)))
        case .saved:
            menu.addItem(.separator())
            add(String(localized: "Rename…"), #selector(renameItem(_:)))
            add(String(localized: "Delete Saved Search…"), #selector(deleteItem(_:)))
        case .trash:
            guard (try? TrashContent.make(model.store))?.emptying != nil else { break }
            menu.addItem(.separator())
            add(String(localized: "Empty Trash…"), #selector(emptyTrash(_:)))
        case .inbox, .header, .search:
            break
        }
    }

    @objc func emptyTrash(_ sender: Any?) {
        guard let ask = (try? TrashContent.make(model.store))?.emptying,
              Prompt.confirm(ask.ask, message: ask.message, button: ask.button) else { return }
        model.perform { _ = try await $0.emptyTrash() }
    }

    @objc func openOnly(_ sender: NSMenuItem) {
        if let selection = (sender.representedObject as? SidebarNode)?.selection { model.openOnly(selection) }
    }

    @objc func editQuery(_ sender: NSMenuItem) {
        if let selection = (sender.representedObject as? SidebarNode)?.selection { model.editQuery(of: selection) }
    }

    @objc func openFolder(_ sender: NSMenuItem) {
        if let node = sender.representedObject as? SidebarNode { model.openAll(node.lists) }
    }

    @objc func toggleBeside(_ sender: NSMenuItem) {
        if let selection = (sender.representedObject as? SidebarNode)?.selection { model.toggleBeside(selection) }
    }

    /// What a list's menus are about (its ⋯ and a right-click on it).
    func menuSubject(_ list: ListRecord) -> ListMenu.Subject { .list(inbox: list.isInbox, leaving: leaving(list)) }

    var privateFolders: [PrivateFolderRecord] {
        ((try? model.store.sidebar()) ?? []).compactMap { if case .privateFolder(let f, _) = $0 { f } else { nil } }
    }

    /// The shared folders a list could move into: all but its own.
    func sharedFolders(for list: ListRecord) -> [SharedFolderRecord] {
        ((try? model.store.sidebar()) ?? []).compactMap { if case .sharedFolder(let f, _, _) = $0, f.id != list.sharedFolderID { f } else { nil } }
    }

    func myMembership(_ list: ListRecord) -> MembershipRecord? {
        ((try? model.store.memberships(ofList: list.id)) ?? []).first { $0.userID == model.me }
    }

    /// A list in a shared folder stays there (it moves out with Move to Shared Folder).
    func canMoveToFolder(_ list: ListRecord) -> Bool { list.sharedFolderID == nil && !privateFolders.isEmpty }

    /// Moving into or out of a shared folder is the owner's.
    func canMoveToSharedFolder(_ list: ListRecord) -> Bool {
        (myMembership(list)?.role == "owner" || isFolderOwner(list.sharedFolderID)) && (list.sharedFolderID != nil || !sharedFolders(for: list).isEmpty)
    }

    /// The folders Move to Folder and Move to Shared Folder offer, and out of the one it's in; nil for other items.
    func moveMenu(_ item: ListMenu.Item, list: ListRecord) -> NSMenu? {
        let folders: [(id: String?, title: String)], out: String?, action: Selector
        switch item {
        case .moveToFolder:
            folders = privateFolders.map { ($0.id, $0.title) }
            out = myMembership(list)?.privateFolderID == nil ? nil : String(localized: "Out of the Folder")
            action = #selector(placeInFolder(_:))
        case .moveToSharedFolder:
            folders = sharedFolders(for: list).map { ($0.id, $0.title) }
            out = list.sharedFolderID == nil ? nil : String(localized: "Out of the Shared Folder")
            action = #selector(moveToSharedFolder(_:))
        default:
            return nil
        }
        let menu = NSMenu()
        func add(_ title: String, _ folderID: String?) {
            let choice = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            choice.representedObject = (list.id, folderID)
            choice.target = self
        }
        for f in folders { add(f.title, f.id) }
        if let out {
            if !folders.isEmpty { menu.addItem(.separator()) }
            add(out, nil)
        }
        return menu
    }

    /// Adding a list to a shared folder takes write access to it (the server's rule).
    func canAddList(toSharedFolder folderID: String) -> Bool {
        let mine = ((try? model.store.memberships(ofFolder: folderID)) ?? []).first { $0.userID == model.me }
        return Roles.can(mine?.role ?? "", accepted: mine?.isAccepted == true, "write_tasks")
    }

    /// New List in Folder (the folder's menu, or the + on its row): made at once
    /// as "New List" inside the folder, which opens, then named in place.
    @objc func newListInFolder(_ sender: Any?) {
        let node = (sender as? NSMenuItem)?.representedObject as? SidebarNode
            ?? ((sender as? NSView)?.superview as? SidebarCell)?.node
        guard let node, node.isFolder else { return }
        let privateID: String?, sharedID: String?
        switch node.kind {
        case .privateFolder(let f): (privateID, sharedID) = (f.id, nil)
        case .sharedFolder(let f): (privateID, sharedID) = (nil, f.id)
        default: return
        }
        outline.expandItem(node)
        let title = String(localized: "New List")
        model.perform { [weak self, weak model] engine in
            let list = try await engine.createList(title: title, inPrivateFolder: privateID, inSharedFolder: sharedID)
            await MainActor.run {
                model?.selection = .list(list.id)
                self?.renameInPlace(id: "list:\(list.id)")
            }
        }
    }

    func isFolderOwner(_ folderID: String?) -> Bool {
        guard let folderID else { return false }
        return ((try? model.store.memberships(ofFolder: folderID)) ?? []).contains { $0.userID == model.me && $0.role == "owner" }
    }

    /// New Folder: made at once as "New Folder", opened, and named in place.
    @objc func newFolder(_ sender: Any?) {
        let title = String(localized: "New Folder")
        model.perform { [weak self] engine in
            let folder = try await engine.createPrivateFolder(title: title)
            await MainActor.run { self?.renameInPlace(id: "folder:\(folder.id)") }
        }
    }

    @objc func newSharedFolder(_ sender: Any?) {
        guard let title = Prompt.text(String(localized: "New Shared Folder"), message: String(localized: "Everyone you invite to a shared folder can open every list in it."), placeholder: String(localized: "Folder name")) else { return }
        model.perform { _ = try await $0.createSharedFolder(title: title) }
    }

    /// The row a panel about it opens beside.
    func rowView(_ node: SidebarNode) -> NSView? {
        let row = outline.row(forItem: node)
        return row < 0 ? nil : outline.view(atColumn: 0, row: row, makeIfNecessary: true)
    }

    @objc func copyListLink(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let l) = node.kind else { return }
        TaskLinks.copy(l, model: model)
    }

    @objc func copyItemAsText(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let l) = node.kind, let text = try? model.store.listAsText(l.id) else { return }
        TaskLinks.pasteboard.clearContents()
        TaskLinks.pasteboard.setString(text, forType: .string)
    }

    @objc func shareItemAsText(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let l) = node.kind, let text = try? model.store.listAsText(l.id), let row = rowView(node) else { return }
        NSSharingServicePicker(items: [text]).show(relativeTo: row.bounds, of: row, preferredEdge: .maxX)
    }

    /// Show History: the panel the list's ⋯ opens, beside its row.
    @objc func showListHistory(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let l) = node.kind else { return }
        guard let row = rowView(node) else { return }
        HistoryPanel.popover(model: model, list: l.id, from: row, edge: .maxX)
    }

    @objc func duplicateItem(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let l) = node.kind else { return }
        duplicate(l)
    }

    /// Duplicates a list and opens the copy (the sidebar's right-click and the list's ⋯).
    func duplicate(_ l: ListRecord) {
        let model = model
        Task {
            do {
                let id = try await model.engine.duplicateList(l.id)
                model.selection = .list(id)
            } catch {
                model.present(error)
            }
        }
    }

    /// Rename: in place, in the sidebar row.
    @objc func renameItem(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        renameInPlace(id: node.id)
    }

    @objc func deleteItem(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        let me = model.me
        switch node.kind {
        case .list(let l):
            deleteOrLeave(l)
        case .saved(let s):
            guard Prompt.confirm("Delete the search “\(s.title)”?", message: String(localized: "What it finds stays where it is."), button: String(localized: "Delete")) else { return }
            model.perform { try await $0.deleteSavedSearch(s.id) }
        case .privateFolder(let f):
            guard Prompt.confirm("Delete the folder “\(f.title)”?", message: String(localized: "Its lists stay; they move back to the top of your sidebar."), button: String(localized: "Delete")) else { return }
            model.perform { try await $0.deletePrivateFolder(f.id) }
        case .sharedFolder(let f):
            if isFolderOwner(f.id) {
                guard Prompt.confirm("Delete “\(f.title)” and every list in it?", message: String(localized: "This deletes the lists for everyone in the folder."), button: String(localized: "Delete")) else { return }
                model.perform { try await $0.deleteSharedFolder(f.id) }
            } else if let mine = ((try? model.store.memberships(ofFolder: f.id)) ?? []).first(where: { $0.userID == me }) {
                guard Prompt.confirm("Leave “\(f.title)”?", message: String(localized: "You lose access to every list in it."), button: String(localized: "Leave")) else { return }
                model.perform { try await $0.removeFolderMembership(mine.id) }
            }
        default:
            break
        }
    }

    /// Delete or Leave a list (Leave the folder, for one that's yours through a shared folder),
    /// asked first: the sidebar's right-click and the list's ⋯ menu both come here.
    func deleteOrLeave(_ l: ListRecord) {
        switch leaving(l) {
        case .delete?:
            guard Prompt.confirm("Delete “\(l.title)”?", message: String(localized: "Its to-dos are deleted for everyone on the list."), button: String(localized: "Delete")) else { return }
            model.perform { try await $0.deleteList(l.id) }
        case .leaveList(let id)?:
            guard Prompt.confirm("Leave “\(l.title)”?", message: String(localized: "You can only come back if someone invites you again."), button: String(localized: "Leave")) else { return }
            model.perform { try await $0.removeMembership(id) }
        case .leaveFolder(let id, let folderID)?:
            let folder = ((try? model.store.sidebar()) ?? []).compactMap { if case .sharedFolder(let f, _, _) = $0, f.id == folderID { f.title } else { nil } }.first ?? ""
            guard Prompt.confirm("Leave the folder “\(folder)”?", message: String(localized: "“\(l.title)” is yours through the shared folder, so you leave the folder and lose access to every list in it."), button: String(localized: "Leave")) else { return }
            model.perform { try await $0.removeFolderMembership(id) }
        case nil:
            break
        }
    }

    /// What this list's Delete or Leave does for me (WxCore ListLeaving: one rule on every client).
    func leaving(_ list: ListRecord) -> ListLeaving? {
        ListLeaving.choice(me: model.me, list: list, listMemberships: (try? model.store.memberships(ofList: list.id)) ?? [],
                           folderMemberships: list.sharedFolderID.flatMap { try? model.store.memberships(ofFolder: $0) } ?? [])
    }

    @objc func placeInFolder(_ sender: NSMenuItem) {
        guard let (listID, folderID) = sender.representedObject as? (String, String?) else { return }
        model.perform { try await $0.placeList(listID, inPrivateFolder: folderID) }
    }

    /// Moving a list into or out of a shared folder changes who can see it, so
    /// ask the server who gains and loses access, and confirm.
    @objc func moveToSharedFolder(_ sender: NSMenuItem) {
        guard let (listID, folderID) = sender.representedObject as? (String, String?) else { return }
        let engine = model.engine, model = model
        Task {
            do {
                guard try await confirmMove(list: listID, toSharedFolder: folderID) else { return }
                try await engine.moveList(listID, toSharedFolder: folderID)
                await model.coordinator.nudge()
            } catch {
                model.present(error)
            }
        }
    }

    /// Asks the server who'd gain and lose access if the list moved into the
    /// shared folder (nil: out of its shared folder), and asks you.
    func confirmMove(list listID: String, toSharedFolder folderID: String?) async throws -> Bool {
        let change = try await model.engine.accessChange(list: listID, toSharedFolder: folderID)
        var lines: [String] = []
        if !change.gains.isEmpty { lines.append("Gains access: " + change.gains.map(\.name).joined(separator: ", ")) }
        if !change.loses.isEmpty { lines.append("Loses access: " + change.loses.map(\.name).joined(separator: ", ")) }
        let message = lines.isEmpty ? "Nobody's access changes." : lines.joined(separator: "\n")
        return await Dialog.run { Prompt.confirm(String(localized: "Move the list?"), message: message, button: String(localized: "Move")) }
    }

    @objc func openChatInNewWindow(_ sender: NSMenuItem) {
        guard case .list(let list)? = (sender.representedObject as? SidebarNode)?.kind else { return }
        (NSApp.delegate as? AppDelegate)?.openChatWindow(listID: list.id)
    }

    @objc func openInNewWindow(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .list(let list) = node.kind else { return }
        (NSApp.delegate as? AppDelegate)?.openWindow(showing: .list(list.id))
    }

    @objc func sharePrivateFolder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, case .privateFolder(let f) = node.kind else { return }
        guard Prompt.confirm("Share “\(f.title)”?", message: String(localized: "It becomes a shared folder: people you invite can open every list in it. This can't be undone."), button: String(localized: "Share")) else { return }
        let engine = model.engine, model = model
        Task {
            do {
                let result = try await engine.sharePrivateFolder(f.id)
                await model.coordinator.nudge()
                if !result.skipped.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Some lists stayed out")
                    alert.informativeText = "\(result.skipped.count) list(s) belong to someone else and weren't moved into the shared folder."
                    _ = await Dialog.run { alert.runModal() }
                }
                SharingWindowController.show(model: model, target: .folder(result.folder))
            } catch {
                model.present(error)
            }
        }
    }

    @objc func shareItem(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        switch node.kind {
        // A list in a shared folder shows the folder's people, with Open Folder.
        case .list(let l): SharingWindowController.show(model: model, target: .list(l))
        case .sharedFolder(let f): SharingWindowController.show(model: model, target: .folder(f))
        default: break
        }
    }

    /// A sidebar row's people icon, clicked.
    @objc func shareFromMark(_ sender: NSButton) {
        guard let node = (sender.superview as? SidebarCell)?.node else { return }
        switch node.kind {
        case .list(let l): SharingWindowController.show(model: model, target: .list(l))
        case .sharedFolder(let f): SharingWindowController.show(model: model, target: .folder(f))
        default: break
        }
    }

    @objc func shareList(_ sender: Any?) {
        guard case .list(let id) = model.activePage.selection, let list = model.list(id), !list.isInbox else { return }
        SharingWindowController.show(model: model, target: .list(list))
    }

}
