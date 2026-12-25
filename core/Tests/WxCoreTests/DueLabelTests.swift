import Foundation
import Testing
@testable import WxCore

/// Due labels work out days from a date's numbers. The calendar says the same.
struct DueLabelTests {
    static var gregorian: Calendar { Calendar(identifier: .gregorian) }

    @Test func daysMoveAsTheCalendarMovesThem() throws {
        var day = "2023-12-25"
        for _ in 0..<1200 {
            let date = try #require(DueLabel.parse(day))
            let c = Self.gregorian.dateComponents([.year, .month, .day], from: date)
            #expect(String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) == day)
            let next = Self.gregorian.dateComponents([.year, .month, .day], from: Self.gregorian.date(byAdding: .day, value: 1, to: date)!)
            let moved = DueLabel.shift(day, 1)
            #expect(moved == String(format: "%04d-%02d-%02d", next.year!, next.month!, next.day!))
            #expect(DueLabel.shift(moved, -1) == day)
            day = moved
        }
        #expect(DueLabel.shift("2100-02-28", 1) == "2100-03-01")
        #expect(DueLabel.shift("2000-02-28", 1) == "2000-02-29")
        #expect(DueLabel.shift("1970-01-01", -1) == "1969-12-31")
    }

    @Test func whatIsNotADayStaysAsItIs() {
        for odd in ["", "soon", "2026-02-30", "2026-13-01", "26-01-01", "2026-01", "2026-01-01T10:00"] {
            #expect(DueLabel.parse(odd) == nil)
            #expect(DueLabel.shift(odd, 1) == odd)
            #expect(DueLabel.short(odd, today: "2026-12-25") == odd)
        }
    }

    @Test func aWeekdayWithinTheWeekThenADateThenItsYear() throws {
        func written(_ day: String, _ template: String) throws -> String {
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate(template)
            return f.string(from: try #require(DueLabel.parse(day)))
        }
        let today = "2026-12-25"
        #expect(DueLabel.short("2026-12-25", today: today) == "Today")
        #expect(DueLabel.short("2026-12-26", today: today) == "Tomorrow")
        #expect(DueLabel.short("2026-12-24", today: today) == "Yesterday")
        #expect(try DueLabel.short("2026-12-31", today: today) == written("2026-12-31", "EEEE"))
        #expect(try DueLabel.short("2026-12-20", today: today) == written("2026-12-20", "EEE MMM d"))
        #expect(try DueLabel.short("2027-01-01", today: today) == written("2027-01-01", "MMM d yyyy"))
        #expect(try DueLabel.short("2027-01-02", today: "2026-12-28") == written("2027-01-02", "EEEE"))
        #expect(try DueLabel.long("2027-01-02", today: today) == written("2027-01-02", "EEEE MMMM d"))
    }
}
