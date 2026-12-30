import Foundation
import GRDB

/// Reordering to-dos and the sidebar, and personal sorts.
extension SyncEngine {
    public enum Placement: Sendable, Equatable {
        case before(String)
        case after(String)
        case top
        case bottom
    }

    public enum SidebarItemRef: Sendable, Equatable {
        case list(String)
        case privateFolder(String)
        case sharedFolder(String)

        public var id: String {
            switch self {
            case .list(let id), .privateFolder(let id), .sharedFolder(let id): id
            }
        }
    }

    /// A fractional key between two neighbours. Equal neighbours (two items
    /// that ended up with the same key) can't be split, so go just after them.
    static func key(between a: String?, _ b: String?) throws -> String {
        if let a, let b, a >= b { return try FractionalIndex.keyAfter(a) }
        return try FractionalIndex.keyBetween(a, b)
    }

    /// The key that places `id` per `placement` among `ordered` (id, key) pairs.
    static func key(for placement: Placement, moving id: String, among ordered: [(id: String, key: String)]) throws -> String {
        let others = ordered.filter { $0.id != id }
        func index(_ target: String) throws -> Int {
            guard let i = others.firstIndex(where: { $0.id == target }) else { throw EngineError.notFound(target) }
            return i
        }
        switch placement {
        case .top: return try key(between: nil, others.first?.key)
        case .bottom: return try key(between: others.last?.key, nil)
        case .before(let target):
            let i = try index(target)
            return try key(between: i > 0 ? others[i - 1].key : nil, others[i].key)
        case .after(let target):
            let i = try index(target)
            return try key(between: others[i].key, i + 1 < others.count ? others[i + 1].key : nil)
        }
    }

    /// Where `id` goes per `placement`, and the others that move to make room. Two
    /// items can end up with one key (two devices adding at the end at once), and
    /// nothing fits between equal keys: placing between them first spaces them
    /// apart (each one equal to or before the one above it gets a key between
    /// that one and the next key above it), so the move lands where it was dropped.
    static func placing(_ placement: Placement, moving id: String, among ordered: [(id: String, key: String)]) throws -> (key: String, respaced: [(id: String, key: String)]) {
        let others = ordered.filter { $0.id != id }
        func neighbours(_ keys: [String]) throws -> (String?, String?) {
            func index(_ target: String) throws -> Int {
                guard let i = others.firstIndex(where: { $0.id == target }) else { throw EngineError.notFound(target) }
                return i
            }
            switch placement {
            case .top: return (nil, keys.first)
            case .bottom: return (keys.last, nil)
            case .before(let target): let i = try index(target); return (i > 0 ? keys[i - 1] : nil, keys[i])
            case .after(let target): let i = try index(target); return (keys[i], i + 1 < keys.count ? keys[i + 1] : nil)
            }
        }
        var keys = others.map(\.key)
        var (a, b) = try neighbours(keys)
        // Neighbours in order: the key between them. Equal (or out of order): space them apart first.
        if a == nil || b == nil || a! < b! { return (try key(between: a, b), []) }
        for i in keys.indices.dropFirst() where keys[i] <= keys[i - 1] {
            let above = keys[(i + 1)...].first { $0 > keys[i - 1] }
            keys[i] = try FractionalIndex.keyBetween(keys[i - 1], above)
        }
        (a, b) = try neighbours(keys)
        let respaced = others.indices.filter { keys[$0] != others[$0].key }.map { (id: others[$0].id, key: keys[$0]) }
        return (try FractionalIndex.keyBetween(a, b), respaced)
    }

    /// Moves a to-do within its list's shared order (everyone sees it).
    public func reorderTask(_ id: String, _ placement: Placement) throws {
        guard let task = try store.fetch(TaskRecord.self, id: id) else { throw EngineError.notFound(id) }
        let ordered = try store.tasks(inList: task.listID).map { (id: $0.id, key: $0.position) }
        let (position, respaced) = try Self.placing(placement, moving: id, among: ordered)
        for other in respaced { try edit(TaskRecord.self, other.id) { $0.position = other.key } }
        try edit(TaskRecord.self, id) { $0.position = position }
    }

