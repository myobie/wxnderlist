import Foundation
import Testing
@testable import WxCore

/// Activity is unread unless it's been seen: older than opening the activity
/// list, from before you joined the list, or about a to-do you've opened since.
struct ActivitySeenTests {
    let now = Date()

    func store() throws -> Store {
        let store = try Store(path: nil)
        try store.setMeta("user_id", "john")
        try store.write { db in
            try UserRecord(id: "john", revision: 1, rootID: nil, name: "John", email: "john@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            try UserRecord(id: "ann", revision: 1, rootID: nil, name: "Ann", email: "ann@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            try ListRecord(id: "trip", revision: 1, title: "Trip", position: "a0").insert(db)
            // John joined Trip 100 seconds ago.
            try MembershipRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-100)), revision: 1, userID: "john", listID: "trip", role: "editor", canInvite: false,
                                 status: "accepted", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            var before = TaskRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-200)), revision: 1, listID: "trip", title: "Tickets", position: "a0")
            before.createdByID = "ann"
            try before.insert(db)
            var after = TaskRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-50)), revision: 1, listID: "trip", title: "Tent", position: "a1")
            after.createdByID = "ann"
            try after.insert(db)
            try CommentRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-40)), revision: 1, taskID: after.id, listID: "trip", authorID: "ann", text: "big one", editedAt: nil).insert(db)
            // Ann invited John to Garden: still pending.
            try ListRecord(id: "garden", revision: 1, title: "Garden", position: "a1").insert(db)
            try MembershipRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-30)), revision: 1, userID: "john", listID: "garden", role: "editor", canInvite: false,
                                 status: "pending", invitedByID: "ann", sidebarPosition: "a1", privateFolderID: nil).insert(db)
        }
        return store
    }

    func unread(_ store: Store) throws -> [String] {
        try store.activity().filter(\.unread).map { "\($0.kind.rawValue):\($0.text)" }.sorted()
    }

    @Test func whatWasThereBeforeYouJoinedIsntNews() throws {
        let store = try store()
        #expect(try unread(store) == ["commented:big one", "created:Tent", "invited:Garden"])
        #expect(try store.unreadActivityCount() == 3)
    }

    @Test func openingATodoMarksEverythingAboutItSeen() throws {
        let store = try store()
        let tent = try #require(try store.activity().first { $0.text == "Tent" }?.taskID)
        #expect(try store.latestActivity(onTask: tent) != nil)
        try store.write { db in
            try ReadMarkerRecord(id: UUIDv7.generate(), revision: 1, userID: "john", taskID: tent, readThroughID: UUIDv7.generate(now: now)).insert(db)
        }
        #expect(try unread(store) == ["invited:Garden"])
        // Its comments count as read too.
        #expect(try store.unreadCount(forTask: tent) == 0)
    }

    @Test func openingTheActivityListMarksAllOfItSeen() throws {
        let store = try store()
        try store.write { db in
            try SettingRecord(id: UUIDv7.generate(), revision: 1, userID: "john", key: "activity_read_at", value: ISO8601DateFormatter().string(from: now.addingTimeInterval(1))).insert(db)
        }
        #expect(try unread(store) == [])
    }

    @Test func markingItSeenLeavesNothingBehind() throws {
        for (name, now) in [("in the same second", now.addingTimeInterval(-29.999)), ("a clock behind the others", now.addingTimeInterval(-300))] {
            let store = try store()
            let seen = try store.activitySeenTime(now: now)
            try store.write { db in
                try SettingRecord(id: UUIDv7.generate(), revision: 1, userID: "john", key: "activity_read_at", value: seen).insert(db)
            }
            #expect(try store.unreadActivityCount() == 0, "\(name)")
        }
        // Someone's clock a year ahead doesn't hide everything until then.
        let store = try store()
        try store.write { db in
            var odd = TaskRecord(id: UUIDv7.generate(now: now.addingTimeInterval(365 * 86_400)), revision: 1, listID: "trip", title: "From the future", position: "a2")
            odd.createdByID = "ann"
            try odd.insert(db)
        }
        let seen = try #require(ISOTime.date(try store.activitySeenTime(now: now)))
        #expect(seen < now.addingTimeInterval(3601))
    }

    @Test func aCommentSeenInTheActivityIsntUnreadOnItsTodo() throws {
        let store = try store()
        let tent = try #require(try store.activity().first { $0.text == "Tent" }?.taskID)
        #expect(try store.unreadCount(forTask: tent) == 1)
        try store.write { db in
            try SettingRecord(id: UUIDv7.generate(), revision: 1, userID: "john", key: "activity_read_at", value: ISO8601DateFormatter().string(from: now)).insert(db)
        }
        #expect(try store.unreadCount(forTask: tent) == 0)
        // One after that is new.
        try store.write { db in
            try CommentRecord(id: UUIDv7.generate(now: now.addingTimeInterval(5)), revision: 1, taskID: tent, listID: "trip", authorID: "ann", text: "and pegs", editedAt: nil).insert(db)
        }
        #expect(try store.unreadCount(forTask: tent) == 1)
        #expect(try store.conversations().first?.unread == 1)
    }
}
