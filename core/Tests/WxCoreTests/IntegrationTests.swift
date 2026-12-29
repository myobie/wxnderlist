import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import WxCore

/// End-to-end tests against a running dev server. Skipped unless
/// `WX_SERVER_URL` is set, for example `WX_SERVER_URL=http://localhost:4000`.
let serverURL = ProcessInfo.processInfo.environment["WX_SERVER_URL"].flatMap(URL.init(string:))

/// One simulated device: its own store, socket and engine.
/// A thread-safe box for values set from callbacks.
final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func set(_ v: T) { lock.withLock { value = v } }
    func get() -> T? { lock.withLock { value } }
}

struct Device {
    let engine: SyncEngine
    let transport: SocketTransport
    var store: Store { engine.store }

    static func signIn(_ name: String, email: String? = nil) async throws -> Device {
        let email = email ?? "\(name)-\(UUIDv7.generate())@example.com"
        let session = try await DevAuth.signIn(baseURL: serverURL!, email: email, name: name)
        let transport = SocketTransport(baseURL: serverURL!, token: session.token, userID: session.userID)
        let engine = try SyncEngine(store: try Store(), transport: transport, userID: session.userID)
        return Device(engine: engine, transport: transport)
    }

    static func with(_ session: DevAuth.Session) async throws -> Device {
        let transport = SocketTransport(baseURL: serverURL!, token: session.token, userID: session.userID)
        return Device(engine: try SyncEngine(store: try Store(), transport: transport, userID: session.userID), transport: transport)
    }

    /// A second device for the same account.
    func anotherDevice(email: String) async throws -> Device {
        try await Device.signIn("same", email: email)
    }

    /// A list's name as the server has it, past our own decryption.
    func rawTitle(ofList id: String) async throws -> String {
        let reply = try await transport.request("GET", "/lists", ["ids": .array([.string(id)])])
        return reply["objects"]?.arrayValue?.first?["title"]?.stringValue ?? "missing"
    }

    func email() throws -> String { try store.fetch(UserRecord.self, id: engine.userID)!.email }
}

@Suite(.enabled(if: serverURL != nil), .serialized)
struct IntegrationTests {
    @Test func firstSyncBringsTheInbox() async throws {
        let ann = try await Device.signIn("ann")
        try await ann.engine.sync()

        let lists = try ann.store.lists()
        #expect(lists.map(\.title) == ["Inbox"])
        #expect(lists.first?.isInbox == true)
        #expect(try ann.store.pending(.list, lists[0].id) == nil)
    }