    /// Moves a to-do within Today or Tomorrow (ordered by position across lists): its position
    /// goes between its new neighbours there, which moves it in its own list too (everyone sees it).
    public func reorderInSmartList(_ id: String, _ kind: Store.SmartList, _ placement: Placement) throws {
        precondition(kind == .today || kind == .tomorrow, "only Today and Tomorrow are ordered by position")
        let ordered = try store.smartList(kind).map { (id: $0.id, key: $0.position) }
        let (position, respaced) = try Self.placing(placement, moving: id, among: ordered)
        for other in respaced { try edit(TaskRecord.self, other.id) { $0.position = other.key } }
        try edit(TaskRecord.self, id) { $0.position = position }
    }

    /// Moves a to-do within my private manual order (only I see it).
    public func reorderTaskPrivately(_ id: String, _ placement: Placement) throws {
        guard let task = try store.fetch(TaskRecord.self, id: id) else { throw EngineError.notFound(id) }
        try setPreference(listID: task.listID, sort: "manual", manualOrder: try privateOrder(moving: task, placement))
    }

    /// My own order of a to-do's list, with it moved per `placement`.
    private func privateOrder(moving task: TaskRecord, _ placement: Placement) throws -> [String] {
        var order = try store.sortedTasks(inList: task.listID).map(\.id).filter { $0 != task.id }
        let index: Int =
            switch placement {
            case .top: 0
            case .bottom: order.count
            case .before(let target): try order.firstIndex(of: target) ?? { throw EngineError.notFound(target) }()
            case .after(let target): (try order.firstIndex(of: target) ?? { throw EngineError.notFound(target) }()) + 1
            }
        order.insert(task.id, at: index)
        return order
    }

    /// The order a drop's place is in.
    public enum PlaceOrder: Sendable, Equatable {
        /// A list's own (everyone sees it).
        case shared
        /// Mine, in a list I order by hand.
        case mine
        /// Today's or Tomorrow's, across lists.
        case smart(Store.SmartList)
    }

    /// What putting a to-do in a place writes: its position and those that make room, or my own order.
    struct Place {
        var position: String?
        var respaced: [(id: String, key: String)] = []
        var mine: (preference: String, order: [String])?
    }

    func place(_ id: String, _ placement: Placement, in order: PlaceOrder) throws -> Place {
        let task = try task(id)
        let among: [TaskRecord]
        switch order {
        case .mine:
            guard let preference = try store.preference(forList: task.listID) else { throw EngineError.notFound(task.listID) }
            return Place(mine: (preference.id, try privateOrder(moving: task, placement)))
        case .shared: among = try store.tasks(inList: task.listID)
        case .smart(let kind): among = try store.smartList(kind)
        }
        let (position, respaced) = try Self.placing(placement, moving: id, among: among.map { (id: $0.id, key: $0.position) })
        return Place(position: position, respaced: respaced)
    }

    /// Moves to-dos to a list, to a place in it: the first at `placement`, each next one after the one
    /// before, in one write. In a list I order by hand (`privately`) the place is in my order, and they
    /// go at the end of the shared one.
    public func moveTasks(_ ids: [String], toList listID: String, _ placement: Placement, privately: Bool = false) throws {
        var ordered = try store.tasks(inList: listID).map { (id: $0.id, key: $0.position) }
        var mine = privately ? try store.sortedTasks(inList: listID).map(\.id).filter { !ids.contains($0) } : []
        if privately {
            let at: Int =
                switch placement {
                case .top: 0
                case .bottom: mine.count
                case .before(let target): try mine.firstIndex(of: target) ?? { throw EngineError.notFound(target) }()
                case .after(let target): (try mine.firstIndex(of: target) ?? { throw EngineError.notFound(target) }()) + 1
                }
            mine.insert(contentsOf: ids, at: at)
        }
        var keys: [String: String] = [:]
        var next = privately ? .bottom : placement
        for id in ids {
            let (key, respaced) = try Self.placing(next, moving: id, among: ordered)
            for other in respaced {
                keys[other.id] = other.key
                if let i = ordered.firstIndex(where: { $0.id == other.id }) { ordered[i].key = other.key }
            }
            keys[id] = key
            ordered.removeAll { $0.id == id }
            ordered.insert((id, key), at: ordered.firstIndex { $0.key > key } ?? ordered.count)
            next = .after(id)
        }
        let pref = privately ? try store.preference(forList: listID)?.id : nil
        try store.write { db in
            for (id, key) in keys {
                try edit(in: db, TaskRecord.self, id) {
                    if ids.contains(id) { $0.listID = listID }
                    $0.position = key
                }
            }
            if let pref { try edit(in: db, ListPreferenceRecord.self, pref) { $0.manualOrder = mine } }
        }
    }

