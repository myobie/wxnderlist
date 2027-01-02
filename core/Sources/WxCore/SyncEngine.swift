import Foundation
import GRDB

/// Keeps one user's local store in sync with the server.
///
/// * Local edits write to the store immediately and mark the entity pending.
/// * `pushPending()` sends pending entities. A stale write gets a 409 with the
///   server's copy; the engine three-way merges ("mine wins") and retries.
/// * `walk()` fetches the tree top-down, only where revisions changed, and
///   saves a parent's revision only after its whole subtree is applied.
/// * `applyLive(_:)` applies pushed objects ("wet paint") without touching
///   stored revisions, so the next walk confirms them.
public actor SyncEngine {
    public enum EngineError: Error, Equatable {
        case notFound(String)
        case offline
        case invalid(String)
    }

    public nonisolated let store: Store
    public nonisolated let userID: String
    let transport: ApiTransport

    /// How much there can be of everything (tests make them small).
    var limits = Limits()
    /// While offline, edits stay local and sync calls do nothing.
    public private(set) var isOffline = false

    /// Optional trace of what sync does, for `wx walk --verbose` and `wx watch`.
    var logger: (@Sendable (String) -> Void)?
    public func setLogger(_ logger: (@Sendable (String) -> Void)?) { self.logger = logger }
    func log(_ message: @autoclosure () -> String) { logger?(message()) }
    var refusalHandler: (@Sendable (Refusal) -> Void)?
    /// Told when the server refuses a change (it's put back as the server has it), to say why.
    public func setRefusalHandler(_ handler: (@Sendable (Refusal) -> Void)?) { refusalHandler = handler }
    /// The server answered 404 to several settings at once: it predates that, so send them one by one.
    var settingsOneByOne = false
    /// The server doesn't know the `languages` setting (`adoptLanguages`).
    var languagesRefused = false
    var liveTask: _Concurrency.Task<Void, Never>?
    var liveChangeHandler: (@Sendable () -> Void)?

    /// Called after each live update is applied (a sync soon after dries the wet paint).
    public func setLiveChangeHandler(_ handler: (@Sendable () -> Void)?) { liveChangeHandler = handler }

    /// Batch size for fetching full objects by id.
    static let batchSize = 100

    public init(store: Store, transport: ApiTransport, userID: String) throws {
        self.store = store
        self.transport = transport
        self.userID = userID
        try store.setMeta("user_id", userID)
    }

    public func setOffline(_ offline: Bool) { isOffline = offline }

    // MARK: - The network lock
    //
    // The network is either being read (walk) or written (push, invite),
    // never both, and only one phase runs at a time; other callers queue in
    // order. Live updates arriving during a phase wait until it ends.
    // Local SQLite edits never take this lock.

    var networkBusy = false
    /// Files created on the server whose bytes go next, outside the lock (sendUploads).
    var uploads: [String: Upload] = [:]
    /// Files whose bytes are on their way: the push leaves them alone meanwhile.
    var uploading: Set<String> = []
    /// Sends a file's bytes (tests put in their own); nil: to the storage address, over HTTP.
    var uploader: (@Sendable (_ file: URL, _ to: URL, _ contentType: String) async throws -> Void)?
    public func setUploader(_ uploader: (@Sendable (URL, URL, String) async throws -> Void)?) { self.uploader = uploader }
    /// Deletes being sent now (`undoDelete` waits for their answer).
    var deleting: Set<String> = []
    var networkWaiters: [CheckedContinuation<Void, Never>] = []
    /// Live updates that arrived during a sync, applied when it ends (with their revisions, if any).
    var queuedLive: [(objects: [JSONValue], revisions: JSONValue?)] = []

    func withNetworkLock<T>(_ body: () async throws -> T) async throws -> T {
        if networkBusy {
            await withCheckedContinuation { networkWaiters.append($0) }
        } else {
            networkBusy = true
        }
        defer { releaseNetworkLock() }
        return try await body()
    }

    func releaseNetworkLock() {
        if !networkWaiters.isEmpty {
            networkWaiters.removeFirst().resume()  // hand the lock straight to the next caller
            return
        }
        let live = queuedLive
        queuedLive = []
        var walk = false
        for update in live { walk = (try? applyLiveNow(update.objects, revisions: update.revisions)) ?? true || walk }
        networkBusy = false
        if walk { liveChangeHandler?() }
    }

    /// Whether a walk is owed whatever the caller asks: none yet, or a live
    /// update that couldn't be applied on its own (it needs one to dry).
    var walkOwed = true
    /// Walks run, and syncs (for tests and logs).
    public private(set) var walkCount = 0
    public private(set) var syncs = 0
    /// Why walks ran: asked for, owed, or a wet path.
    public private(set) var walkWhy: [String: Int] = [:]

    /// Sends pending changes, then walks the tree. Repeats the push if walking
    /// left new pending work (for example a merge after a 409).
    ///
    /// `walk: false` (after local edits): push, and walk only if one is owed
    /// (`walkOwed`) or the path is wet (a refused write, a command's reply:
    /// the root at -1). Otherwise each pushed change comes back over the
    /// socket with its revisions and is applied on its own (`LiveRevisions`),
    /// so walking now would only fetch what's already here.
    public func sync(walk: Bool = true) async throws {
        guard !isOffline else { return }
        try await withNetworkLock {
            syncs += 1
            // Too many at once (429): what's left stays pending for the next sync,
            // and the walk still brings everyone else's changes in meanwhile.
            var limited: ApiError?
            do { try await pushPendingUnlocked() } catch let error as ApiError where error.isRateLimited { limited = error }
            let wet = try store.read { db in try Int.fetchOne(db, sql: "SELECT revision FROM roots LIMIT 1") ?? -1 } < 0
            if walk || walkOwed || wet {
                walkWhy[walk ? "asked" : walkOwed ? "owed" : "wet", default: 0] += 1
                walkOwed = false
                walkCount += 1
                do { try await walkUnlocked() } catch { walkOwed = true; throw error }
            } else {
                log("sync: pushed, no walk (changes come back with their revisions)")
            }
            if let limited { throw limited }
            if try store.hasPending() { try await pushPendingUnlocked() }
        }
        try await sendUploads()
    }

    // MARK: - Local edits

    /// Creates a list: at the top of the sidebar, in one of my private folders,
    /// or inside a shared folder (where access comes from the folder).
    @discardableResult
    public func createList(title: String, inPrivateFolder privateFolderID: String? = nil, inSharedFolder sharedFolderID: String? = nil) throws -> ListRecord {
        let lastSidebar = try store.lastSidebarPosition()
        return try store.write { db in
            try Self.check(title.count, limits.titleLength, "That name is too long")
            try Self.check(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM list_memberships WHERE user_id = ? AND status = 'accepted'", arguments: [userID]) ?? 0,
                           limits.listsPerPerson - 1, "You have too many lists")
            if let sharedFolderID {
                let last = try String.fetchOne(db, sql: "SELECT MAX(position) FROM lists WHERE shared_folder_id = ?", arguments: [sharedFolderID])
                let list = ListRecord(
                    id: UUIDv7.generate(), revision: 0, title: title, position: try FractionalIndex.keyAfter(last),
                    sharedFolderID: sharedFolderID, createdByID: userID)
                try list.insert(db)
                try Store.markPending(db, .list, list.id, .create)
                return list
            }
            let list = ListRecord(id: UUIDv7.generate(), revision: 0, title: title, createdByID: userID)
            let membership = MembershipRecord(
                id: UUIDv7.generate(), revision: 0, userID: userID, listID: list.id, role: "owner", canInvite: false,
                status: "accepted", invitedByID: nil, sidebarPosition: try FractionalIndex.keyAfter(lastSidebar),
                privateFolderID: privateFolderID)
            try list.insert(db)
            try membership.insert(db)
            try Store.markPending(db, .list, list.id, .create)
            return list
        }
    }

    public func renameList(_ id: String, title: String) throws {
        try edit(ListRecord.self, id) { $0.title = title }
    }

    public func deleteList(_ id: String) throws {
        try store.write { db in
            guard let list = try ListRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            let neverSent = try Store.neverSent(db, .list, id)
            if try Store.base(db, .list, id) == nil { try Store.setBase(db, .list, id, try list.json()) }
            let open = try TaskRecord.filter(Column("list_id") == id).fetchCount(db), inside = try Trashed.Inside.tasks(db, list: id, limit: limits.trashInside)
            try Self.removeListLocally(db, id)
            if neverSent {
                try Store.clearPending(db, .list, id)
            } else {
                // (Only an owner can: it's in my Trash.)
                try Store.putInTrash(db, id: id, type: .list, listID: nil, title: list.title, count: open, inside: inside, revision: -1, at: Self.completedTime(), by: userID, object: nil, prior: nil)
                try Store.markPending(db, .list, id, .delete)
            }
        }
    }

    @discardableResult
    public func createTask(listID: String, title: String, starred: Bool = false, dueDate: String? = nil, id: String? = nil, atTop: Bool? = nil) throws -> TaskRecord {
        // Too long: it ends at the last word that fits, the rest at the top of its page.
        let (title, rest) = TaskRecord.split(title)
        // Top or bottom: as asked, else the "New to-dos go" setting.
        let atTop = try atTop ?? (store.setting("new_todo_position") == "top")
        let task = try store.write { db in
            guard try ListRecord.fetchOne(db, key: listID) != nil else { throw EngineError.notFound(listID) }
            try Self.checkRoom(db, list: listID, limits)
            let position: String
            if atTop {
                // First, or after the starred ones the list begins with (StarPlacement.newAtTop).
                let first = try String.fetchOne(db, sql: "SELECT MIN(position) FROM tasks WHERE list_id = ?", arguments: [listID])
                let open = try Row.fetchAll(db, sql: "SELECT id, position, starred FROM tasks WHERE list_id = ? AND completed = 0 ORDER BY position, id",
                                            arguments: [listID])
                    .map { StarPlacement.Item(id: $0["id"], position: $0["position"], starred: $0["starred"]) }
                position = try StarPlacement.newAtTop(starred: starred, open: open, first: first)
            } else {
                let last = try String.fetchOne(db, sql: "SELECT MAX(position) FROM tasks WHERE list_id = ?", arguments: [listID])
                position = try FractionalIndex.keyAfter(last)
            }
            let task = TaskRecord(
                id: id ?? UUIDv7.generate(), revision: 0, listID: listID, title: title,
                position: position, starred: starred, dueDate: dueDate, createdByID: userID)
            try task.insert(db)
            try Store.markPending(db, .task, task.id, .create)
            return task
        }
        if atTop { try placeNewInPrivateOrder(task) }
        if let rest { try writeAtStartOfPage(taskID: task.id, text: rest) }
        return task
    }

    public func updateTask(_ id: String, _ mutate: @Sendable (inout TaskRecord) -> Void) throws {
        try updateTask(id, at: nil, mutate)
    }

    /// The same, and it goes to a place in the same write (a drop into another group).
    func updateTask(_ id: String, at place: Place?, _ mutate: @Sendable (inout TaskRecord) -> Void) throws {
        let current = try task(id)
        // Starring or unstarring also moves it (StarPlacement): try the change on a copy to see.
        var tried = current
        mutate(&tried)
        let position = try place?.position ?? (tried.starred != current.starred ? starPosition(current, starred: tried.starred) : nil)
        try store.write { db in
            for other in place?.respaced ?? [] { try edit(in: db, TaskRecord.self, other.id) { $0.position = other.key } }
            try edit(in: db, TaskRecord.self, id) { task in
                let before = task.title
                mutate(&task)
                if let position { task.position = position }
                // A changed title that's too long ends at the last word that fits (the server refuses
                // longer ones), the rest at the top of its page; an old long one is left alone.
                if task.title != before { task.title = TaskRecord.fit(task.title) }
            }
            if let mine = place?.mine { try edit(in: db, ListPreferenceRecord.self, mine.preference) { $0.manualOrder = mine.order } }
        }
        if tried.title != current.title, let rest = TaskRecord.split(tried.title).rest {
            try writeAtStartOfPage(taskID: id, text: rest)
        }
        if tried.starred != current.starred, place?.mine == nil { try starInPrivateOrder(current, starred: tried.starred) }
    }

    public func completeTask(_ id: String, _ completed: Bool = true) throws {
        // Only to-dos complete (the server refuses a ticked note, link or file).
        if completed, try task(id).kind != .todo { throw EngineError.invalid("Only to-dos can be completed") }
        // The time now, until the server's arrives, so the row goes straight to the top of Completed.
        let now = Self.completedTime()
        try edit(TaskRecord.self, id) {
            $0.completed = completed
            $0.completedAt = completed ? now : nil
        }
    }

    static func completedTime(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// Moves a to-do to another list, at the end unless a position is given.
    public func moveTask(_ id: String, toList listID: String, position: String? = nil) async throws {
        let last = try store.read { db in
            try String.fetchOne(db, sql: "SELECT MAX(position) FROM tasks WHERE list_id = ?", arguments: [listID])
        }
        let newPosition = try position ?? FractionalIndex.keyAfter(last)
        try edit(TaskRecord.self, id) {
            $0.listID = listID
            $0.position = newPosition
        }
    }

    public func deleteTask(_ id: String) throws {
        try store.write { db in
            guard let task = try TaskRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            let prior = try Store.pending(db, .task, id)?.kind
            let neverSent = try Store.neverSent(db, .task, id)
            try Store.rememberDelete(db, .task, id, try task.json(), prior: prior)
            if try Store.base(db, .task, id) == nil { try Store.setBase(db, .task, id, try task.json()) }
            // Put back a moment ago and not sent yet: on the server it never left the Trash.
            if prior == .restore, let base = try Store.base(db, .task, id) {
                try Store.clearPending(db, .task, id)
                try Store.storeTrashed(db, .object(base))
                return
            }
            _ = try TaskRecord.deleteOne(db, key: id)
            try Store.putInTrash(db, id: id, type: .task, listID: task.listID, title: task.title, count: nil, revision: -1,
                                 at: Self.completedTime(), by: userID, object: try task.json(), prior: neverSent ? .create : prior)
            if neverSent {
                try Store.clearPending(db, .task, id)
            } else {
                try Store.markPending(db, .task, id, .delete)
            }
        }
    }

    public func acceptInvite(membershipID: String) throws {
        try edit(MembershipRecord.self, membershipID) { $0.status = "accepted" }
    }

    /// Leave a list or decline an invitation (your own membership), or remove someone (owners).
    public func removeMembership(_ id: String) throws {
        try store.write { db in
            guard let m = try MembershipRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            if try Store.base(db, .listMembership, id) == nil { try Store.setBase(db, .listMembership, id, try m.json()) }
            if m.userID == userID {
                try Self.removeListLocally(db, m.listID)
            } else {
                _ = try MembershipRecord.deleteOne(db, key: id)
            }
            try Store.markPending(db, .listMembership, id, .delete)
        }
    }

    /// What an invitation by email did: someone with an account was invited (their membership,
    /// waiting for them to accept), or an address with no account was emailed a link of its own.
    public enum Invited<Record: Sendable>: Sendable {
        case member(Record)
        case emailed(String)

        public var member: Record? { if case .member(let r) = self { r } else { nil } }
    }

    /// Invites someone by email. Needs the server (the invitee is looked up by email).
    @discardableResult
    public func invite(email: String, toList listID: String, role: String = "editor") async throws -> Invited<MembershipRecord> {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            let reply = try await transport.request(
                "POST", "/list_memberships",
                ["id": .string(UUIDv7.generate()), "list_id": .string(listID), "email": .string(email), "role": .string(role)])
            if case .string(let emailed)? = reply["emailed"] { return .emailed(emailed) }
            let membership = try MembershipRecord.decode(reply["object"] ?? .null)
            try store.write { db in try membership.save(db) }
            return .member(membership)
        }
    }

    // MARK: Members and profile

    /// Renames the signed-in user. Co-members see it after their next sync.
    public func rename(to name: String) throws {
        try edit(UserRecord.self, userID) { $0.name = name }
    }

    /// Changes someone's role on a list (owners only; the server decides).
    public func setRole(listMembership id: String, role: String, canInvite: Bool? = nil) throws {
        try edit(MembershipRecord.self, id) {
            $0.role = role
            if let canInvite { $0.canInvite = canInvite }
        }
    }

    /// Changes someone's role on a shared folder (owners only; the server decides).
    public func setRole(folderMembership id: String, role: String, canInvite: Bool? = nil) throws {
        try edit(FolderMembershipRecord.self, id) {
            $0.role = role
            if let canInvite { $0.canInvite = canInvite }
        }
    }

    // MARK: Folders

    @discardableResult
    public func createPrivateFolder(title: String) throws -> PrivateFolderRecord {
        let folder = PrivateFolderRecord(
            id: UUIDv7.generate(), revision: 0, userID: userID, title: title,
            sidebarPosition: try FractionalIndex.keyAfter(try store.lastSidebarPosition()))
        try store.write { db in
            try folder.insert(db)
            try Store.markPending(db, .privateFolder, folder.id, .create)
        }
        return folder
    }

    public func renamePrivateFolder(_ id: String, title: String) throws {
        try edit(PrivateFolderRecord.self, id) { $0.title = title }
    }

    /// Deletes a private folder; its lists go back to the top of the sidebar.
    public func deletePrivateFolder(_ id: String) throws {
        try store.write { db in
            guard let folder = try PrivateFolderRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            let neverSent = try Store.neverSent(db, .privateFolder, id)
            if try Store.base(db, .privateFolder, id) == nil { try Store.setBase(db, .privateFolder, id, try folder.json()) }
            // The server clears these too; doing it locally keeps the sidebar right meanwhile.
            try db.execute(sql: "UPDATE list_memberships SET private_folder_id = NULL WHERE private_folder_id = ?", arguments: [id])
            _ = try PrivateFolderRecord.deleteOne(db, key: id)
            if neverSent { try Store.clearPending(db, .privateFolder, id) } else { try Store.markPending(db, .privateFolder, id, .delete) }
        }
    }

    /// Puts one of my lists in a private folder, or back at the top level (nil).
    public func placeList(_ listID: String, inPrivateFolder folderID: String?) throws {
        guard let mine = try myMembership(forList: listID) else { throw EngineError.notFound(listID) }
        try edit(MembershipRecord.self, mine.id) { $0.privateFolderID = folderID }
    }

    @discardableResult
    public func createSharedFolder(title: String) throws -> SharedFolderRecord {
        let folder = SharedFolderRecord(id: UUIDv7.generate(), revision: 0, title: title, createdByID: userID)
        let owner = FolderMembershipRecord(
            id: UUIDv7.generate(), revision: 0, userID: userID, sharedFolderID: folder.id, role: "owner",
            canInvite: false, status: "accepted", invitedByID: nil,
            sidebarPosition: try FractionalIndex.keyAfter(try store.lastSidebarPosition()))
        try store.write { db in
            try folder.insert(db)
            try owner.insert(db)
            try Store.markPending(db, .sharedFolder, folder.id, .create)
        }
        return folder
    }

    public func renameSharedFolder(_ id: String, title: String) throws {
        try edit(SharedFolderRecord.self, id) { $0.title = title }
    }

    /// Deletes a shared folder and every list in it (owners only; the server decides).
    public func deleteSharedFolder(_ id: String) throws {
        try store.write { db in
            guard let folder = try SharedFolderRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            let neverSent = try Store.neverSent(db, .sharedFolder, id)
            if try Store.base(db, .sharedFolder, id) == nil { try Store.setBase(db, .sharedFolder, id, try folder.json()) }
            let held = try ListRecord.filter(Column("shared_folder_id") == id).fetchCount(db), inside = try Trashed.Inside.lists(db, folder: id, limit: limits.trashInside)
            try Self.removeFolderLocally(db, id)
            if neverSent {
                try Store.clearPending(db, .sharedFolder, id)
            } else {
                try Store.putInTrash(db, id: id, type: .folder, listID: nil, title: folder.title, count: held, inside: inside, revision: -1, at: Self.completedTime(), by: userID, object: nil, prior: nil)
                try Store.markPending(db, .sharedFolder, id, .delete)
            }
        }
    }

    public func acceptFolderInvite(membershipID: String) throws {
        try edit(FolderMembershipRecord.self, membershipID) { $0.status = "accepted" }
    }

    /// Leave a shared folder or decline its invitation (yours), or remove someone (owners).
    public func removeFolderMembership(_ id: String) throws {
        try store.write { db in
            guard let m = try FolderMembershipRecord.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            if try Store.base(db, .folderMembership, id) == nil { try Store.setBase(db, .folderMembership, id, try m.json()) }
            if m.userID == userID {
                try Self.removeFolderLocally(db, m.sharedFolderID)
            } else {
                _ = try FolderMembershipRecord.deleteOne(db, key: id)
            }
            try Store.markPending(db, .folderMembership, id, .delete)
        }
    }

    @discardableResult
    public func inviteToFolder(email: String, folderID: String, role: String = "editor") async throws -> Invited<FolderMembershipRecord> {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            let reply = try await transport.request(
                "POST", "/folder_memberships",
                ["id": .string(UUIDv7.generate()), "shared_folder_id": .string(folderID), "email": .string(email), "role": .string(role)])
            if case .string(let emailed)? = reply["emailed"] { return .emailed(emailed) }
            let membership = try FolderMembershipRecord.decode(reply["object"] ?? .null)
            try store.write { db in try membership.save(db) }
            return .member(membership)
        }
    }

    /// Who would gain and lose access if the list moved to `folderID` (nil: out of its shared folder).
    public func accessChange(list listID: String, toSharedFolder folderID: String?) async throws -> (gains: [UserRecord], loses: [UserRecord]) {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            var params: [String: JSONValue] = [:]
            if let folderID { params["shared_folder_id"] = .string(folderID) }
            let reply = try await transport.request("GET", "/lists/\(listID)/access_change", .object(params))
            return (try UserRecord.decodeMany(reply["gains"]), try UserRecord.decodeMany(reply["loses"]))
        }
    }

    /// Moves a list into a shared folder, out of one (nil), or between two.
    /// Changes who can see it, so it needs the server.
    public func moveList(_ listID: String, toSharedFolder folderID: String?) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock {
            var params: [String: JSONValue] = ["membership_id": .string(UUIDv7.generate())]
            params["shared_folder_id"] = folderID.map(JSONValue.string) ?? .null
            let reply = try await transport.request("POST", "/lists/\(listID)/move", .object(params))
            try applyCommandReply(reply)
        }
    }

    /// Turns a private folder into a shared one. Returns the lists left out
    /// because someone else owns them.
    @discardableResult
    public func sharePrivateFolder(_ id: String) async throws -> (folder: SharedFolderRecord, skipped: [String]) {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            let params: JSONValue = ["shared_folder_id": .string(UUIDv7.generate()), "membership_id": .string(UUIDv7.generate())]
            let reply = try await transport.request("POST", "/private_folders/\(id)/share", params)
            try store.write { db in _ = try PrivateFolderRecord.deleteOne(db, key: id) }
            try applyCommandReply(reply)
            let skipped = (reply["skipped"]?.arrayValue ?? []).compactMap(\.stringValue)
            return (try SharedFolderRecord.decode(reply["object"] ?? .null), skipped)
        }
    }

    /// Replies to online-only commands (moves, sharing a folder) change several
    /// rows at once. Apply them like live updates: they mark their path wet, so
    /// the next walk confirms everything.
    func applyCommandReply(_ reply: JSONValue) throws {
        _ = try applyLiveNow(reply["changes"]?.arrayValue ?? [])
    }

    /// Removes a shared folder and every list in it, after losing access or deleting it.
    static func removeFolderLocally(_ db: Database, _ folderID: String) throws {
        for listID in try String.fetchAll(db, sql: "SELECT id FROM lists WHERE shared_folder_id = ?", arguments: [folderID]) {
            if try Store.pending(db, .list, listID)?.kind != .delete { try Store.clearPending(db, .list, listID) }
            try removeListLocally(db, listID)
        }
        for id in try String.fetchAll(db, sql: "SELECT id FROM folder_memberships WHERE shared_folder_id = ?", arguments: [folderID])
        where try Store.pending(db, .folderMembership, id)?.kind != .delete {
            try Store.clearPending(db, .folderMembership, id)
        }
        try db.execute(sql: "DELETE FROM folder_memberships WHERE shared_folder_id = ?", arguments: [folderID])
        _ = try SharedFolderRecord.deleteOne(db, key: folderID)
    }

    /// Applies a local change to an entity: snapshot the merge base the first
    /// time it's edited, apply the change, mark it pending.
    func edit<R: SyncRecord>(_ type: R.Type, _ id: String, _ mutate: (inout R) -> Void) throws {
        try store.write { db in try edit(in: db, type, id, mutate) }
    }

    /// The same as part of a larger write: several rows change together, or none does.
    func edit<R: SyncRecord>(in db: Database, _ type: R.Type, _ id: String, _ mutate: (inout R) -> Void) throws {
        guard var row = try R.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
        let pending = try Store.pending(db, R.entityType, id)
        if pending?.kind != .create, try Store.base(db, R.entityType, id) == nil {
            try Store.setBase(db, R.entityType, id, try row.json())
        }
        let before = row
        mutate(&row)
        if let task = row as? TaskRecord, let was = before as? TaskRecord, let stamped = Self.stampingWho(task, was: was, me: userID) as? R {
            row = stamped
        }
        // Too long is refused here, before it's saved. (Something already too long can still change.)
        if (try? Self.checkSize(before, limits)) != nil { try Self.checkSize(row, limits) }
        try row.update(db)
        try Store.markPending(db, R.entityType, id, .update)
    }

    /// Who assigned or completed a to-do, filled in locally the moment we do it,
    /// as the server will (`Wx.Tasks.derive`; its copy wins when it arrives).
    /// Until then the row would name whoever did it last, or nobody: another
    /// process on the same store (`wx watch --others`, while `wx edit --assign`
    /// runs) would see the change as someone else's.
    static func stampingWho(_ task: TaskRecord, was: TaskRecord, me: String) -> TaskRecord {
        var task = task
        if task.assigneeID != was.assigneeID {
            task.assignedByID = task.assigneeID == nil ? nil : me
            if task.assigneeID == nil { task.assignedAt = nil }
        }
        if task.completed != was.completed { task.completedByID = task.completed ? me : nil }
        return task
    }

    /// Removes a list and everything in it, after losing access or deleting it.
    ///
    /// A to-do with a pending update may only be here because we moved it in
    /// locally; on the server it still lives in another list. Put it back from
    /// its last server copy and mark that list wet, so the walk sorts it out.
    static func removeListLocally(_ db: Database, _ listID: String) throws {
        let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") ?? ""
        var wet = Set<String>()

        for task in try TaskRecord.filter(Column("list_id") == listID).fetchAll(db) {
            let pending = try Store.pending(db, .task, task.id)
            if pending?.kind == .update, let base = try Store.base(db, .task, task.id),
                let original = base["list_id"]?.stringValue, original != listID {
                var restored = try TaskRecord.decode(.object(base))
                restored.revision = -1
                try restored.update(db)
                try Store.clearPending(db, .task, task.id)
                wet.insert(original)
                continue
            }
            if pending?.kind != .delete { try Store.clearPending(db, .task, task.id) }
            _ = try TaskRecord.deleteOne(db, key: task.id)
        }

        // Everything in the list (`isListChild`; to-dos are done above) and who's in it.
        for type in [.listMembership] + EntityType.allCases.filter({ $0.isListChild && $0 != .task }) {
            let ids = try String.fetchAll(db, sql: "SELECT id FROM \(type.table) WHERE list_id = ?", arguments: [listID])
            for id in ids where try Store.pending(db, type, id)?.kind != .delete {
                try Store.clearPending(db, type, id)
            }
            try db.execute(sql: "DELETE FROM \(type.table) WHERE list_id = ?", arguments: [listID])
        }
        try db.execute(sql: "DELETE FROM trash WHERE list_id = ?", arguments: [listID])
        _ = try ListRecord.deleteOne(db, key: listID)
        try markWet(db, lists: wet, me: me)
    }

    // MARK: - Sending pending changes

    public func pushPending() async throws {
        guard !isOffline else { return }
        try await withNetworkLock { try await pushPendingUnlocked() }
        try await sendUploads()
    }

    func pushPendingUnlocked() async throws {
        guard !isOffline else { return }
        for item in try store.allPending() {
            guard !isOffline else { return }
            // Its bytes are on their way (sendUploads): it's marked ready once they're there.
            if item.type == .file, uploading.contains(item.id) { continue }
            try await send(item)
        }
    }

    func send(_ item: Store.Pending) async throws {
        log("push \(item.kind.rawValue) \(item.type.rawValue) \(item.id)")
        if item.kind == .restore { return try await sendRestore(item) }
        switch item.type {
        case .task: try await send(item, as: TaskRecord.self)
        case .list: try await send(item, as: ListRecord.self)
        case .listMembership: try await send(item, as: MembershipRecord.self)
        case .privateFolder: try await send(item, as: PrivateFolderRecord.self)
        case .sharedFolder: try await send(item, as: SharedFolderRecord.self)
        case .folderMembership: try await send(item, as: FolderMembershipRecord.self)
        case .listPreference: try await send(item, as: ListPreferenceRecord.self)
        case .setting, .note, .comment, .message, .file, .subtask, .itemLink, .link, .page, .reminder, .readMarker:
            try await sendLater(item)
        case .user: try await send(item, as: UserRecord.self)
        case .root: try store.write { db in try Store.clearPending(db, item.type, item.id) }
        }
    }

    func send<R: SyncRecord>(_ item: Store.Pending, as type: R.Type) async throws {
        let path = "\(R.entityType.path)/\(item.id)"

        switch item.kind {
        case .create:
            guard let row = try store.fetch(R.self, id: item.id) else {
                try store.write { db in try Store.clearPending(db, item.type, item.id) }
                return
            }
            var params = try row.json()
            if let list = row as? ListRecord, list.sharedFolderID == nil, let mine = try myMembership(forList: list.id) {
                params["membership_id"] = .string(mine.id)
                params["sidebar_position"] = .string(mine.sidebarPosition)
                if let folder = mine.privateFolderID { params["private_folder_id"] = .string(folder) }
            }
            if let folder = row as? SharedFolderRecord, let mine = try myFolderMembership(forFolder: folder.id) {
                params["membership_id"] = .string(mine.id)
                params["sidebar_position"] = .string(mine.sidebarPosition)
            }
            let sent = try store.sending(item, params)
            do {
                let reply = try await transport.request("POST", R.entityType.path, .object(sent.json))
                try applyCreateReply(R.self, reply, for: item, sent: sent)
                sayIfGroupingWasDropped(row, reply)
            } catch let error as ApiError where error.isRefusal {
                // Refused: the list is gone, no access, or invalid. Undo the local create,
                // unless it was changed since (a correction): that's sent next.
                let undone = try store.write { db in
                    guard try Self.settle(db, item, sent: sent) else { return false }
                    if R.entityType == .list { try Self.removeListLocally(db, item.id) }
                    _ = try R.deleteOne(db, key: item.id)
                    try Store.clearPending(db, item.type, item.id)
                    return true
                }
                if undone { refused(row, error) }
            }

        case .update:
            for _ in 0..<20 {
                guard let row = try store.fetch(R.self, id: item.id),
                    let current = try store.pending(item.type, item.id)
                else {
                    try store.write { db in try Store.clearPending(db, item.type, item.id) }
                    return
                }
                do {
                    // Write against the newest server revision we know: the merge
                    // base's, which can be ahead of a parent's walked revision.
                    var params = try row.json()
                    if let baseRevision = try store.base(item.type, item.id)?["revision"] { params["revision"] = baseRevision }
                    // -1: a live update said the server has a newer copy we haven't fetched.
                    // Fetch it and merge, as after a conflict, so the write has a real revision.
                    if (params["revision"]?.intValue ?? 0) < 0 {
                        let reply = try await transport.request("GET", R.entityType.path, ["ids": [.string(item.id)]])
                        // Only the one asked for: an older server may ignore `ids` and send them all.
                        guard let theirs = reply["objects"]?.arrayValue?.first(where: { $0["id"]?.stringValue == item.id }) else {
                            log("gone \(item.type.rawValue) \(item.id): reverting")
                            try revert(R.self, id: item.id)
                            return
                        }
                        log("unconfirmed \(item.type.rawValue) \(item.id): fetched, merging")
                        try mergeConflict(R.self, id: item.id, theirs: theirs)
                        continue
                    }
                    let reply = try await transport.request("PUT", path, .object(params))
                    try applyWriteReply(reply, for: current)
                    sayIfGroupingWasDropped(row, reply)
                    return
                } catch let error as ApiError where error.status == 409 {
                    log("conflict \(item.type.rawValue) \(item.id): merging")
                    try mergeConflict(R.self, id: item.id, theirs: error.body["current"] ?? .null)
                } catch let error as ApiError where error.status == 404 {
                    // Could be the entity, or (for a move) the destination list.
                    // Don't guess: put back the server copy and let the walk decide.
                    log("gone \(item.type.rawValue) \(item.id): reverting")
                    if try revert(R.self, id: item.id, unlessNewerThan: current) { return }
                } catch let error as ApiError where error.isRefusal {
                    log("refused \(item.type.rawValue) \(item.id): \(error)")
                    // Changed again meanwhile (a correction): that's sent instead.
                    guard try revert(R.self, id: item.id, unlessNewerThan: current) else { continue }
                    refused(row, error)
                    return
                }
            }

        case .restore: try await sendRestore(item)

        case .delete:
            // Undoing it now waits for the answer (`undoDelete`).
            deleting.insert(item.id)
            defer { deleting.remove(item.id) }
            var revision = try store.base(item.type, item.id)?["revision"]?.intValue ?? 0
            for _ in 0..<20 {
                do {
                    let reply = try await transport.request("DELETE", path, ["revision": .number(Double(revision))])
                    try store.write { db in
                        try Store.clearPending(db, item.type, item.id)
                        try Store.deletedOnServer(db, item.id)
                        // In the Trash with the server's words for it (its list, the time, the revision).
                        if item.type == .task, let object = reply["object"], let list = object["list_id"]?.stringValue, try Self.canRead(db, listID: list, me: userID) {
                            try Store.storeTrashed(db, object)
                        }
                    }
                    return
                } catch let error as ApiError where error.status == 409 {
                    // Mine wins: delete it anyway, from the newer revision.
                    revision = error.body["current"]?["revision"]?.intValue ?? revision + 1
                } catch let error as ApiError where error.status == 404 {
                    // Someone deleted it first (its Trash row is theirs), or it's nothing of mine any more: the walk says.
                    try store.write { db in
                        try Store.clearPending(db, item.type, item.id)
                        if item.type == .task, let list = try String.fetchOne(db, sql: "SELECT list_id FROM trash WHERE id = ?", arguments: [item.id]) {
                            try db.execute(sql: "UPDATE trash SET prior_pending = NULL, revision = -1 WHERE id = ?", arguments: [item.id])
                            try markWet(db, lists: [list])
                        } else {
                            try db.execute(sql: "DELETE FROM trash WHERE id = ?", arguments: [item.id])
                        }
                    }
                    return
                } catch let error as ApiError where error.isRefusal {
                    try revert(R.self, id: item.id)
                    return
                }
            }
        }
    }

    /// Stores what the server returned for a write. If the entity was edited
    /// again while the request was in flight, keep the newer local fields and
    /// keep it pending, but move its revision and merge base forward.
    /// `mine`: how an entity edited since takes the server's row, when that row can hold
    /// others' changes too (a create answered late; `applyCreateReply`).
    func applyWriteReply(_ reply: JSONValue, for item: Store.Pending, again: Bool = false, merging: ((Database, JSONValue) throws -> Void)? = nil) throws {
        var changes = reply["changes"]?.arrayValue ?? []
        // An edit that changed nothing on the server (starring a starred
        // to-do) comes back with no changes; its object still answers it.
        if let object = reply["object"], object["id"]?.stringValue == item.id, object["type"]?.stringValue == item.type.rawValue,
            !changes.contains(where: { $0["id"]?.stringValue == item.id }) {
            changes.append(object)
        }
        for object in changes { log("reply: \(object["type"]?.stringValue ?? "?") \(object["id"]?.stringValue ?? "?") r\(object["revision"]?.intValue ?? -9) due \(object["due_date"]?.stringValue ?? "nil") gen \(item.generation)") }
        try store.write { db in
            for object in changes {
                guard let typeName = object["type"]?.stringValue, let type = EntityType(rawValue: typeName),
                    let id = object["id"]?.stringValue
                else { continue }

                if type == item.type, id == item.id {
                    // A parent's revision only moves when the walk has applied its
                    // subtree. A create is the exception: a brand-new parent has no
                    // subtree we haven't seen.
                    let mayAdvance = type.isLeaf || item.kind == .create
                    let now = try Store.pending(db, type, id)
                    if now?.generation == item.generation {
                        try Self.storeServerObject(db, object, keepRevision: !mayAdvance)
                        try Store.clearPending(db, type, id)
                    } else {
                        try merging?(db, object)
                        if mayAdvance { try Self.setRevision(db, type, id, object["revision"]?.intValue ?? 0) }
                        if let json = object.objectValue { try Store.setBase(db, type, id, json) }
                        if now?.kind == .create { try Store.setPendingKind(db, type, id, .update) }
                        try Store.clearSent(db, type, id)
                    }
                    // Others may have added to it since it was first sent: walk it.
                    if again, !type.isLeaf {
                        try Self.setRevision(db, type, id, -1)
                        try Self.markWet(db, lists: type == .list ? [id] : [], folders: type == .sharedFolder ? [id] : [], me: userID)
                    }
                } else if try Store.pending(db, type, id) == nil {
                    try Self.storeServerObject(db, object, keepRevision: false)
                }
            }
        }
    }

    /// The server's answer to a create: its row, which is the one sent, unless an earlier try
    /// had already made it and someone changed it since. Edits made here since it was sent are
    /// merged into it, from what was sent.
    func applyCreateReply<R: SyncRecord>(_ type: R.Type, _ reply: JSONValue, for item: Store.Pending, sent: Store.Sent) throws {
        let asSent = Store.Pending(type: item.type, id: item.id, kind: .create, generation: sent.generation)
        try applyWriteReply(reply, for: asSent, again: sent.again) { db, theirs in
            try Self.mergeConflict(db, R.self, id: item.id, base: sent.json, theirs: theirs)
        }
    }

    /// Whether a refused create is over: not changed since it was sent. Otherwise it's
    /// as if it hadn't been sent, and what it is now goes next.
    static func settle(_ db: Database, _ item: Store.Pending, sent: Store.Sent) throws -> Bool {
        guard let now = try Store.pending(db, item.type, item.id), now.generation != sent.generation else { return true }
        try Store.clearSent(db, item.type, item.id)
        // Deleted since: the server doesn't have it, so there's nothing to send.
        if now.kind == .delete { try Store.clearPending(db, item.type, item.id) }
        return false
    }

    func mergeConflict<R: SyncRecord>(_ type: R.Type, id: String, theirs: JSONValue) throws {
        try store.write { db in try Self.mergeConflict(db, type, id: id, base: try Store.base(db, R.entityType, id), theirs: theirs) }
    }

    static func mergeConflict<R: SyncRecord>(_ db: Database, _ type: R.Type, id: String, base: [String: JSONValue]?, theirs: JSONValue) throws {
        guard let theirsJSON = theirs.objectValue, let mine = try R.fetchOne(db, key: id) else { return }

        // Notes merge as documents: both sides' text edits survive.
        if var note = mine as? NoteRecord {
            let server = try NoteRecord.decode(theirs)
            let doc = try NoteDocument(bytes: note.body)
            try doc.merge(bytes: server.body)
            doc.apply(to: &note)
            note.revision = server.revision
            try note.update(db)
            try Store.setBase(db, .note, id, theirsJSON)
            return
        }

        // Pages too.
        if let page = mine as? PageRecord {
            try Self.mergePageConflict(db, mine: page, theirs: theirs)
            return
        }

        var merged = Merge.threeWay(
            base: base, mine: try mine.json(), theirs: theirsJSON, editable: R.editableFields)
        // The new base carries the server's revision for the retry. Only a
        // leaf's stored (walked) revision may jump forward.
        // Read on another device since: a chat never becomes unread again.
        if R.entityType == .listPreference, let read = theirsJSON["chat_read_through_id"]?.stringValue,
            read > merged["chat_read_through_id"]?.stringValue ?? "" {
            merged["chat_read_through_id"] = .string(read)
        }
        merged["revision"] = R.isLeaf ? theirsJSON["revision"] : .number(Double(mine.revision))
        let row = try R.decode(.object(merged))
        try row.update(db)
        try Store.setBase(db, R.entityType, id, theirsJSON)
    }

    /// The server refused the change (or the entity, or a move's destination,
    /// is gone): put back the last server copy and mark its lists wet so the
    /// next walk confirms or removes it.
    /// Not when it was changed again since `sent` (then nothing is, and it's false).
    @discardableResult
    func revert<R: SyncRecord>(_ type: R.Type, id: String, unlessNewerThan sent: Store.Pending? = nil) throws -> Bool {
        try store.write { db in
            if let sent, let now = try Store.pending(db, R.entityType, id), now.generation != sent.generation { return false }
            var lists = Set<String>()
            let current = try R.fetchOne(db, key: id)
            let base = try Store.base(db, R.entityType, id)
            for json in [try current?.json(), base].compactMap({ $0 }) {
                if let listID = json["list_id"]?.stringValue { lists.insert(listID) }
            }
            if R.entityType == .list { lists.insert(id) }

            if let base {
                var row = try R.decode(.object(base))
                row.revision = -1
                try row.save(db)
            } else if var row = current {
                row.revision = -1
                try row.update(db)
            }
            try Store.clearPending(db, R.entityType, id)
            // A refused delete: it's back, so it isn't in the Trash.
            try db.execute(sql: "DELETE FROM trash WHERE id = ?", arguments: [id])
            try markWet(db, lists: lists)
            return true
        }
    }

    func myMembership(forList listID: String) throws -> MembershipRecord? {
        try store.read { db in
            try MembershipRecord.filter(Column("list_id") == listID && Column("user_id") == userID).fetchOne(db)
        }
    }

    func myFolderMembership(forFolder folderID: String) throws -> FolderMembershipRecord? {
        try store.read { db in
            try FolderMembershipRecord.filter(Column("shared_folder_id") == folderID && Column("user_id") == userID).fetchOne(db)
        }
    }

    // MARK: - Walking the tree

    public func walk() async throws {
        guard !isOffline else { return }
        try await withNetworkLock { try await walkUnlocked() }
    }

    /// The server's root as it is now: one read, no walk. For app checks that wait for
    /// another device's write to come in the usual way (a push, then the walk) instead
    /// of syncing to fetch it: the store's root reaching this revision means it's here.
    public func serverRoot() async throws -> RootRecord {
        try RootRecord.decode(try await transport.request("GET", "/root", [:])["object"] ?? .null)
    }

    func walkUnlocked() async throws {
        guard !isOffline else { return }
        try await noteListChat()

        // The root revision held: when it's the latest, the server says `unchanged` without
        // its database (a deploy is every app asking this at once).
        let held = try store.read { db in try Int.fetchOne(db, sql: "SELECT revision FROM roots LIMIT 1") }
        let rootReply = try await transport.request("GET", "/root", held.map { $0 >= 0 ? ["since": .number(Double($0))] : [:] } ?? [:])
        if rootReply["unchanged"]?.boolValue == true {
            log("walk: root unchanged at \(held ?? -1)")
            return
        }
        let root = try RootRecord.decode(rootReply["object"] ?? .null)
        // A fingerprint of my own rows (private folders, list preferences, settings, reminders,
        // read markers). Every change in a shared list bumps my root; when this one matches the
        // last walk's, those five fetches are skipped. Nil from a server older than it.
        let personal = rootReply["personal"]?.stringValue
        let localRoot = try store.revision(of: .root, id: root.id)
        if localRoot == root.revision {
            log("walk: root unchanged at \(root.revision)")
            return
        }
        log("walk: root \(localRoot.map(String.init) ?? "new") -> \(root.revision)")

        // Everything directly under the user, in parallel.
        async let userReply = transport.request("GET", "/user", [:])
        async let membershipsReply = transport.request("GET", "/list_memberships", [:])
        async let folderMembershipsReply = transport.request("GET", "/folder_memberships", [:])
        // (What I deleted here and the server hasn't confirmed: put back before this walk, the fingerprint is the one from before.)
        let personalUnchanged = try personal != nil && store.meta(Self.personalKey) == personal && !store.holdsUnconfirmedTrash()
        async let userLevelObjects = fetchUserLevel(unless: personalUnchanged)
        let user = try UserRecord.decode(try await userReply["object"] ?? .null)
        let memberships = try MembershipRecord.decodeMany(try await membershipsReply["objects"])
        let folderMemberships = try FolderMembershipRecord.decodeMany(try await folderMembershipsReply["objects"])
        let userLevel = try await userLevelObjects

        // Memberships that disappeared: the list or folder is gone, or we lost access.
        try store.write { db in
            let listIDs = Set(memberships.map(\.id))
            for local in try MembershipRecord.filter(Column("user_id") == userID).fetchAll(db)
            where !listIDs.contains(local.id) && local.revision != 0 {
                if try Store.pending(db, .listMembership, local.id) != nil { continue }
                try Self.removeListLocally(db, local.listID)
            }
            let folderIDs = Set(folderMemberships.map(\.id))
            for local in try FolderMembershipRecord.filter(Column("user_id") == userID).fetchAll(db)
            where !folderIDs.contains(local.id) && local.revision != 0 {
                if try Store.pending(db, .folderMembership, local.id) != nil { continue }
                try Self.removeFolderLocally(db, local.sharedFolderID)
            }
            if let userLevel {
                try Self.replaceUserLevel(db, userLevel)
                try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [Self.personalKey])
                if let personal { try db.execute(sql: "INSERT INTO meta (key, value) VALUES (?, ?)", arguments: [Self.personalKey, personal]) }
            }
        }

        // Shared folders first, so a list that moved out of a folder (to us)
        // is settled before the directly shared lists are walked.
        //
        // Invitations too: a pending member downloads the
        // list or folder and everything in it, and the apps keep it hidden
        // until they accept (Store.lists() and sidebar() are accepted only).
        // So accepting shows it at once, with nothing left to download.
        let directlyShared = Set(memberships.map(\.listID))
        let changedFolderMemberships = try folderMemberships.filter {
            try store.revision(of: .folderMembership, id: $0.id) != $0.revision
        }
        // My membership's status changed (pending to accepted, or first seen):
        // walk it even if its revision matches. A list stored while pending by
        // an older version has its revision but none of its to-dos.
        let folderStatusChanged = try Set(changedFolderMemberships.filter {
            try store.fetch(FolderMembershipRecord.self, id: $0.id)?.status != $0.status
        }.map(\.sharedFolderID))
        let folders: [SharedFolderRecord] = try await fetchByIDs("/shared_folders", changedFolderMemberships.map(\.sharedFolderID))
        for folder in folders {
            if try store.revision(of: .sharedFolder, id: folder.id) == folder.revision, !folderStatusChanged.contains(folder.id) { continue }
            try await walkFolder(folder, keeping: directlyShared, everyList: folderStatusChanged.contains(folder.id))
        }

        let changed = try memberships.filter { try store.revision(of: .listMembership, id: $0.id) != $0.revision }
        log("walk: \(memberships.count) list memberships (\(changed.count) changed), \(folderMemberships.count) folder memberships (\(changedFolderMemberships.count) changed)")
        let lists: [ListRecord] = try await fetchByIDs("/lists", changed.map(\.listID))
        let statusChanged = try Set(changed.filter {
            try store.fetch(MembershipRecord.self, id: $0.id)?.status != $0.status
        }.map(\.listID))

        try await withThrowingTaskGroup(of: Void.self) { group in
            for list in lists {
                if try store.revision(of: .list, id: list.id) == list.revision, !statusChanged.contains(list.id) { continue }
                group.addTask { try await self.walkList(list) }
            }
            try await group.waitForAll()
        }

        try store.write { db in
            // Lists already up to date still need their row (first sync of a shared list we created, etc).
            for list in lists {
                if try ListRecord.fetchOne(db, key: list.id) == nil { try Self.storeIfNotPending(db, list) }
            }
            for folder in folders {
                if try SharedFolderRecord.fetchOne(db, key: folder.id) == nil { try Self.storeIfNotPending(db, folder) }
            }
            for membership in changed { try Self.storeIfNotPending(db, membership) }
            for membership in changedFolderMemberships { try Self.storeIfNotPending(db, membership) }
        }

        try await refreshCoMembers()

        try store.write { db in
            try Self.storeIfNotPending(db, user)
            try Self.pruneOrphans(db, me: userID)
            try root.save(db)
        }
    }

    /// Everything that belongs to the user alone (private folders, list
    /// preferences, settings, reminders, read markers, blocks). Thin and few, so
    /// fetched in full whenever the walk reaches the user.
    struct UserLevel: Sendable {
        var privateFolders: [PrivateFolderRecord] = []
        var listPreferences: [ListPreferenceRecord] = []
        var settings: [SettingRecord] = []
        var reminders: [ReminderRecord] = []
        var readMarkers: [ReadMarkerRecord] = []
        /// Nil from a server older than blocks (Blocks.swift).
        var blocks: [BlockRecord]? = nil
        /// My deleted lists and folders. Nil from a server older than the Trash (Trash.swift).
        var trash: JSONValue? = nil
    }

    /// The meta key for GET /root's `personal` fingerprint as of the user-level rows last stored.
    static let personalKey = "personal_fingerprint"

    func fetchUserLevel(unless unchanged: Bool) async throws -> UserLevel? {
        unchanged ? nil : try await fetchUserLevel()
    }

    func fetchUserLevel() async throws -> UserLevel {
        async let privateFolders: [PrivateFolderRecord] = fetchMany("/private_folders", [:])
        async let listPreferences: [ListPreferenceRecord] = fetchMany("/list_preferences", [:])
        async let settings: [SettingRecord] = fetchMany("/settings", [:])
        async let reminders: [ReminderRecord] = fetchMany("/reminders", [:])
        async let readMarkers: [ReadMarkerRecord] = fetchMany("/read_markers", [:])
        async let blocks = fetchBlocks()
        async let trash = fetchTrashedLists()
        return UserLevel(
            privateFolders: try await privateFolders, listPreferences: try await listPreferences,
            settings: try await settings, reminders: try await reminders, readMarkers: try await readMarkers,
            blocks: try await blocks, trash: try await trash)
    }

    static func replaceUserLevel(_ db: Database, _ level: UserLevel) throws {
        try replaceAll(db, level.privateFolders)
        try replaceAll(db, level.listPreferences)
        try replaceAll(db, level.settings)
        try replaceAll(db, level.reminders)
        try replaceAll(db, level.readMarkers)
        try replaceBlocks(db, level.blocks)
        try replaceTrashedLists(db, level.trash)
    }

    /// Makes the local rows of one user-level type match the server's: removes
    /// the ones it no longer has (unless they have local changes) and stores the rest.
    static func replaceAll<R: SyncRecord>(_ db: Database, _ objects: [R]) throws {
        let serverIDs = Set(objects.map(\.id))
        for local in try R.fetchAll(db) where !serverIDs.contains(local.id) && local.revision != 0 {
            if try Store.pending(db, R.entityType, local.id) != nil { continue }
            _ = try R.deleteOne(db, key: local.id)
        }
        for object in objects { try storeIfNotPending(db, object) }
    }

    /// Walks a shared folder: its lists (full, they're thin) and its members.
    /// Lists we can also reach directly are left for the direct walk.
    /// `everyList`: walk each list even when its revision matches (my membership's status changed).
    func walkFolder(_ folder: SharedFolderRecord, keeping directlyShared: Set<String>, everyList: Bool = false) async throws {
        async let listsReply = transport.request("GET", "/lists", ["shared_folder_id": .string(folder.id)])
        async let membersReply = transport.request("GET", "/folder_memberships", ["shared_folder_id": .string(folder.id)])
        let lists = try ListRecord.decodeMany(try await listsReply["objects"])
        let members = try FolderMembershipRecord.decodeMany(try await membersReply["objects"])
        log("walk: folder \"\(folder.title)\" r\(folder.revision): \(lists.count) lists")

        let late = try store.write { db -> Bool in
            if try Self.holdsNewer(db, folder) { return true }
            let serverIDs = Set(lists.map(\.id))
            for localID in try String.fetchAll(db, sql: "SELECT id FROM lists WHERE shared_folder_id = ?", arguments: [folder.id])
            where !serverIDs.contains(localID) && !directlyShared.contains(localID) {
                if try Store.pending(db, .list, localID) != nil { continue }
                try Self.removeListLocally(db, localID)
            }
            return false
        }
        if late { return log("walk: folder \"\(folder.title)\" r\(folder.revision): held newer by now") }

        for list in lists where try everyList || store.revision(of: .list, id: list.id) != list.revision {
            try await walkList(list)
        }

        try store.write { db in
            if try Self.holdsNewer(db, folder) { return }
            let memberIDs = Set(members.map(\.id))
            for local in try FolderMembershipRecord.filter(Column("shared_folder_id") == folder.id).fetchAll(db)
            where !memberIDs.contains(local.id) && local.userID != userID {
                _ = try FolderMembershipRecord.deleteOne(db, key: local.id)
            }
            for member in members where member.userID != userID { try Self.storeIfNotPending(db, member) }
            // The folder's own revision last: its subtree is applied.
            try Self.storeIfNotPending(db, folder)
        }
    }

    /// One kind of list child as the server has it: every live id with its
    /// revision, and the full objects for the ones that changed.
    struct Children<R: SyncRecord>: Sendable {
        var serverRevisions: [String: Int]
        var fetched: [R]
    }

    /// `combined`: GET /lists/:id/children's `revisions` (every kind, by path), when the server has it.
    func fetchChildren<R: SyncRecord>(_ type: R.Type, listID: String, combined: JSONValue? = nil) async throws -> Children<R> {
        let path = R.entityType.path
        let revisions: [JSONValue]
        if let combined {
            revisions = combined[R.entityType.table]?.arrayValue ?? []
        } else {
            revisions = try await transport.request("GET", "\(path)/revisions", ["list_id": .string(listID)])["revisions"]?.arrayValue ?? []
        }
        let serverRevisions = Dictionary(
            revisions.compactMap { r -> (String, Int)? in
                guard let id = r["id"]?.stringValue, let rev = r["revision"]?.intValue else { return nil }
                return (id, rev)
            }, uniquingKeysWith: { a, _ in a })
        let changedIDs = try store.read { db in
            try serverRevisions.compactMap { id, rev -> String? in
                if try Store.pending(db, R.entityType, id) != nil { return nil }
                let local = try Int.fetchOne(db, sql: "SELECT revision FROM \(R.entityType.table) WHERE id = ?", arguments: [id])
                return local == rev ? nil : id
            }
        }
        return Children(serverRevisions: serverRevisions, fetched: try await fetchByIDs(path, changedIDs))
    }

    /// Removes children the server no longer has in this list (deleted, moved
    /// away, no access), then stores what changed.
    static func applyChildren<R: SyncRecord>(_ db: Database, _ children: Children<R>, listID: String) throws {
        let ids = try String.fetchAll(db, sql: "SELECT id FROM \(R.entityType.table) WHERE list_id = ?", arguments: [listID])
        for id in ids where children.serverRevisions[id] == nil {
            if try Store.pending(db, R.entityType, id) != nil { continue }
            _ = try R.deleteOne(db, key: id)
        }
        for object in children.fetched { try storeIfNotPending(db, object) }
    }

    /// Whether the server answers GET /lists/:id/children (a list's children in one request).
    /// Older servers (self-hosted ones not updated yet) answer no_route; then each kind is asked.
    var listChildrenInOne = true

    /// GET /lists/:id/children, or nil when the server is older than it.
    func listChildren(_ listID: String) async throws -> JSONValue? {
        guard listChildrenInOne else { return nil }
        do {
            return try await transport.request("GET", "/lists/\(listID)/children", ["trash": true])
        } catch let error as ApiError where error.status == 404 && error.code == "no_route" {
            listChildrenInOne = false
            return nil
        }
    }

    func walkList(_ list: ListRecord) async throws {
        let combined = try await listChildren(list.id)
        let revisions = combined.map { $0["revisions"] ?? .object([:]) }
        async let tasksPart = fetchChildren(TaskRecord.self, listID: list.id, combined: revisions)
        async let notesPart = fetchChildren(NoteRecord.self, listID: list.id, combined: revisions)
        async let commentsPart = fetchChildren(CommentRecord.self, listID: list.id, combined: revisions)
        async let filesPart = fetchChildren(FileRecord.self, listID: list.id, combined: revisions)
        async let subtasksPart = fetchChildren(SubtaskRecord.self, listID: list.id, combined: revisions)
        async let linksPart = fetchChildren(ItemLinkRecord.self, listID: list.id, combined: revisions)
        async let webLinksPart = fetchChildren(LinkRecord.self, listID: list.id, combined: revisions)
        async let pagesPart = fetchChildren(PageRecord.self, listID: list.id, combined: revisions)
        async let messagesPart = fetchMessages(listID: list.id, combined: revisions)
        async let membersReply = combined != nil
            ? ["objects": combined?["members"] ?? .array([])]
            : transport.request("GET", "/list_memberships", ["list_id": .string(list.id)])

        async let trashPart = fetchTrash(combined != nil ? revisions : nil)

        let tasks = try await tasksPart
        let trash = try await trashPart
        let notes = try await notesPart
        let comments = try await commentsPart
        let files = try await filesPart
        let subtasks = try await subtasksPart
        let links = try await linksPart
        let webLinks = try await webLinksPart
        let pages = try await pagesPart
        let messages = try await messagesPart
        let members = try MembershipRecord.decodeMany((try await membersReply)["objects"])
        log("walk: list \"\(list.title)\" r\(list.revision): \(tasks.serverRevisions.count) to-dos, \(tasks.fetched.count) fetched")

        try store.write { db in
            if try Self.holdsNewer(db, list) { return log("walk: list \"\(list.title)\" r\(list.revision): held newer by now") }
            try Self.applyChildren(db, tasks, listID: list.id)
            try Self.applyTrash(db, trash, listID: list.id)
            try Self.applyChildren(db, notes, listID: list.id)
            try Self.applyChildren(db, comments, listID: list.id)
            try Self.applyChildren(db, files, listID: list.id)
            try Self.applyChildren(db, subtasks, listID: list.id)
            try Self.applyChildren(db, links, listID: list.id)
            try Self.applyChildren(db, webLinks, listID: list.id)
            try Self.applyChildren(db, pages, listID: list.id)
            try Self.foldLocalPages(db)
            if let messages { try Self.applyChildren(db, messages, listID: list.id) }

            let memberIDs = Set(members.map(\.id))
            for local in try MembershipRecord.filter(Column("list_id") == list.id).fetchAll(db)
            where !memberIDs.contains(local.id) && local.userID != userID {
                _ = try MembershipRecord.deleteOne(db, key: local.id)
            }
            for member in members where member.userID != userID { try Self.storeIfNotPending(db, member) }

            // The list's own revision last: its subtree is applied.
            try Self.storeIfNotPending(db, list)
        }
    }

    /// Profiles of everyone sharing a list with us, for names and assignees.
    func refreshCoMembers() async throws {
        let ids = try store.read { db in
            try String.fetchAll(db, sql: "SELECT user_id FROM list_memberships UNION SELECT user_id FROM folder_memberships")
        }
        let users: [UserRecord] = try await fetchByIDs("/users", ids)
        try store.write { db in
            for user in users where user.id != userID {
                var u = user
                u.revision = -1  // Not part of our tree; never compared.
                try u.save(db)
            }
        }
    }

    func fetchMany<R: SyncRecord>(_ path: String, _ params: JSONValue) async throws -> [R] {
        try R.decodeMany(try await transport.request("GET", path, params)["objects"])
    }

    func fetchByIDs<R: SyncRecord>(_ path: String, _ ids: [String]) async throws -> [R] {
        guard !ids.isEmpty else { return [] }
        let batches = stride(from: 0, to: ids.count, by: Self.batchSize).map {
            Array(ids[$0..<min($0 + Self.batchSize, ids.count)])
        }
        return try await withThrowingTaskGroup(of: [R].self) { group in
            for batch in batches {
                group.addTask {
                    try await self.fetchMany(path, R.entityType.isListChild && R.entityType != .task ? ["ids": .array(batch.map(JSONValue.string)), "trash": true] : ["ids": .array(batch.map(JSONValue.string))])
                }
            }
            var all: [R] = []
            for try await part in group { all += part }
            return all
        }
    }

    /// Stores a fetched object unless it has local changes, or we already have
    /// it at the same or a newer revision. (-1 means "unconfirmed", so anything wins.)
    static func storeIfNotPending<R: SyncRecord>(_ db: Database, _ record: R) throws {
        if try Store.pending(db, R.entityType, record.id) != nil { return }
        if let local = try Int.fetchOne(db, sql: "SELECT revision FROM \(R.entityType.table) WHERE id = ?", arguments: [record.id]),
            local >= 0, record.revision <= local {
            return
        }
        try record.save(db)
    }

    /// Whether the store got past this list or folder while the server's answer about it was on its way: another process
    /// with the same store synced it meanwhile (`wx watch` beside other `wx` commands; the network lock is one process's).
    /// That answer is old: applied, it would take out what came since, under a revision that says nothing is missing.
    static func holdsNewer<R: SyncRecord>(_ db: Database, _ parent: R) throws -> Bool {
        let held = try Int.fetchOne(db, sql: "SELECT revision FROM \(R.entityType.table) WHERE id = ?", arguments: [parent.id])
        return (held ?? -1) > parent.revision
    }

    static func setRevision(_ db: Database, _ type: EntityType, _ id: String, _ revision: Int) throws {
        try db.execute(sql: "UPDATE \(type.table) SET revision = ? WHERE id = ?", arguments: [revision, id])
    }

    /// Stores an object from the server. Deleted objects are removed.
    /// With `keepRevision`, an existing row keeps its revision and a new row
    /// gets -1 so the next walk refetches it (wet paint).
    static func storeServerObject(_ db: Database, _ object: JSONValue, keepRevision: Bool) throws {
        guard let typeName = object["type"]?.stringValue, let type = EntityType(rawValue: typeName),
            let id = object["id"]?.stringValue
        else { return }
        // One of my own rows, outside a walk: the fingerprint says what the last walk fetched, and this isn't in it. (Were the
        // row gone again by the next walk, the server's would be that one again, and the row would stay here.)
        switch type {
        case .privateFolder, .listPreference, .setting, .reminder, .readMarker: try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [personalKey])
        default: break
        }

        let gone = object["gone"]?.boolValue == true
        let deleted = object["deleted_at"].map { $0 != .null } ?? false
        if gone || deleted {
            switch type {
            case .list: try removeListLocally(db, id)
            case .task:
                let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") ?? ""
                if !gone, let list = object["list_id"]?.stringValue, try canRead(db, listID: list, me: me) {
                    // Deleted: in the Trash. (As wet paint its revision isn't believed: the walk reads it.)
                    try Store.storeTrashed(db, object, revision: keepRevision ? -1 : nil)
                } else {
                    _ = try TaskRecord.deleteOne(db, key: id)
                    try Store.forgetTrashed(db, id)
                }
            case .listMembership:
                if let m = try MembershipRecord.fetchOne(db, key: id) {
                    let mine = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'")
                    if m.userID == mine { try removeListLocally(db, m.listID) } else { _ = try MembershipRecord.deleteOne(db, key: id) }
                }
            case .sharedFolder: try removeFolderLocally(db, id)
            case .folderMembership:
                if let m = try FolderMembershipRecord.fetchOne(db, key: id) {
                    let mine = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'")
                    if m.userID == mine { try removeFolderLocally(db, m.sharedFolderID) } else { _ = try FolderMembershipRecord.deleteOne(db, key: id) }
                }
            case .privateFolder:
                try db.execute(sql: "UPDATE list_memberships SET private_folder_id = NULL WHERE private_folder_id = ?", arguments: [id])
                _ = try PrivateFolderRecord.deleteOne(db, key: id)
            case .listPreference, .setting, .note, .comment, .message, .file, .subtask, .itemLink, .link, .page, .reminder, .readMarker:
                try db.execute(sql: "DELETE FROM \(type.table) WHERE id = ?", arguments: [id])
            case .root, .user: break
            }
            return
        }

        func save<R: SyncRecord>(_ type: R.Type) throws {
            var record = try R.decode(object)
            if keepRevision {
                let local = try Int.fetchOne(db, sql: "SELECT revision FROM \(R.entityType.table) WHERE id = ?", arguments: [id])
                // A late live update must not overwrite something we already know is as new or newer.
                if let local, local >= 0, record.revision <= local { return }
                record.revision = local ?? -1
            }
            try record.save(db)
        }

        // Write replies are authoritative. Live updates can be late, so they may
        // only touch what this device can still see: a list, its to-dos and its
        // other members need my membership (of the list, or of its shared
        // folder), accepted or still an invitation.
        let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") ?? ""
        func anyFolderMembership(_ folderID: String) throws -> Bool {
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM folder_memberships WHERE shared_folder_id = ? AND user_id = ?)",
                arguments: [folderID, me]) ?? false
        }
        func listMembership(_ listID: String) throws -> Bool {
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM list_memberships WHERE list_id = ? AND user_id = ?)",
                arguments: [listID, me]) ?? false
        }

        switch type {
        case .task:
            let listID = object["list_id"]?.stringValue ?? ""
            // (Not readable also when we don't have the list yet.)
            if keepRevision, try !Self.canRead(db, listID: listID, me: me) {
                // Moved somewhere we can't see, or a list we don't have yet: the walk sorts it out.
                _ = try TaskRecord.deleteOne(db, key: id)
                return
            }
            try save(TaskRecord.self)
        case .list:
            if keepRevision {
                let folderID = object["shared_folder_id"]?.stringValue
                let visible = try folderID.map(anyFolderMembership) ?? listMembership(id)
                if !visible {
                    // Moved out of our reach (into a folder we're not in, say).
                    if try ListRecord.fetchOne(db, key: id) != nil, try Store.pending(db, .list, id) == nil {
                        try removeListLocally(db, id)
                    }
                    return
                }
            }
            try save(ListRecord.self)
        case .listMembership:
            let listID = object["list_id"]?.stringValue ?? ""
            if keepRevision, object["user_id"]?.stringValue != me, try !Self.canRead(db, listID: listID, me: me) { return }
            try save(MembershipRecord.self)
        case .privateFolder:
            if object["user_id"]?.stringValue != me { return }
            try save(PrivateFolderRecord.self)
        case .listPreference:
            if object["user_id"]?.stringValue != me { return }
            try save(ListPreferenceRecord.self)
        case .setting, .note, .comment, .message, .file, .subtask, .itemLink, .link, .page, .reminder, .readMarker:
            try storeLaterType(db, object, keepRevision: keepRevision, me: me)
        case .sharedFolder:
            if keepRevision, try !anyFolderMembership(id) { return }
            try save(SharedFolderRecord.self)
        case .folderMembership:
            let folderID = object["shared_folder_id"]?.stringValue ?? ""
            if keepRevision, object["user_id"]?.stringValue != me, try !anyFolderMembership(folderID) { return }
            try save(FolderMembershipRecord.self)
        case .user: try save(UserRecord.self)
        case .root: break
        }
    }

    /// Deletes anything not reachable through one of my memberships: lists and
    /// folders with no membership of mine, and their to-dos and co-members.
    /// A pending membership counts: an invitation downloads the list (hidden
    /// until accepted). Rows with pending changes are left for the push to resolve.
    static func pruneOrphans(_ db: Database, me: String) throws {
        let anyFolder = "SELECT shared_folder_id FROM folder_memberships WHERE user_id = :me"

        // Lists whose to-dos I can read (accepted or invited).
        let readable = """
            SELECT id FROM lists WHERE
              (shared_folder_id IS NULL AND id IN (SELECT list_id FROM list_memberships WHERE user_id = :me))
              OR shared_folder_id IN (\(anyFolder))
            """
        let notPending = "NOT IN (SELECT entity_id FROM pending WHERE entity_type = :type)"
        func prune(_ sql: String, _ type: EntityType) throws {
            try db.execute(sql: sql + " AND id \(notPending)", arguments: ["me": me, "type": type.rawValue])
        }
        try prune("DELETE FROM tasks WHERE list_id NOT IN (\(readable))", .task)
        try prune("DELETE FROM trash WHERE type = 'task' AND list_id NOT IN (\(readable))", .task)
        for type in EntityType.allCases where type.isListChild && type != .task {
            try prune("DELETE FROM \(type.table) WHERE list_id NOT IN (\(readable))", type)
        }
        try prune("DELETE FROM list_memberships WHERE user_id != :me AND list_id NOT IN (\(readable))", .listMembership)
        try prune("DELETE FROM folder_memberships WHERE user_id != :me AND shared_folder_id NOT IN (\(anyFolder))", .folderMembership)
        try prune(
            """
            DELETE FROM lists WHERE NOT (
              id IN (SELECT list_id FROM list_memberships WHERE user_id = :me)
              OR (shared_folder_id IS NOT NULL AND shared_folder_id IN (\(anyFolder))))
            """, .list)
        try prune("DELETE FROM shared_folders WHERE id NOT IN (\(anyFolder))", .sharedFolder)
        try prune("DELETE FROM users WHERE id != :me AND id NOT IN (SELECT user_id FROM list_memberships UNION SELECT user_id FROM folder_memberships)", .user)
    }

    // MARK: - Live updates

    /// Applies objects pushed by the server. With the update's `revisions`,
    /// a change that is the only one since what this device holds is applied
    /// with them and needs no walk (`LiveRevisions`); otherwise it's wet
    /// paint: entities with pending local changes are skipped, the path is
    /// marked, and the walk reconciles. Returns whether a walk is needed
    /// (false while a sync is under way: the update waits for it, and its
    /// end asks for the walk if one is still needed).
    @discardableResult
    public func applyLive(_ objects: [JSONValue], revisions: JSONValue? = nil) throws -> Bool {
        guard !isOffline else { return false }
        if networkBusy {
            queuedLive.append((objects, revisions))
            return false
        }
        return try applyLiveNow(objects, revisions: revisions)
    }

    /// How many live updates were applied without a walk, and how many needed one (for logs and load tests).
    public private(set) var liveCounts = (applied: 0, walked: 0)
    /// Why live updates needed a walk, ids and numbers left out ("task at N, now N"), with how often.
    public private(set) var liveWalkReasons: [String: Int] = [:]

    /// The live counts so far, starting them again from zero (a load test measures one phase).
    public func takeLiveCounts() -> (applied: Int, walked: Int, reasons: [String: Int]) {
        defer { liveCounts = (0, 0); liveWalkReasons = [:]; walkWhy = [:] }
        return (liveCounts.applied, liveCounts.walked, liveWalkReasons.merging(walkWhy.map { ("walk \($0.key)", $0.value) }) { a, _ in a })
    }

    func applyLiveNow(_ objects: [JSONValue], revisions: JSONValue? = nil) throws -> Bool {
        guard !isOffline else { return false }
        if revisions != nil {
            let plan = try store.write { db -> LivePlan in
                let rootID = try String.fetchOne(db, sql: "SELECT id FROM roots LIMIT 1")
                let plan = try LiveRevisions.plan(
                    objects: objects, revisions: revisions, rootID: rootID,
                    held: { key in
                        guard let type = EntityType(rawValue: key.type) else { return nil }
                        return try Int.fetchOne(db, sql: "SELECT revision FROM \(type.table) WHERE id = ?", arguments: [key.id])
                    },
                    pending: { key in
                        guard let type = EntityType(rawValue: key.type) else { return false }
                        return try Store.pending(db, type, key.id) != nil
                    })
                guard case .apply(let indexes, let set) = plan else { return plan }
                for index in indexes { try Self.storeServerObject(db, objects[index], keepRevision: false) }
                for (key, revision) in set {
                    guard let type = EntityType(rawValue: key.type) else { continue }
                    try db.execute(sql: "UPDATE \(type.table) SET revision = ? WHERE id = ?", arguments: [revision, key.id])
                }
                return plan
            }
            switch plan {
            case .apply(let indexes, let set):
                liveCounts.applied += 1
                log("live: applied \(indexes.count) objects, \(set.count) revisions, no walk")
                return false
            case .walk(let reason):
                liveCounts.walked += 1
                walkOwed = true
                let kind = reason.replacingOccurrences(of: #"[0-9a-f]{8}-[0-9a-f-]{27}|-?\d+"#, with: "N", options: .regularExpression)
                liveWalkReasons[kind, default: 0] += 1
                log("live: walk (\(reason))")
            }
        }
        try applyWetPaint(objects)
        walkOwed = true
        return true
    }

    func applyWetPaint(_ objects: [JSONValue]) throws {
        for object in objects {
            let label = (object["title"]?.stringValue ?? object["status"]?.stringValue ?? (object["gone"] == true ? "gone" : "")) + " r\(object["revision"]?.intValue ?? -9) due \(object["due_date"]?.stringValue ?? "nil")"
            log("live: \(object["type"]?.stringValue ?? "?") \(object["id"]?.stringValue ?? "?") \(label)")
        }
        try store.write { db in
            var wetLists = Set<String>()
            var wetFolders = Set<String>()
            var wetUser = false
            for object in objects {
                guard let typeName = object["type"]?.stringValue, let type = EntityType(rawValue: typeName),
                    let id = object["id"]?.stringValue
                else { continue }

                // Every list and folder this object touches, before and after.
                switch type {
                case .task:
                    if let old = try String.fetchOne(db, sql: "SELECT list_id FROM tasks WHERE id = ?", arguments: [id]) {
                        wetLists.insert(old)
                    }
                    if let new = object["list_id"]?.stringValue { wetLists.insert(new) }
                case .list:
                    wetLists.insert(id)
                    if let old = try String.fetchOne(db, sql: "SELECT shared_folder_id FROM lists WHERE id = ?", arguments: [id]) {
                        wetFolders.insert(old)
                    }
                    if let new = object["shared_folder_id"]?.stringValue { wetFolders.insert(new) }
                case .listMembership:
                    if let listID = object["list_id"]?.stringValue { wetLists.insert(listID) }
                case .sharedFolder:
                    wetFolders.insert(id)
                case .folderMembership:
                    if let folderID = object["shared_folder_id"]?.stringValue { wetFolders.insert(folderID) }
                case .note, .comment, .message, .file, .subtask, .itemLink, .link, .page:
                    if let old = try String.fetchOne(db, sql: "SELECT list_id FROM \(type.table) WHERE id = ?", arguments: [id]) {
                        wetLists.insert(old)
                    }
                    if let new = object["list_id"]?.stringValue { wetLists.insert(new) }
                case .privateFolder, .listPreference, .setting, .reminder, .readMarker, .root, .user:
                    wetUser = true
                }

                if try Store.pending(db, type, id) != nil { continue }
                try Self.storeServerObject(db, object, keepRevision: true)
            }
            try Self.markWet(db, lists: wetLists, folders: wetFolders, me: userID)
            if wetUser { try db.execute(sql: "UPDATE roots SET revision = -1") }
        }
    }

    /// Live updates can arrive out of order, or after a walk has already
    /// applied something newer. So wet paint marks its path (root, my
    /// membership, the list) as unconfirmed, and the next walk re-dries
    /// exactly those lists from the server.
    func markWet(_ db: Database, lists: Set<String>) throws {
        try Self.markWet(db, lists: lists, me: userID)
    }

    /// Marks the path to these lists and folders unconfirmed: the root, my
    /// memberships, the folders and the lists. A list in a shared folder is
    /// reached through the folder, so its folder is marked too.
    static func markWet(_ db: Database, lists: Set<String>, folders: Set<String> = [], me: String) throws {
        guard !lists.isEmpty || !folders.isEmpty else { return }
        try db.execute(sql: "UPDATE roots SET revision = -1")
        var allFolders = folders
        for listID in lists {
            try db.execute(sql: "UPDATE lists SET revision = -1 WHERE id = ?", arguments: [listID])
            try db.execute(
                sql: "UPDATE list_memberships SET revision = -1 WHERE list_id = ? AND user_id = ?",
                arguments: [listID, me])
            if let folder = try String.fetchOne(db, sql: "SELECT shared_folder_id FROM lists WHERE id = ?", arguments: [listID]) {
                allFolders.insert(folder)
            }
        }
        for folderID in allFolders {
            try db.execute(sql: "UPDATE shared_folders SET revision = -1 WHERE id = ?", arguments: [folderID])
            try db.execute(
                sql: "UPDATE folder_memberships SET revision = -1 WHERE shared_folder_id = ? AND user_id = ?",
                arguments: [folderID, me])
        }
    }

    /// Listens for live updates on a socket transport until cancelled.
    public func startLiveUpdates(from transport: SocketTransport) async {
        liveTask?.cancel()
        let messages = await transport.subscribe("user:\(userID)")
        liveTask = _Concurrency.Task { [weak self] in
            for await message in messages {
                guard let self else { return }
                switch message.event {
                case "change":
                    let objects = message.payload["objects"]?.arrayValue ?? []
                    await self.log("live: \(objects.map { $0["type"]?.stringValue ?? "?" }.joined(separator: ","))")
                    let walk = (try? await self.applyLive(objects, revisions: message.payload["revisions"])) ?? true
                    if walk { await self.liveChangeHandler?() }
                    if LiveRevisions.isAboutTheAccount(message.payload) { NotificationCenter.default.post(name: .wxAccountChanged, object: nil) }
                default: break  // "reminder" is ignored: each device rings its own.
                }
            }
        }
    }

    public func stopLiveUpdates() {
        liveTask?.cancel()
        liveTask = nil
    }
}

extension SyncRecord {
    static func decodeMany(_ value: JSONValue?) throws -> [Self] {
        try (value?.arrayValue ?? []).map { try Self.decode($0) }
    }
}
