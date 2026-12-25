import Foundation
import Testing
@testable import WxCore

/// The add field's bar: chips to tap for a date, a star and who it's for.
struct AddChoicesTests {
    let now = ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z")!
    let utc = TimeZone(identifier: "UTC")!

    func labels(_ chips: [AddChoices.Chip]) -> [String] {
        chips.map { chip in
            switch chip {
            case .date(let s, let set): (set ? "✓" : "") + s.label
            case .star(let on): on ? "★" : "☆"
            case .assign(let who): "@" + (who ?? "")
            }
        }
    }

    @Test func nothingTypedNoChipsOrMenu() {
        #expect(AddChoices().chips(for: "  ", smartDates: true, canAssign: true, now: now, timeZone: utc).isEmpty)
        #expect(AddChoices().menu(for: "  ", smartDates: true, canAssign: true, now: now, timeZone: utc).isEmpty)
    }

    /// Only what applies is a chip (a date in the words); everything is in the … menu.
    @Test func chipsOnlyWhenTheyApplyTheMenuHasEverything() {
        let choices = AddChoices()
        #expect(labels(choices.chips(for: "buy milk", smartDates: true, canAssign: true, now: now, timeZone: utc)) == [])
        #expect(labels(choices.menu(for: "buy milk", smartDates: true, canAssign: true, now: now, timeZone: utc)) == ["Today", "Tomorrow", "☆", "@"])
        // "monday" is a date: taken (a set chip), and the menu offers to take it off.
        #expect(labels(choices.chips(for: "buy milk monday", smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["✓Monday"])
        #expect(labels(choices.menu(for: "buy milk monday", smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["✓Monday", "☆"])
        #expect(labels(choices.menu(for: "buy milk tomorrow", smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["✓Tomorrow", "☆"])
        // Smart dates off: the words aren't read, so no chip; Today and Tomorrow in the menu.
        #expect(labels(choices.chips(for: "buy milk friday", smartDates: false, canAssign: false, now: now, timeZone: utc)) == [])
        #expect(labels(choices.menu(for: "buy milk friday", smartDates: false, canAssign: false, now: now, timeZone: utc)) == ["Today", "Tomorrow", "☆"])
    }

    /// A page or a link has no date: its title keeps every word, and no chip shows.
    @Test func aPageOrLinkKeepsItsDateWords() {
        let choices = AddChoices()
        for text in ["/page Thu, 25. Dec", "page: Dinner tomorrow", "https://example.com/menu dinner friday", "Dinner friday\nBring wine"] {
            let submit = choices.submit(text, smartDates: true, now: now, timeZone: utc, languages: [])
            #expect(submit.text == text && submit.dates == nil, "\(text)")
            #expect(choices.chips(for: text, smartDates: true, canAssign: false, now: now, timeZone: utc, languages: []).isEmpty, "\(text)")
        }
        #expect(MixedAdd.parse(choices.submit("/page Thu, 25. Dec", smartDates: true, now: now, timeZone: utc).text, dates: .tapped(nil)).title == "Thu, 25. Dec")
        // "/todo" keeps it a to-do, so its date is taken.
        #expect(choices.submit("/todo Dinner friday", smartDates: true, now: now, timeZone: utc).dates?.dueDate == "2026-11-27")
    }

    @Test func aDateInAnotherLanguage() {
        let choices = AddChoices()
        #expect(labels(choices.chips(for: "Essen Do, 3. Dez", smartDates: true, canAssign: false, now: now, timeZone: utc, languages: ["de"])) == ["✓Dec 3"])
        #expect(choices.submit("Essen Do, 3. Dez", smartDates: true, now: now, timeZone: utc, languages: ["de"]).text == "Essen")
        #expect(choices.submit("Essen Do, 3. Dez", smartDates: true, now: now, timeZone: utc, languages: []).dates == nil)
    }

    @Test func tappingSetsEachAndAddingUsesThem() {
        var choices = AddChoices()
        let text = "call mom monday"
        _ = choices.tap(.star(on: false), text: text)
        choices.assigneeID = "sam"
        #expect(labels(choices.chips(for: text, smartDates: true, canAssign: true, now: now, timeZone: utc)) == ["✓Monday", "★", "@sam"])
        // Return takes the date in the words, as Reminders does: its words leave the title.
        let added = choices.adding(text, now: now, timeZone: utc)
        #expect(added.title == "call mom" && added.dueDate == "2026-11-30" && added.starred)
        #expect(choices.submit(text, smartDates: true, now: now, timeZone: utc).text == "call mom")
        // Smart dates off: nothing is taken from the words.
        #expect(choices.adding(text, smartDates: false, now: now, timeZone: utc).dueDate == nil)

        // Today keeps the words; tapped again (set), it's removed.
        var other = AddChoices()
        let today = other.menu(for: "buy milk", smartDates: true, canAssign: false, now: now, timeZone: utc)[0]
        #expect(other.tap(today, text: "buy milk") == "buy milk")
        #expect(other.adding("buy milk", now: now, timeZone: utc).dueDate == "2026-11-26")
        #expect(labels(other.chips(for: "buy milk", smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["✓Today"])
        let set = other.chips(for: "buy milk", smartDates: true, canAssign: false, now: now, timeZone: utc)[0]
        _ = other.tap(set, text: "buy milk")
        #expect(other.date == nil)
    }

    /// The date in the words, tapped, is turned off: its words stay in the title and nothing is
    /// due. The menu takes it back (its words leave then). Another date typed is taken again.
    @Test func tappingTheDateInTheWordsTurnsItOff() {
        var choices = AddChoices()
        let text = "pay rent friday"
        let chip = choices.chips(for: text, smartDates: true, canAssign: false, now: now, timeZone: utc)[0]
        #expect(choices.tap(chip, text: text) == text)
        #expect(labels(choices.chips(for: text, smartDates: true, canAssign: false, now: now, timeZone: utc)) == [])
        #expect(labels(choices.menu(for: text, smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["Tomorrow", "Today", "☆"])  // friday is tomorrow here
        let off = choices.adding(text, now: now, timeZone: utc)
        #expect(off.title == "pay rent friday" && off.dueDate == nil)
        // Typing on to another date: that one is taken.
        #expect(labels(choices.chips(for: "pay rent friday at 5pm", smartDates: true, canAssign: false, now: now, timeZone: utc)) == ["✓Tomorrow at 5 PM"])
        // Taken back from the menu.
        let back = choices.menu(for: text, smartDates: true, canAssign: false, now: now, timeZone: utc)[0]
        #expect(choices.tap(back, text: text) == "pay rent")
        #expect(choices.adding("pay rent", now: now, timeZone: utc).dueDate == "2026-11-27")
    }
}