    /// Frames bigger than a socket read arrive whole, both ways: a 40 KB comment sent, and read
    /// back by another device.
    @Test func framesBiggerThanTheSocketBuffer() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Big")
        let task = try await phone.engine.createTask(listID: list.id, title: "Long comment")
        let text = String(repeating: "🦄", count: 10_000)  // 10,000 characters, 40 KB
        let comment = try await phone.engine.addComment(to: task.id, text: text)
        try await phone.engine.sync()
        #expect(try phone.store.allPending().isEmpty)
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        #expect(try laptop.store.fetch(CommentRecord.self, id: comment.id)?.text == text)
    }

    @Test func createSyncAndSeeItOnAnotherDevice() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        let task = try await phone.engine.createTask(listID: list.id, title: "Oat milk")
        try await phone.engine.sync()

        #expect(try phone.store.allPending().isEmpty)
        #expect(try phone.store.fetch(TaskRecord.self, id: task.id)?.revision == 1)

        try await phone.engine.sync()  // first walk after the writes
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        #expect(try laptop.store.lists().map(\.title).sorted() == ["Groceries", "Inbox"])
        #expect(try laptop.store.tasks(inList: list.id).map(\.title) == ["Oat milk"])
    }

    @Test func offlineEditsToDifferentFieldsBothSurvive() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        let task = try await phone.engine.createTask(listID: list.id, title: "Milk")
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        await phone.engine.setOffline(true)
        try await phone.engine.updateTask(task.id) { $0.title = "Oat milk" }
        try await laptop.engine.updateTask(task.id) { $0.starred = true }
        try await laptop.engine.sync()

        await phone.engine.setOffline(false)
        try await phone.engine.sync()
        try await laptop.engine.sync()

        for device in [phone, laptop] {
            let t = try device.store.fetch(TaskRecord.self, id: task.id)
            #expect(t?.title == "Oat milk")
            #expect(t?.starred == true)
        }
    }

    @Test func sameFieldConflictKeepsTheLastSave() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        let task = try await phone.engine.createTask(listID: list.id, title: "Milk")
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        await phone.engine.setOffline(true)
        try await phone.engine.updateTask(task.id) { $0.title = "Oat milk" }
        try await laptop.engine.updateTask(task.id) { $0.title = "Almond milk" }
        try await laptop.engine.sync()
        await phone.engine.setOffline(false)
        try await phone.engine.sync()
        try await laptop.engine.sync()

        #expect(try phone.store.fetch(TaskRecord.self, id: task.id)?.title == "Oat milk")
        #expect(try laptop.store.fetch(TaskRecord.self, id: task.id)?.title == "Oat milk")
    }

    @Test func invitingAnAddressWithNoAccountEmailsThemALink() async throws {
        let ann = try await Device.signIn("ann")
        let list = try await ann.engine.createList(title: "Groceries")
        try await ann.engine.sync()
        let address = "nobody-\(UUIDv7.generate())@example.com"
        let invited = try await ann.engine.invite(email: address, toList: list.id)
        guard case .emailed(let to) = invited else { Issue.record("expected an emailed invitation, got \(invited)"); return }
        #expect(to == address)
        // No one to show as a member yet: they join with the link in the email.
        try await ann.engine.sync()
        #expect(try ann.store.memberships(ofList: list.id).count == 1)
        #expect(InviteTokens.emailedNote([to]) == "Emailed an invitation to \(address). They join with the link in it.")
        // It waits under Waiting to Join until it's used; cancelled, it's gone.
        let waiting = try await ann.engine.emailedInvitations(.list(list.id))
        #expect(waiting.map(\.email) == [address] && waiting.allSatisfy(\.canCancel))
        try await ann.engine.cancelEmailedInvitation(waiting[0].id)
        #expect(try await ann.engine.emailedInvitations(.list(list.id)).isEmpty)
    }

    @Test func sharingMovingAndLosingAccess() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()
        let shared = try await ann.engine.createList(title: "Shared")
        let privateList = try await ann.engine.createList(title: "Private")
        let task = try await ann.engine.createTask(listID: shared.id, title: "Movable")
        try await ann.engine.sync()

        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: shared.id).member)
        try await bob.engine.sync()
        #expect(try bob.store.myMemberships().contains { $0.id == invite.id && $0.status == "pending" })
        // Invited, not yet accepted: the list already downloads, so Accept opens it at once.
        #expect(try bob.store.tasks(inList: shared.id).map(\.title) == ["Movable"])

        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.tasks(inList: shared.id).map(\.title) == ["Movable"])

        // Ann moves the to-do into a list Bob can't see.
        try await ann.engine.moveTask(task.id, toList: privateList.id)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.fetch(TaskRecord.self, id: task.id) == nil)
        #expect(try ann.store.fetch(TaskRecord.self, id: task.id)?.listID == privateList.id)

        // Ann removes Bob; his copy of the list goes away.
        try await ann.engine.sync()
        let bobsMembership = try ann.store.memberships(ofList: shared.id).first { $0.userID == bob.engine.userID }!
        try await ann.engine.removeMembership(bobsMembership.id)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.fetch(ListRecord.self, id: shared.id) == nil)
    }

    @Test func liveUpdatesArriveWithoutAWalk() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        try await phone.engine.sync()
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        await laptop.engine.startLiveUpdates(from: laptop.transport)

        let task = try await phone.engine.createTask(listID: list.id, title: "Pushed")
        try await phone.engine.pushPending()

        var seen: TaskRecord?
        for _ in 0..<50 where seen == nil {
            try await Task.sleep(for: .milliseconds(20))
            seen = try laptop.store.fetch(TaskRecord.self, id: task.id)
        }
        #expect(seen?.title == "Pushed")
        // The only change since: applied with the server's revisions, so the root matches and no walk is needed.
        #expect(seen?.revision == 1)
        #expect(await laptop.engine.liveCounts.applied == 1)
        #expect(try await rootsMatch(laptop))

        // A change to it: the same, at the bumped revision.
        try await phone.engine.updateTask(task.id) { $0.title = "Pushed again" }
        try await phone.engine.pushPending()
        let server = try await serverRevision(laptop, "/tasks", task.id)
        var renamed: TaskRecord?
        for _ in 0..<50 where renamed?.title != "Pushed again" {
            try await Task.sleep(for: .milliseconds(20))
            renamed = try laptop.store.fetch(TaskRecord.self, id: task.id)
        }
        #expect(renamed?.revision == server)
        #expect(await laptop.engine.liveCounts.applied == 2)
        #expect(await laptop.engine.liveCounts.walked == 0)
        #expect(try await rootsMatch(laptop))
    }

    @Test func aMissedLiveUpdateMeansAWalk() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        // The laptop misses this one: it stops listening (the socket delivers it to nobody)...
        await laptop.engine.startLiveUpdates(from: laptop.transport)
        await laptop.engine.stopLiveUpdates()
        try await Task.sleep(for: .milliseconds(100))
        let first = try await phone.engine.createTask(listID: list.id, title: "Missed")
        try await phone.engine.pushPending()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try laptop.store.fetch(TaskRecord.self, id: first.id) == nil)
        await laptop.engine.startLiveUpdates(from: laptop.transport)

        // ...so this one is two ahead on the list and the root: it must walk, and the walk brings both.
        let second = try await phone.engine.createTask(listID: list.id, title: "Seen")
        try await phone.engine.pushPending()
        for _ in 0..<100 where await laptop.engine.liveCounts.walked == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await laptop.engine.liveCounts.walked == 1)
        #expect(await laptop.engine.liveCounts.applied == 0)

        try await laptop.engine.sync()
        #expect(try laptop.store.fetch(TaskRecord.self, id: first.id)?.revision == 1)
        #expect(try laptop.store.fetch(TaskRecord.self, id: second.id)?.revision == 1)
        #expect(try await rootsMatch(laptop))
    }

    @Test func holdingTheLatestRootTheServerSaysUnchanged() async throws {
        let ann = try await Device.signIn("ann")
        _ = try await ann.engine.createList(title: "Trip")
        try await ann.engine.sync()
        let held = try #require(try ann.store.read { db in try Int.fetchOne(db, sql: "SELECT revision FROM roots LIMIT 1") })
        let same = try await ann.transport.request("GET", "/root", ["since": .number(Double(held))])
        #expect(same["unchanged"]?.boolValue == true)
        let older = try await ann.transport.request("GET", "/root", ["since": .number(Double(held - 1))])
        #expect(older["unchanged"] == nil)
        #expect(older["object"]?["revision"]?.intValue == held)
        try await ann.engine.sync()  // and a walk holding it stops at once
        #expect(try await rootsMatch(ann))
    }

    /// The device's root is the server's: a walk now would find nothing to do.
    func rootsMatch(_ device: Device) async throws -> Bool {
        let reply = try await device.transport.request("GET", "/root", [:])
        let root = try RootRecord.decode(reply["object"] ?? .null)
        return try device.store.revision(of: .root, id: root.id) == root.revision
    }

    func serverRevision(_ device: Device, _ path: String, _ id: String) async throws -> Int? {
        let reply = try await device.transport.request("GET", path, ["ids": .array([.string(id)])])
        return reply["objects"]?.arrayValue?.first?["revision"]?.intValue
    }

    @Test func sharedFoldersGrantAccessToEveryListInside() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()

        let folder = try await ann.engine.createSharedFolder(title: "Home")
        let list = try await ann.engine.createList(title: "Groceries", inSharedFolder: folder.id)
        try await ann.engine.createTask(listID: list.id, title: "Milk")
        try await ann.engine.sync()

        let invite = try #require(try await ann.engine.inviteToFolder(email: try bob.email(), folderID: folder.id).member)
        try await bob.engine.sync()
        #expect(try bob.store.myFolderMemberships().first?.status == "pending")
        #expect(try bob.store.lists().contains { $0.id == list.id } == false)

        try await bob.engine.acceptFolderInvite(membershipID: invite.id)
        try await bob.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.tasks(inList: list.id).map(\.title) == ["Milk"])
        // Who's in a list in the folder: the folder's people (who a to-do can be assigned to).
        try await ann.engine.sync()
        #expect(Set(try bob.store.people(inList: list.id)) == [ann.engine.userID, bob.engine.userID])
        #expect(Set(try ann.store.people(inList: list.id)) == [ann.engine.userID, bob.engine.userID])
        let sidebar = try bob.store.sidebar()
        #expect(sidebar.contains {
            if case .sharedFolder(let f, _, let lists) = $0 { return f.id == folder.id && lists.map(\.id) == [list.id] }
            return false
        })

        // A list Bob creates in the folder shows up for Ann.
        let bobs = try await bob.engine.createList(title: "Hardware", inSharedFolder: folder.id)
        try await bob.engine.sync()
        try await ann.engine.sync()
        #expect(try ann.store.lists().contains { $0.id == bobs.id })

        // Removing Bob from the folder takes every list in it away from him.
        try await ann.engine.sync()
        let bobsMembership = try ann.store.memberships(ofFolder: folder.id).first { $0.userID == bob.engine.userID }!
        try await ann.engine.removeFolderMembership(bobsMembership.id)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.lists().contains { $0.sharedFolderID == folder.id } == false)
        #expect(try bob.store.fetch(SharedFolderRecord.self, id: folder.id) == nil)
    }

    /// Dragging lists in the sidebar: into a shared folder at a spot, reordered there by
    /// anyone who can edit it (one shared order), into a private folder, and back out.
    @Test func droppingListsIntoFoldersAndReorderingASharedOne() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()

        let shared = try await ann.engine.createSharedFolder(title: "Home")
        let mine = try await ann.engine.createPrivateFolder(title: "Mine")
        let a = try await ann.engine.createList(title: "A")
        let b = try await ann.engine.createList(title: "B")
        let c = try await ann.engine.createList(title: "C")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.inviteToFolder(email: try bob.email(), folderID: shared.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptFolderInvite(membershipID: invite.id)

        func inShared(_ d: Device) throws -> [String] {
            try d.store.sidebar().compactMap { if case .sharedFolder(let f, _, let lists) = $0, f.id == shared.id { lists.map(\.title) } else { nil } }.first ?? []
        }
        func inMine() throws -> [String] {
            try ann.store.sidebar().compactMap { if case .privateFolder(let f, let lists) = $0, f.id == mine.id { lists.map(\.title) } else { nil } }.first ?? []
        }

        #expect(try await ann.engine.dropChangesAccess(list: a.id, to: .sharedFolder(shared.id)))
        #expect(try await !ann.engine.dropChangesAccess(list: a.id, to: .privateFolder(mine.id)))
        try await ann.engine.dropList(a.id, in: .sharedFolder(shared.id), .bottom)
        try await ann.engine.dropList(b.id, in: .sharedFolder(shared.id), .before(a.id))
        try await ann.engine.sync()
        for _ in 0..<2 { try await bob.engine.sync() }
        #expect(try inShared(ann) == ["B", "A"])
        #expect(try inShared(bob) == ["B", "A"])

        // Bob reorders the folder; Ann sees his order.
        try await bob.engine.dropList(a.id, in: .sharedFolder(shared.id), .before(b.id))
        try await bob.engine.sync()
        try await ann.engine.sync()
        #expect(try inShared(ann) == ["A", "B"])

        // Into Ann's private folder (B leaves the shared folder, so Bob loses it), and out again.
        try await ann.engine.dropList(c.id, in: .privateFolder(mine.id), .bottom)
        try await ann.engine.dropList(b.id, in: .privateFolder(mine.id), .before(c.id))
        #expect(try inMine() == ["B", "C"])
        try await ann.engine.dropList(c.id, in: .top, .bottom)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try inMine() == ["B"])
        #expect(try inShared(bob) == ["A"])
        #expect(try ann.store.sidebar().last?.id == "list:" + c.id)
    }

    @Test func movingAListIntoAFolderChangesWhoSeesIt() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        let cat = try await Device.signIn("cat")
        for d in [bob, cat] { try await d.engine.sync() }

        let folder = try await ann.engine.createSharedFolder(title: "Home")
        let list = try await ann.engine.createList(title: "Trip")
        try await ann.engine.createTask(listID: list.id, title: "Passport")
        try await ann.engine.sync()
        let folderInvite = try #require(try await ann.engine.inviteToFolder(email: try cat.email(), folderID: folder.id).member)
        let listInvite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await cat.engine.sync()
        try await cat.engine.acceptFolderInvite(membershipID: folderInvite.id)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: listInvite.id)
        for d in [bob, cat] { try await d.engine.sync(); try await d.engine.sync() }
        #expect(try bob.store.tasks(inList: list.id).count == 1)

        let change = try await ann.engine.accessChange(list: list.id, toSharedFolder: folder.id)
        #expect(change.gains.map(\.id) == [cat.engine.userID])
        #expect(change.loses.map(\.id) == [bob.engine.userID])

        try await ann.engine.moveList(list.id, toSharedFolder: folder.id)
        for d in [ann, bob, cat] { try await d.engine.sync() }
        #expect(try bob.store.fetch(ListRecord.self, id: list.id) == nil)
        #expect(try cat.store.tasks(inList: list.id).map(\.title) == ["Passport"])
        #expect(try ann.store.fetch(ListRecord.self, id: list.id)?.sharedFolderID == folder.id)

        // Cat moves it back out: now it's Cat's private list.
        try await cat.engine.moveList(list.id, toSharedFolder: nil)
        for d in [ann, cat] { try await d.engine.sync() }
        #expect(try ann.store.fetch(ListRecord.self, id: list.id) == nil)
        #expect(try cat.store.myMemberships().first { $0.listID == list.id }?.role == "owner")
        #expect(try cat.store.tasks(inList: list.id).count == 1)
    }

    @Test func privateFoldersGroupAndCanBecomeShared() async throws {
        let ann = try await Device.signIn("ann")
        let folder = try await ann.engine.createPrivateFolder(title: "Home")
        let list = try await ann.engine.createList(title: "Groceries")
        try await ann.engine.placeList(list.id, inPrivateFolder: folder.id)
        try await ann.engine.sync()

        let laptop = try await ann.anotherDevice(email: try ann.email())
        try await laptop.engine.sync()
        #expect(try laptop.store.sidebar().contains {
            if case .privateFolder(let f, let lists) = $0 { return f.id == folder.id && lists.map(\.id) == [list.id] }
            return false
        })

        let (shared, skipped) = try await ann.engine.sharePrivateFolder(folder.id)
        #expect(skipped.isEmpty)
        try await ann.engine.sync()
        try await laptop.engine.sync()
        #expect(try laptop.store.fetch(PrivateFolderRecord.self, id: folder.id) == nil)
        #expect(try laptop.store.fetch(ListRecord.self, id: list.id)?.sharedFolderID == shared.id)
    }

    @Test func sortingTheSidebarAToZReachesMyOtherDevices() async throws {
        let ann = try await Device.signIn("ann")
        let folder = try await ann.engine.createPrivateFolder(title: "Home")
        for title in ["work", "Groceries", "list 10", "list 9"] { _ = try await ann.engine.createList(title: title) }
        let garden = try await ann.engine.createList(title: "Garden")
        let attic = try await ann.engine.createList(title: "attic")
        try await ann.engine.placeList(garden.id, inPrivateFolder: folder.id)
        try await ann.engine.placeList(attic.id, inPrivateFolder: folder.id)
        try await ann.engine.sync()

        try await ann.engine.sortSidebarAlphabetically()
        try await ann.engine.sync()

        let laptop = try await ann.anotherDevice(email: try ann.email())
        try await laptop.engine.sync()
        let titles = try laptop.store.sidebar().compactMap { item -> String? in
            switch item {
            case .list(let l, _): l.isInbox ? nil : l.title
            case .privateFolder(let f, let lists): "\(f.title): " + lists.map(\.title).joined(separator: ", ")
            case .sharedFolder(let f, _, _): f.title
            }
        }
        #expect(titles == ["Groceries", "Home: attic, Garden", "list 9", "list 10", "work"])
    }

    @Test func demotedEditorsOfflineEditsAreRevertedAndRenamesReachCoMembers() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()
        let list = try await ann.engine.createList(title: "Groceries")
        let task = try await ann.engine.createTask(listID: list.id, title: "Milk")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()
        try await bob.engine.sync()

        // Bob edits offline; meanwhile Ann makes him a viewer.
        await bob.engine.setOffline(true)
        try await bob.engine.updateTask(task.id) { $0.title = "Bob was here" }
        try await ann.engine.sync()
        try await ann.engine.setRole(listMembership: invite.id, role: "viewer")
        try await ann.engine.sync()

        await bob.engine.setOffline(false)
        try await bob.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.fetch(TaskRecord.self, id: task.id)?.title == "Milk")
        #expect(try bob.store.allPending().isEmpty)
        #expect(try bob.store.memberships(ofList: list.id).first { $0.userID == bob.engine.userID }?.role == "viewer")

        // Ann renames herself; Bob sees the new name.
        try await ann.engine.rename(to: "Annie")
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.fetch(UserRecord.self, id: ann.engine.userID)?.name == "Annie")
    }

    @Test func sharedReordersReachEveryonePersonalSortsDont() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()
        // In the order they're added (new to-dos go to the top by default).
        try await ann.engine.setSetting("new_todo_position", "bottom")
        let list = try await ann.engine.createList(title: "Groceries")
        let a = try await ann.engine.createTask(listID: list.id, title: "b-apple")
        let b = try await ann.engine.createTask(listID: list.id, title: "a-bread")
        let c = try await ann.engine.createTask(listID: list.id, title: "c-cheese")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()
        try await bob.engine.sync()

        // Ann moves cheese to the top of the shared order: Bob sees it.
        try await ann.engine.reorderTask(c.id, .top)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.sortedTasks(inList: list.id).map(\.id) == [c.id, a.id, b.id])

        // Bob sorts alphabetically and then manually: only Bob's view changes.
        try await bob.engine.setSort(listID: list.id, "alpha")
        #expect(try bob.store.sortedTasks(inList: list.id).map(\.title) == ["a-bread", "b-apple", "c-cheese"])
        try await bob.engine.setSort(listID: list.id, "manual")
        try await bob.engine.reorderTaskPrivately(a.id, .bottom)
        try await bob.engine.sync()
        try await ann.engine.sync()
        #expect(try bob.store.sortedTasks(inList: list.id).map(\.id) == [b.id, c.id, a.id])
        #expect(try ann.store.sortedTasks(inList: list.id).map(\.id) == [c.id, a.id, b.id])
        #expect(try ann.store.preference(forList: list.id) == nil)

        // Bob's other device gets his preference.
        let bobsLaptop = try await bob.anotherDevice(email: try bob.email())
        try await bobsLaptop.engine.sync()
        #expect(try bobsLaptop.store.sortedTasks(inList: list.id).map(\.id) == [b.id, c.id, a.id])

        // Grouping it, and Starred, reaches Bob's other device, not Ann, and leaves his order.
        try await bob.engine.setGrouping(.list(list.id), .person)
        try await bob.engine.setGrouping(.smart(.starred), .ungrouped)
        try await bob.engine.sync()
        try await bobsLaptop.engine.sync()
        try await ann.engine.sync()
        for device in [bob, bobsLaptop] {
            #expect(try device.store.chosenGrouping(.list(list.id)) == .person)
            #expect(try device.store.chosenGrouping(.smart(.starred)) == .ungrouped)
            #expect(try device.store.sortedTasks(inList: list.id).map(\.id) == [b.id, c.id, a.id])
        }
        #expect(try ann.store.chosenGrouping(.list(list.id)) == nil)
    }

    @Test func settingsFollowYouAndSmartListsGatherAcrossLists() async throws {
        let phone = try await Device.signIn("ann")
        try await phone.engine.setSetting("new_todo_position", "top")
        try await phone.engine.setSetting("smart_list.all", "show")
        let groceries = try await phone.engine.createList(title: "Groceries")
        let work = try await phone.engine.createList(title: "Work")
        let first = try await phone.engine.createTask(listID: groceries.id, title: "first")
        let second = try await phone.engine.createTask(listID: groceries.id, title: "second")
        try await phone.engine.createTask(listID: work.id, title: "overdue", starred: true, dueDate: Store.localDate(addingDays: -2))
        try await phone.engine.createTask(listID: work.id, title: "later this week", dueDate: Store.localDate(addingDays: 3))
        try await phone.engine.sync()

        // New to-dos went on top.
        #expect(try phone.store.tasks(inList: groceries.id).map(\.id) == [second.id, first.id])

        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        #expect(try laptop.store.setting("new_todo_position") == "top")
        #expect(try laptop.store.smartList(.today).map(\.title) == ["overdue"])
        #expect(try laptop.store.smartList(.starred).map(\.title) == ["overdue"])
        #expect(try laptop.store.smartList(.all).map(\.title).contains("later this week"))
        #expect(try laptop.store.visibleSmartLists().map(\.0).contains(.all))
        // No badge unless asked for; asked for on one device, it's on the other too.
        #expect(try laptop.store.badgeCount() == 0)
        try await phone.engine.setSetting("badge", "overdue_today")
        try await phone.engine.sync()
        try await laptop.engine.sync()
        #expect(try laptop.store.badgeCount() == 1)
    }

    @Test func theTrashSyncsAndOnlyAnOwnerDeletesForGood() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()
        let list = try await ann.engine.createList(title: "Trip")
        let task = try await ann.engine.createTask(listID: list.id, title: "Pack")
        try await ann.engine.addSubtask(to: task.id, title: "Socks")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()

        // Bob deletes it: it's in both Trashes, with what's in it, also on a device that wasn't there.
        try await bob.engine.deleteTask(task.id)
        try await bob.engine.sync()
        try await ann.engine.sync()
        let laptop = try await ann.anotherDevice(email: try ann.email())
        try await laptop.engine.sync()
        for device in [ann, bob, laptop] {
            let item = try #require(try device.store.trash().first { $0.id == task.id })
            #expect(item.title == "Pack" && item.deletedByID == bob.engine.userID)
            #expect(try device.store.subtasks(forTask: task.id).map(\.title) == ["Socks"])
            #expect(try device.store.tasks(inList: list.id).isEmpty)
            #expect(try device.store.canPutBack(item))
        }
        #expect(try bob.store.canDeleteForGood(try #require(try bob.store.trashed(task.id))) == false)
        await #expect(throws: ApiError.self) { try await bob.engine.deleteForGood(task.id) }

        // Put back on one, it's back on all.
        try await laptop.engine.putBack(task.id)
        try await laptop.engine.sync()
        for device in [ann, bob, laptop] {
            try await device.engine.sync()
            #expect(try device.store.tasks(inList: list.id).map(\.title) == ["Pack"])
            #expect(try device.store.trash().isEmpty)
        }

        // The owner deletes it for good: gone on all, with what was in it.
        try await ann.engine.deleteTask(task.id)
        try await ann.engine.deleteForGood(task.id)
        for device in [ann, bob, laptop] {
            try await device.engine.sync()
            #expect(try device.store.trash().isEmpty)
            #expect(try device.store.subtasks(forTask: task.id).isEmpty)
        }
    }

    @Test func aDeletedListIsInItsOwnersTrashAndComesBackWhole() async throws {
        let ann = try await Device.signIn("ann")
        try await ann.engine.sync()
        let laptop = try await ann.anotherDevice(email: try ann.email())
        let list = try await ann.engine.createList(title: "Trip")
        let old = try await ann.engine.createTask(listID: list.id, title: "Old")
        try await ann.engine.createTask(listID: list.id, title: "Pack")
        try await ann.engine.sync()
        try await ann.engine.deleteTask(old.id)
        try await ann.engine.deleteList(list.id)
        // Here at once, before the server has said.
        #expect(try ann.store.trash().map(\.title) == ["Trip"])
        try await ann.engine.sync()
        try await laptop.engine.sync()
        for device in [ann, laptop] {
            let item = try #require(try device.store.trash().first)
            #expect(item.kind == .list && item.count == 1 && item.inside.map(\.title) == ["Pack"])
            #expect(try device.store.trash().count == 1)
        }
        try await laptop.engine.putBack(list.id)
        try await ann.engine.sync()
        for device in [ann, laptop] {
            #expect(try device.store.tasks(inList: list.id).map(\.title) == ["Pack"])
            // What was in the Trash from it is there again.
            #expect(try device.store.trash().map(\.title) == ["Old"])
        }

        // Empty Trash takes everything that's mine.
        try await ann.engine.deleteList(list.id)
        let other = try await ann.engine.createList(title: "Home")
        let gone = try await ann.engine.createTask(listID: other.id, title: "Gone")
        try await ann.engine.deleteTask(gone.id)
        #expect(try await ann.engine.emptyTrash() == 2)
        try await laptop.engine.sync()
        for device in [ann, laptop] { #expect(try device.store.trash().isEmpty) }
    }

    @Test func commentsUnreadCountsAndFiles() async throws {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await bob.engine.sync()
        let list = try await ann.engine.createList(title: "Groceries")
        let task = try await ann.engine.createTask(listID: list.id, title: "Milk")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()
        try await bob.engine.sync()

        try await ann.engine.addComment(to: task.id, text: "Oat or almond?")
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.unreadCount(forTask: task.id) == 1)
        try await bob.engine.markRead(task: task.id)
        try await bob.engine.sync()
        #expect(try bob.store.unreadCount(forTask: task.id) == 0)

        // A file goes up to storage and comes back down.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-\(UUIDv7.generate()).txt")
        try Data("milk 1.99\n".utf8).write(to: path)
        let file = try await ann.engine.attachFile(to: task.id, path: path.path, contentType: "text/plain")
        try await ann.engine.sync()
        #expect(try ann.store.fetch(FileRecord.self, id: file.id)?.state == "ready")
        try await bob.engine.sync()
        let url = try await bob.engine.downloadURL(file: file.id)
        let (data, _) = try await URLSession.shared.data(from: url)
        #expect(String(decoding: data, as: UTF8.self) == "milk 1.99\n")
    }

    @Test func aFileMovedBeforeItWasSentStopsNothing() async throws {
        let ann = try await Device.signIn("ann")
        let list = try await ann.engine.createList(title: "Receipts")
        let task = try await ann.engine.createTask(listID: list.id, title: "Shop")
        try await ann.engine.sync()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-\(UUIDv7.generate()).txt")
        try Data("milk 1.99\n".utf8).write(to: path)

        // Offline: attached, then the original is moved away (to the bin, say) before the sync.
        await ann.engine.setOffline(true)
        let file = try await ann.engine.attachFile(to: task.id, path: path.path, contentType: "text/plain")
        try FileManager.default.removeItem(at: path)
        let after = try await ann.engine.createTask(listID: list.id, title: "After the file")
        await ann.engine.setOffline(false)
        try await ann.engine.sync()
        #expect(try ann.store.fetch(FileRecord.self, id: file.id)?.state == "ready")
        #expect(try ann.store.hasPending() == false)
        #expect(!FileManager.default.fileExists(atPath: ann.store.uploads.appendingPathComponent(file.id).path), "its copy stays after it was sent")
        let bob = try await ann.anotherDevice(email: try ann.email())
        try await bob.engine.sync()
        #expect(try bob.store.fetch(TaskRecord.self, id: after.id) != nil)

        // Its copy gone too: it can never be sent, so it goes and says so, and the rest still syncs.
        let refusals = Box<[Refusal]>()
        await ann.engine.setRefusalHandler { r in refusals.set((refusals.get() ?? []) + [r]) }
        try Data("bread 2.49\n".utf8).write(to: path)
        await ann.engine.setOffline(true)
        let lost = try await ann.engine.attachFile(to: task.id, path: path.path, contentType: "text/plain")
        try FileManager.default.removeItem(at: ann.store.uploads.appendingPathComponent(lost.id))
        let later = try await ann.engine.createTask(listID: list.id, title: "Later")
        await ann.engine.setOffline(false)
        try await ann.engine.sync()
        #expect(try ann.store.fetch(FileRecord.self, id: lost.id) == nil)
        #expect(refusals.get()?.first?.reason?.contains("no longer on this device") == true)
        try await bob.engine.sync()
        #expect(try bob.store.fetch(TaskRecord.self, id: later.id) != nil)

        // Deleted before it was sent: nothing is sent, and its copy goes.
        let unsent = try await ann.engine.attachFile(to: task.id, path: path.path, contentType: "text/plain")
        try FileManager.default.removeItem(at: path)
        try await ann.engine.deleteFile(unsent.id)
        #expect(try ann.store.hasPending() == false)
        #expect(!FileManager.default.fileExists(atPath: ann.store.uploads.appendingPathComponent(unsent.id).path))
    }

    @Test func deletingSyncsEverywhere() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Groceries")
        let task = try await phone.engine.createTask(listID: list.id, title: "Doomed")
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        try await laptop.engine.deleteTask(task.id)
        try await laptop.engine.sync()
        try await phone.engine.sync()
        #expect(try phone.store.fetch(TaskRecord.self, id: task.id) == nil)

        try await phone.engine.deleteList(list.id)
        try await phone.engine.sync()
        try await laptop.engine.sync()
        #expect(try laptop.store.fetch(ListRecord.self, id: list.id) == nil)
    }
}
