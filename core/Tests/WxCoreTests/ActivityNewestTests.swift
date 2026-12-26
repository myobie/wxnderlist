import Foundation
import GRDB
import Testing
@testable import WxCore

/// The feed reads only the newest rows of each kind, and the count only what's newer than the last
/// look. Both must say what reading everything says (`everyItem`, the plain way).
struct ActivityNewestTests {
    /// A store with random to-dos, comments, assignments, invitations and read markers.
    func store(_ r: inout SplitMix, tasks: Int, comments: Int) throws -> Store {
        let store = try Store(path: nil)
        try store.setMeta("user_id", "john")
        let now = 1_766_700_000.0
        let people = ["john", "ann", "ben"]
        func at(_ r: inout SplitMix) -> Date { Date(timeIntervalSince1970: now - Double(r.next() % 20_000_000) / 1000) }
        func written(_ date: Date, _ r: inout SplitMix) -> String {
            let f = ISO8601DateFormatter()
            if r.next() % 4 != 0 { f.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
            return f.string(from: date)
        }
        try store.write { db in
            for p in people {
                try UserRecord(id: p, revision: 1, rootID: nil, name: p.capitalized, email: "\(p)@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            }
            // The last is only an invitation: its to-dos aren't news.
            for l in 0..<4 {
                try ListRecord(id: "l\(l)", revision: 1, title: "List \(l)", position: "a\(l)").insert(db)
                for p in people where r.next() % 5 != 0 || p == "john" {
                    try MembershipRecord(id: UUIDv7.generate(now: at(&r)), revision: 1, userID: p, listID: "l\(l)", role: p == "ann" ? "owner" : "editor", canInvite: false,
                                         status: p == "john" && l == 3 ? "pending" : "accepted", invitedByID: "ann", sidebarPosition: "a\(l)", privateFolderID: nil).insert(db)
                }
            }
            var ids: [(String, String)] = []
            for i in 0..<tasks {
                let list = "l\(r.next() % 4)"
                var t = TaskRecord(id: UUIDv7.generate(now: at(&r)), revision: 1, listID: list, title: "To-do \(i)", position: "a\(i)")
                t.createdByID = r.next() % 6 == 0 ? nil : people[Int(r.next() % 3)]
                if r.next() % 3 == 0 {
                    t.completed = true
                    t.completedAt = r.next() % 8 == 0 ? nil : written(at(&r), &r)
                    t.completedByID = r.next() % 6 == 0 ? nil : people[Int(r.next() % 3)]
                }
                if r.next() % 3 == 0 {
                    t.assigneeID = people[Int(r.next() % 3)]
                    t.assignedByID = r.next() % 6 == 0 ? nil : people[Int(r.next() % 3)]
                    t.assignedAt = r.next() % 8 == 0 ? nil : written(at(&r), &r)
                }
                try t.insert(db)
                ids.append((t.id, list))
                if r.next() % 3 == 0 {
                    try ReadMarkerRecord(id: UUIDv7.generate(), revision: 1, userID: r.next() % 5 == 0 ? "ann" : "john", taskID: t.id, readThroughID: UUIDv7.generate(now: at(&r))).insert(db)
                }
            }
            for i in 0..<comments where !ids.isEmpty {
                let (task, list) = ids[Int(r.next() % UInt64(ids.count))]
                try CommentRecord(id: UUIDv7.generate(now: at(&r)), revision: 1, taskID: task, listID: list, authorID: people[Int(r.next() % 3)],
                                  text: r.next() % 4 == 0 ? "@John look at \(i)" : "note \(i)", editedAt: nil).insert(db)
            }
            if r.next() % 3 != 0 {
                try SettingRecord(id: UUIDv7.generate(), revision: 1, userID: "john", key: "activity_read_at", value: ISO8601DateFormatter().string(from: at(&r))).insert(db)
            }
        }
        return store
    }

    @Test func theNewestAreWhatReadingEverythingGives() throws {
        for seed in 0..<60 {
            var r = SplitMix(seed: UInt64(seed))
            let store = try store(&r, tasks: Int(r.next() % 60), comments: Int(r.next() % 80))
            for limit in [3, 20, 500] {
                func plain(_ i: Store.ActivityItem) -> Store.ActivityItem { var i = i; i.unread = false; return i }
                // Two things at the same millisecond may come either way round.
                func ordered(_ items: [Store.ActivityItem]) -> [Store.ActivityItem] { items.sorted { ($1.at, $0.id) < ($0.at, $1.id) } }
                #expect(try ordered(store.activity(limit: limit).map(plain)) == ordered(store.everyItem(limit: limit)), "seed \(seed), limit \(limit)")
            }
            #expect(try store.unreadActivityCount() == store.activity(limit: 500).filter(\.unread).count, "seed \(seed)")
        }
    }

    @Test func writtenTimesReadAsTheFormatterReadsThem() {
        for text in ["2026-12-25T09:30:00Z", "2026-12-25T09:30:00.1Z", "2026-12-25T09:30:59.12Z", "2024-02-29T23:59:59.123Z", "2026-12-25T00:00:00.123456Z",
                     "1999-12-31T23:59:59.999Z", "2026-12-25T09:30:00+01:00", "2026-12-25T09:30:00.500-08:00", "2026-02-30T09:30:00Z", "2026-12-25", "soon", "", "2026-12-25T09:30:00.Z"] {
            let a = ISOTime.date(text), b = ISOTime.slow(text)
            #expect((a == nil) == (b == nil), "\(text)")
            if let a, let b { #expect(abs(a.timeIntervalSince(b)) < 0.0005, "\(text): \(a.timeIntervalSince1970) and \(b.timeIntervalSince1970)") }
        }
        #expect(ISOTime.quick("2026-12-25T00:00:00.123456Z") != nil)
        #expect(ISOTime.day(Date(timeIntervalSince1970: 1_766_700_000)) == "2025-12-25")
    }

    @Test func anIdsFloorIsTheFirstOfItsMillisecond() {
        let now = Date(timeIntervalSince1970: 1_766_700_000.123)
        #expect(UUIDv7.generate(now: now) >= UUIDv7.floor(now))
        #expect(UUIDv7.generate(now: now.addingTimeInterval(-0.002)) < UUIDv7.floor(now))
        #expect("trip" > UUIDv7.floor(.distantPast))
    }
}

/// The same numbers for a seed, every run.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension Store {
    /// Every item, from every row: what the feed used to do, and what it must still say.
    func everyItem(limit: Int) throws -> [ActivityItem] {
        let me = try currentUserID() ?? ""
        func date(_ s: String?) -> Date? { s.flatMap(ISOTime.slow) }

        // Only lists I've accepted: an invitation's list is downloaded but hidden.
        let open = Set(try lists().map(\.id))
        return try read { db in
            var items: [ActivityItem] = []
            var titles: [String: String] = [:]
            var done: Set<String> = []
            for t in try TaskRecord.fetchAll(db) where open.contains(t.listID) {
                titles[t.id] = t.title
                if t.completed { done.insert(t.id) }
                if let by = t.createdByID, by != me, let at = UUIDv7.date(of: t.id) {
                    items.append(ActivityItem(kind: .created, actorID: by, at: at, taskID: t.id, listID: t.listID, text: t.title, via: t.createdVia))
                }
                if t.completed, let by = t.completedByID, by != me, let at = date(t.completedAt) {
                    items.append(ActivityItem(kind: .completed, actorID: by, at: at, taskID: t.id, listID: t.listID, text: t.title, via: t.completedVia))
                }
                // Assigned to me by someone else (the latest assignment; rows from before v16 have no time).
                if t.assigneeID == me, let by = t.assignedByID, by != me, let at = date(t.assignedAt) {
                    items.append(ActivityItem(kind: .assigned, actorID: by, at: at, taskID: t.id, listID: t.listID, text: t.title, via: t.assignedVia))
                }
            }
            // Someone else joined one of my lists: their membership, accepted (not the owner's own).
            // Its time is the membership's id: when they were invited, or joined by the link.
            for m in try MembershipRecord.filter(Column("status") == "accepted").fetchAll(db)
            where m.userID != me && m.role != "owner" && open.contains(m.listID) {
                if let at = UUIDv7.date(of: m.id) {
                    items.append(ActivityItem(kind: .joined, actorID: m.userID, at: at, taskID: nil, listID: m.listID, text: ""))
                }
            }
            let myName = try UserRecord.fetchOne(db, key: me)?.name ?? ""
            var comments: [String: Int] = [:]
            for c in try CommentRecord.fetchAll(db) where open.contains(c.listID) {
                comments[c.taskID, default: 0] += 1
                guard c.authorID != me else { continue }
                if let at = UUIDv7.date(of: c.id) {
                    // "@John" in a comment tells John: it shows as "mentioned you", not "commented".
                    let mentionsMe = !myName.isEmpty && !Mention.inComment(c.text, names: [myName]).isEmpty
                    items.append(ActivityItem(kind: mentionsMe ? .mentioned : .commented, actorID: c.authorID, at: at, taskID: c.taskID, listID: c.listID, text: c.text, via: c.createdVia))
                }
            }
            for m in try MembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                if let at = UUIDv7.date(of: m.id) {
                    let title = try ListRecord.fetchOne(db, key: m.listID)?.title ?? "a list"
                    var item = ActivityItem(kind: .invited, actorID: m.invitedByID, at: at, taskID: nil, listID: m.listID, text: title)
                    item.membershipID = m.id
                    items.append(item)
                }
            }
            for m in try FolderMembershipRecord.filter(Column("user_id") == me && Column("status") == "pending").fetchAll(db) {
                if let at = UUIDv7.date(of: m.id) {
                    let title = try SharedFolderRecord.fetchOne(db, key: m.sharedFolderID)?.title ?? "a folder"
                    var item = ActivityItem(kind: .invited, actorID: m.invitedByID, at: at, taskID: nil, listID: nil, text: title)
                    item.membershipID = m.id
                    items.append(item)
                }
            }
            var listTitles: [String: String] = [:]
            for l in try ListRecord.fetchAll(db) { listTitles[l.id] = l.isInbox ? "Inbox" : l.title }
            for i in items.indices {
                items[i].taskTitle = items[i].taskID.flatMap { titles[$0] }
                items[i].taskDone = items[i].taskID.map { done.contains($0) } ?? false
                items[i].taskComments = items[i].taskID.flatMap { comments[$0] } ?? 0
                items[i].listTitle = items[i].kind == .invited ? items[i].text : items[i].listID.flatMap { listTitles[$0] }
            }
            return Array(items.sorted { $0.at > $1.at }.prefix(limit))
        }
    }
}