    /// Puts to-dos back where they were, in one write (undoing a move).
    public func putBack(_ tasks: [(id: String, listID: String, position: String)]) throws {
        try store.write { db in
            for task in tasks {
                try edit(in: db, TaskRecord.self, task.id) {
                    $0.listID = task.listID
                    $0.position = task.position
                }
            }
        }
    }

    /// How I sort a list: `shared`, `alpha`, `recent`, `due` or `manual` (`ListSort`).
    public func setSort(listID: String, _ sort: String) throws {
        let current = try store.preference(forList: listID)
        let order = sort == "manual" && (current?.manualOrder.isEmpty ?? true)
            ? try store.sortedTasks(inList: listID).map(\.id)
            : current?.manualOrder ?? []
        try setPreference(listID: listID, sort: sort, manualOrder: order)
    }

    /// What I group a list or smart list by, on all my devices (nobody else's). None is a pick too.
    public func setGrouping(_ view: GroupedView, _ grouping: Grouping) throws {
        guard view.fixed == nil, Grouping.choices(smart: view.smart).contains(grouping) else { throw EngineError.notFound(grouping.rawValue) }
        switch view {
        case .list(let id): try setPreference(listID: id) { $0.groupBy = grouping.rawValue }
        case .smart(let kind): try setSetting(GroupedView.settingKey(kind), grouping.rawValue)
        case .search: break
        }
    }

    func setPreference(listID: String, sort: String, manualOrder: [String]) throws {
        try setPreference(listID: listID) {
            $0.sort = sort
            $0.manualOrder = manualOrder
        }
    }

    /// Changes my view of a list, leaving what `change` doesn't touch as it is.
    func setPreference(listID: String, _ change: (inout ListPreferenceRecord) -> Void) throws {
        if let pref = try store.preference(forList: listID) {
            try edit(ListPreferenceRecord.self, pref.id, change)
        } else {
            var pref = ListPreferenceRecord(
                id: UUIDv7.generate(), revision: 0, userID: userID, listID: listID, sort: "shared", manualOrder: [])
            change(&pref)
            try store.write { db in
                try pref.insert(db)
                try Store.markPending(db, .listPreference, pref.id, .create)
            }
        }
    }

