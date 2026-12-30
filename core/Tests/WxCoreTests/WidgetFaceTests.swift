import Foundation
import Testing
@testable import WxCore

/// What Android's widgets show (WidgetFace), from the snapshot, the day and what's been ticked.
@Suite struct WidgetFaceTests {
    static func item(_ id: String, due: String? = nil, starred: Bool = false) -> WidgetSnapshot.Item {
        .init(id: id, title: "To-do \(id)", list: "Inbox", overdue: false, starred: starred, due: due)
    }

    let snapshot = WidgetSnapshot(
        date: "2026-11-27", items: [item("late", due: "2026-11-26"), item("now", due: "2026-11-27", starred: true), item("next", due: "2026-11-28")], count: 2,
        lists: [.init(id: "inbox", title: "Inbox", items: [item("late", due: "2026-11-26")], count: 1),
                .init(id: "trip", title: "Trip", emoji: "🏕️", items: (1...12).map { item("t\($0)") }, count: 40),
                .init(id: "bare", title: "Bare", items: [], count: 0)],
        due: ["2026-11-27": 2, "2026-11-28": 1], smart: [.init(id: "smart:starred", title: "Starred", items: [item("now", due: "2026-11-27", starred: true)], count: 1)])
    let day = "2026-11-27"

    @Test func today() {
        let face = WidgetFace(snapshot, show: "smart:today", day: day)
        #expect(face.title == "Today" && face.count == 2 && face.empty == nil && face.link == "wxnderlist://smart/today")
        #expect(face.rows == [.init(id: "late", title: "To-do late", overdue: true, starred: false), .init(id: "now", title: "To-do now", overdue: false, starred: true)])
    }

    @Test func pastMidnightWithoutTheApp() {
        let face = WidgetFace(snapshot, show: "smart:today", day: "2026-11-28")
        #expect(face.rows.map(\.id) == ["late", "now", "next"] && face.rows.map(\.overdue) == [true, true, false] && face.count == 3)
        #expect(WidgetFace(snapshot, show: "smart:tomorrow", day: "2026-11-28").empty == "Nothing due tomorrow")
    }

    @Test func aListIsCountedWhole() {
        let face = WidgetFace(snapshot, show: "trip", day: day)
        #expect(face.title == "Trip" && face.emoji == "🏕️" && face.count == 40 && face.rows.count == 12 && face.link == "wxnderlist://list/trip")
        #expect(WidgetFace(snapshot, show: "bare", day: day).empty == "Nothing to do")
    }

    /// None picked, or the one picked gone (deleted, left): the Inbox.
    @Test(arguments: [nil, "deleted"]) func theInboxOtherwise(_ show: String?) {
        #expect(WidgetFace(snapshot, show: show, day: day).link == "wxnderlist://list/inbox")
    }

    @Test func tickedOnesAreGoneAtOnce() {
        let face = WidgetFace(snapshot, show: "smart:today", day: day, ticked: ["now", "now", "gone"])
        #expect(face.rows.map(\.id) == ["late"] && face.count == 1)
        let last = WidgetFace(snapshot, show: "smart:today", day: day, ticked: ["now", "late"])
        #expect(last.count == 0 && last.empty == "Nothing due today")
        #expect(WidgetFace(snapshot, show: "trip", day: day, ticked: ["t1"]).count == 39)
    }

    @Test(arguments: [nil, WidgetSnapshot.empty]) func signedOut(_ snapshot: WidgetSnapshot?) {
        let face = WidgetFace(snapshot, show: "smart:today", day: day)
        #expect(face.title == "No lists yet" && face.rows.isEmpty && face.count == nil && face.link == nil)
        #expect(face.empty == "Open Wxnderlist to see your lists")
        #expect(WidgetFace.choices(snapshot, show: nil, day: day).isEmpty)
    }

    @Test func choices() {
        let all = WidgetFace.choices(snapshot, show: "trip", day: day)
        #expect(all.map(\.title) == ["Today", "Tomorrow", "Starred", "Inbox", "Trip", "Bare"])
        #expect(all.filter(\.picked).map(\.id) == ["trip"])
        #expect(WidgetFace.choices(snapshot, show: nil, day: day).filter(\.picked).map(\.id) == ["inbox"])
    }

    @Test func sortedAsTheWidgetIsSet() {
        let items = [WidgetSnapshot.Item(id: "1", title: "tent 10", list: "Trip", overdue: false, starred: false),
                     .init(id: "3", title: "Tent 2", list: "Trip", overdue: false, starred: false, due: "2026-12-01"),
                     .init(id: "2", title: "Apples", list: "Trip", overdue: false, starred: false, due: "2026-11-20")]
        let snapshot = WidgetSnapshot(date: day, items: [], count: 0, lists: [.init(id: "trip", title: "Trip", items: items, count: 3)])
        func ids(_ sort: WidgetSnapshot.Sort) -> [String] { WidgetFace(snapshot, show: "trip", day: day, sort: sort).rows.map(\.id) }
        #expect(ids(.list) == ["1", "3", "2"])
        #expect(ids(.due) == ["2", "3", "1"])
        #expect(ids(.alpha) == ["2", "3", "1"])
        #expect(ids(.recent) == ["3", "2", "1"])
        #expect(WidgetFace(snapshot, show: "trip", day: day, sort: .alpha, ticked: ["2"]).rows.map(\.id) == ["3", "1"])
        #expect(WidgetFace.sorts(.alpha).map(\.title) == ["Same as the List", "Due Date", "Alphabetically", "Newest First"])
        #expect(WidgetFace.sorts(.alpha).filter(\.picked).map(\.id) == ["alpha"])
    }

    @Test func wholeRowsShareTheRoom() {
        let around = 2 * WidgetFace.margin + WidgetFace.header
        #expect(WidgetFace.room(height: 0) == (1, 30))
        #expect(WidgetFace.room(height: around + 120) == (4, 30))
        #expect(WidgetFace.room(height: around + 134) == (4, 33.5))
        #expect(WidgetFace.room(height: around + 119).rows == 3)
        #expect(WidgetFace.room(height: 5000) == (WidgetSnapshot.listItemLimit, 38))
        // Larger text: fewer, higher.
        #expect(WidgetFace.room(height: 28 + 42 + 90, text: 1.5) == (2, 45))
        for height in stride(from: 90.0, through: 700, by: 7) {
            for text in [0.85, 1, 1.3, 2] {
                let room = WidgetFace.room(height: height, text: text)
                #expect(room.rows == 1 || Double(room.rows) * room.each <= height - 28 - 28 * max(1, text) + 0.001)
            }
        }
    }

    @Test func linksToScreens() throws {
        #expect(ScreenLink(try #require(URL(string: "wxnderlist://smart/today"))) == .smart(.today))
        #expect(ScreenLink(try #require(URL(string: "wxnderlist://add"))) == .add)
        for other in ["wxnderlist://smart/nothing", "wxnderlist://smart", "https://add", "wxnderlist://list/1"] {
            #expect(ScreenLink(try #require(URL(string: other))) == nil)
        }
        // Each smart list a widget can show has a link the app opens.
        for kind in [Store.SmartList.today, .tomorrow, .starred, .assigned, .agents, .all] {
            #expect(ScreenLink(try #require(URL(string: "wxnderlist://smart/\(kind.rawValue)"))) == .smart(kind))
        }
    }
}
