import Foundation
import GRDB
import Testing
@testable import WxCore

/// The activity popover's events: fixtures/activity_feed.json, shared with the
/// server (Wx.ActivityFeed), then the store's new items (assigned you, joined).
/// History drawn the same way: fixtures/history_feed.json.
@Suite struct ActivityFeedTests {
    struct Fixture: Decodable {
        struct Item: Decodable {
            let kind: String
            let actor: String
            let at: String
            let task: String?
            let list: String?
            var message: String?
            let text: String?
            let task_title: String?
            let list_title: String?
            let unread: Bool
            var task_done: Bool?
            var task_comments: Int?
        }
        struct Invitation: Decodable, Equatable {
            let actor: String
            let `where`: String
            let unread: Bool
        }
        struct Event: Decodable, Equatable {
            let actor: String
            let kind: String
            let verb: String
            let `where`: String
            let time: String
            let unread: Bool
            let lines: [String]
            let more: Int
            /// Checked only where the case gives them.
            var done: [Bool]?
            var comments: Int?
            var message: String?
        }
        struct Day: Decodable, Equatable {
            let day: String
            let label: String
            let events: [Event]
        }
        struct Case: Decodable {
            let name: String
            let now: String
            let time_zone: String
            let items: [Item]
            let invitations: [Invitation]
            let days: [Day]
        }
        let cases: [Case]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/activity_feed.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func date(_ s: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: s)) }

    @Test func theFixtureCasesGroupLikeTheServer() throws {
        let cases = try fixture().cases
        #expect(cases.count >= 7)
        for c in cases {
            let zone = try #require(TimeZone(identifier: c.time_zone))
            let items = try c.items.map { i in
                var item = Store.ActivityItem(kind: try #require(Store.ActivityItem.Kind(rawValue: i.kind)), actorID: i.actor, at: try date(i.at),
                                              taskID: i.task, listID: i.list, text: i.text ?? "", taskTitle: i.task_title, listTitle: i.list_title, unread: i.unread)
                item.taskDone = i.task_done ?? false
                item.messageID = i.message
                item.taskComments = i.task_comments ?? 0
                return item
            }
            let feed = ActivityFeed.build(items, now: try date(c.now), timeZone: zone)

            #expect(feed.invitations.map { Fixture.Invitation(actor: $0.actorID ?? "", where: $0.listTitle ?? "", unread: $0.unread) } == c.invitations, "\(c.name)")

            let day = DateFormatter()
            day.timeZone = zone
            day.locale = Locale(identifier: "en_US_POSIX")
            day.dateFormat = "yyyy-MM-dd"
            let got = feed.days.enumerated().map { dn, d in
                Fixture.Day(day: day.string(from: d.start), label: d.label.rawValue, events: d.events.enumerated().map { en, e in
                    let want = dn < c.days.count && en < c.days[dn].events.count ? c.days[dn].events[en] : nil
                    guard case .relative(let time) = e.time else { fatalError() }
                    return Fixture.Event(actor: e.actorID ?? "", kind: e.kind.rawValue, verb: e.verb, where: e.place, time: time,
                                         unread: e.unread, lines: e.lines.map(\.text), more: e.more,
                                         done: want?.done == nil ? nil : e.lines.map(\.done), comments: want?.comments == nil ? nil : e.comments, message: e.messageID)
                })
            }
            #expect(got == c.days, "\(c.name)")
        }
    }

    /// Me in a shared list with Anna (owner) and Max; Anna assigned me a to-do.
    @Test func assignedToMeAndSomeoneJoiningAreActivity() throws {
        let store = try Store()
        let assignedAt = "2026-12-11T08:00:00.000Z"
        try store.write { db in
            try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('user_id', 'me')")
            try ListRecord(id: "l1", revision: 1, title: "Kitchen").insert(db)
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "anna", listID: "l1", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "me", listID: "l1", role: "editor", canInvite: false, status: "accepted", invitedByID: "anna", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "max", listID: "l1", role: "editor", canInvite: false, status: "accepted", invitedByID: "anna", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "ola", listID: "l1", role: "editor", canInvite: false, status: "pending", invitedByID: "anna", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            var mine = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Call the plumber", position: "a0")
            mine.assigneeID = "me"
            mine.assignedByID = "anna"
            mine.assignedAt = assignedAt
            try mine.insert(db)
            var selfAssigned = TaskRecord(id: "t2", revision: 1, listID: "l1", title: "Pick paint", position: "a1")
            selfAssigned.assigneeID = "me"
            selfAssigned.assignedByID = "me"
            selfAssigned.assignedAt = assignedAt
            try selfAssigned.insert(db)
            var maxs = TaskRecord(id: "t3", revision: 1, listID: "l1", title: "Order tiles", position: "a2")
            maxs.assigneeID = "max"
            maxs.assignedByID = "anna"
            maxs.assignedAt = assignedAt
            try maxs.insert(db)
        }
        let items = try store.activity()
        let assigned = items.filter { $0.kind == .assigned }
        #expect(assigned.map(\.text) == ["Call the plumber"])
        #expect(assigned.first?.actorID == "anna")
        #expect(assigned.first?.listTitle == "Kitchen")
        // Max joined; not the owner (she made it), not me, not Ola (still invited).
        #expect(items.filter { $0.kind == .joined }.map(\.actorID) == ["max"])
    }

    struct HistoryFixture: Decodable {
        struct Event: Decodable, Equatable {
            let actor: String
            var via: String?
            let kind: String
            let verb: String
            let `where`: String
            let time: String
            let unread: Bool
            let lines: [String]
            let more: Int
            let details: [String?]
            let restorable: [Bool]
            /// Checked only where the case gives them.
            var done: [Bool]?
            var comments: Int?
        }
        struct Day: Decodable, Equatable {
            let day: String
            let label: String
            let events: [Event]
        }
        struct Case: Decodable {
            let name: String
            let now: String
            let time_zone: String
            let history: [JSONValue]
            let days: [Day]
        }
        let cases: [Case]
    }

    /// The entries as GET /history sends them, through `HistoryEntry(json:)`, then the activity's builder.
    @Test func historyDrawsAsTheActivityDoes() throws {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/history_feed.json")
        let cases = try JSONDecoder().decode(HistoryFixture.self, from: Data(contentsOf: url)).cases
        #expect(cases.count >= 5)
        for c in cases {
            let zone = try #require(TimeZone(identifier: c.time_zone))
            let entries = c.history.map(HistoryEntry.init(json:))
            let items = ActivityFeed.items(history: entries)
            #expect(items.count == entries.count, "\(c.name)")
            let feed = ActivityFeed.build(items, now: try date(c.now), timeZone: zone)
            #expect(feed.invitations.isEmpty)

            let day = DateFormatter()
            day.timeZone = zone
            day.locale = Locale(identifier: "en_US_POSIX")
            day.dateFormat = "yyyy-MM-dd"
            // Restore: not the newest entry (how things are now), and only what can be put back.
            let newest = entries.first?.id
            let got = feed.days.enumerated().map { dn, d in
                HistoryFixture.Day(day: day.string(from: d.start), label: d.label.rawValue, events: d.events.enumerated().map { en, e in
                    let want = dn < c.days.count && en < c.days[dn].events.count ? c.days[dn].events[en] : nil
                    guard case .relative(let time) = e.time else { fatalError() }
                    let restorable = e.lines.map { l in entries.first { $0.id == l.historyID }.map { $0.id != newest && $0.restorable } ?? false }
                    return HistoryFixture.Event(actor: e.actorID ?? "", via: want?.via == nil ? nil : e.via, kind: e.kind.rawValue, verb: e.verb, where: e.place,
                                                time: time, unread: e.unread, lines: e.lines.map(\.text), more: e.more,
                                                details: e.lines.map(\.detail), restorable: restorable,
                                                done: want?.done == nil ? nil : e.lines.map(\.done), comments: want?.comments == nil ? nil : e.comments)
                })
            }
            #expect(got == c.days, "\(c.name)")
        }
    }

    @Test func historyTimesWithMicrosecondsOrNone() throws {
        #expect(HistoryEntry.date("2026-12-11T14:58:00.250000Z") == Date(timeIntervalSince1970: 1_797_001_080.25))
        #expect(HistoryEntry.date("2026-12-11T14:58:00Z") == Date(timeIntervalSince1970: 1_797_001_080))
        #expect(HistoryEntry.date("") == nil)
    }
}