    /// Sorts my sidebar A–Z, once: lists and folders at the top level, and the
    /// lists inside each of my private folders. A shared folder's lists keep
    /// their shared order (sorting them would move them for everyone). Writes
    /// only the positions that change, so it syncs like dragging.
    public func sortSidebarAlphabetically() throws {
        func sorted<T>(_ items: [T], title: (T) -> String) -> [T] {
            items.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
        }
        func keys(_ count: Int) throws -> [String] {
            var out: [String] = []
            for _ in 0..<count { out.append(try FractionalIndex.keyAfter(out.last)) }
            return out
        }

        let top = sorted(try store.sidebar()) { item in
            switch item {
            case .list(let l, _): l.title
            case .privateFolder(let f, _): f.title
            case .sharedFolder(let f, _, _): f.title
            }
        }
        for (item, key) in zip(top, try keys(top.count)) where item.sidebarPosition != key {
            switch item {
            case .list(_, let m): try edit(MembershipRecord.self, m.id) { $0.sidebarPosition = key }
            case .privateFolder(let f, _): try edit(PrivateFolderRecord.self, f.id) { $0.sidebarPosition = key }
            case .sharedFolder(_, let m, _): try edit(FolderMembershipRecord.self, m.id) { $0.sidebarPosition = key }
            }
        }

        let titles = Dictionary(try store.lists().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let inFolders = Dictionary(grouping: try store.myMemberships().filter { $0.privateFolderID != nil && $0.status == "accepted" }, by: { $0.privateFolderID! })
        for (_, memberships) in inFolders {
            let ordered = sorted(memberships) { titles[$0.listID] ?? "" }
            for (m, key) in zip(ordered, try keys(ordered.count)) where m.sidebarPosition != key {
                try edit(MembershipRecord.self, m.id) { $0.sidebarPosition = key }
            }
        }
    }

    /// Moves a list or folder in my sidebar. A list in a private folder moves
    /// among that folder's lists; a list in a shared folder moves in the
    /// folder's shared order.
    public func moveInSidebar(_ item: SidebarItemRef, _ placement: Placement) throws {
        if case .list(let listID) = item, let list = try store.fetch(ListRecord.self, id: listID) {
            if let folderID = list.sharedFolderID {
                let siblings = try store.lists().filter { $0.sharedFolderID == folderID }
                    .sorted { ($0.position, $0.id) < ($1.position, $1.id) }
                let position = try Self.key(for: placement, moving: listID, among: siblings.map { (id: $0.id, key: $0.position) })
                try edit(ListRecord.self, listID) { $0.position = position }
                return
            }
            guard let mine = try myMembership(forList: listID) else { throw EngineError.notFound(listID) }
            if let folderID = mine.privateFolderID {
                let siblings = try store.myMemberships().filter { $0.privateFolderID == folderID }
                    .sorted { ($0.sidebarPosition, $0.id) < ($1.sidebarPosition, $1.id) }
                let key = try Self.key(for: placement, moving: listID, among: siblings.map { (id: $0.listID, key: $0.sidebarPosition) })
                try edit(MembershipRecord.self, mine.id) { $0.sidebarPosition = key }
                return
            }
        }

        let top = try store.sidebar().map { entry -> (id: String, key: String) in
            switch entry {
            case .list(let l, let m): (id: l.id, key: m.sidebarPosition)
            case .privateFolder(let f, _): (id: f.id, key: f.sidebarPosition)
            case .sharedFolder(let f, let m, _): (id: f.id, key: m.sidebarPosition)
            }
        }
        let key = try Self.key(for: placement, moving: item.id, among: top)
        switch item {
        case .list(let listID):
            guard let mine = try myMembership(forList: listID) else { throw EngineError.notFound(listID) }
            try edit(MembershipRecord.self, mine.id) { $0.sidebarPosition = key }
        case .privateFolder(let id):
            try edit(PrivateFolderRecord.self, id) { $0.sidebarPosition = key }
        case .sharedFolder(let id):
            guard let mine = try myFolderMembership(forFolder: id) else { throw EngineError.notFound(id) }
            try edit(FolderMembershipRecord.self, mine.id) { $0.sidebarPosition = key }
        }
    }
}

/// Dropping a list somewhere in the sidebar: at the top level, into a private
/// folder, or into a shared folder, at a spot among what's there.
extension SyncEngine {
    public enum SidebarHome: Sendable, Equatable {
        case top
        case privateFolder(String)
        case sharedFolder(String)

        public var sharedFolderID: String? { if case .sharedFolder(let id) = self { id } else { nil } }
    }

    /// Where one of my lists is now.
    public func home(ofList listID: String) throws -> SidebarHome {
        if let folder = try store.fetch(ListRecord.self, id: listID)?.sharedFolderID { return .sharedFolder(folder) }
        if let folder = try myMembership(forList: listID)?.privateFolderID { return .privateFolder(folder) }
        return .top
    }

    /// Whether moving the list there changes who can see it (into, out of, or
    /// between shared folders): ask `accessChange` and confirm first.
    public func dropChangesAccess(list listID: String, to home: SidebarHome) throws -> Bool {
        try self.home(ofList: listID).sharedFolderID != home.sharedFolderID
    }

    /// Moves the list there and puts it at `placement`. Into or out of a shared
    /// folder needs the server (confirm with `dropChangesAccess` first).
    public func dropList(_ listID: String, in home: SidebarHome, _ placement: Placement) async throws {
        let now = try self.home(ofList: listID)
        if now.sharedFolderID != home.sharedFolderID {
            try await moveList(listID, toSharedFolder: home.sharedFolderID)
            // The reply takes away my old way in (a membership, or the folder) before the
            // walk brings the list back through the new one: walk now, then place it.
            try await sync()
        }
        if case .sharedFolder = home {} else {
            let folder: String? = if case .privateFolder(let id) = home { id } else { nil }
            if try myMembership(forList: listID)?.privateFolderID != folder { try placeList(listID, inPrivateFolder: folder) }
        }
        try moveInSidebar(.list(listID), placement)
    }
}
