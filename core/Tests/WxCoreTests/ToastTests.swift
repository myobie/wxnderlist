import Foundation
import Testing
@testable import WxCore

/// The small message at the bottom: fixtures/toast.json (the web's `Wx.Toast` passes the same), and what
/// happens to one that's up when the next thing is done.
struct ToastTests {
    struct File: Decodable {
        struct Undo: Decodable { let count: Int, words: String }
        struct Said: Decodable { let titles: [String], message: String }
        struct Stay: Decodable { let kind: String, words: String, seconds: Double }
        struct Moved: Decodable { let titles: [String], list: String, words: String, message: String }
        let undo: [Undo], completed: [Said], deleted: [Said], moved: [Moved], seconds: [Stay]
    }

    func items(_ titles: [String]) -> [Toast.Item] { titles.enumerated().map { Toast.Item(id: "t\($0.offset)", title: $0.element) } }

    @Test func words() throws {
        let file = try Fixtures.load("toast.json", as: File.self)
        for c in file.undo { #expect(Toast.completed(items(Array(repeating: "x", count: c.count))).words == c.words) }
        for c in file.completed { #expect(Toast.completed(items(c.titles)).message == c.message) }
        for c in file.moved {
            let moved = Toast.moved(items(c.titles), to: "l1", named: c.list)
            #expect(moved.words == c.words && moved.message == c.message && moved.listID == "l1")
            #expect(moved.isButton && !moved.undoes)
        }
        for c in file.deleted { #expect(Toast.deleted(items(c.titles)).message == c.message) }
    }

    @Test func howLongItStays() throws {
        for c in try Fixtures.load("toast.json", as: File.self).seconds {
            let toast: Toast = switch c.kind {
            case "undo": .completed(items(["x"]))
            case "moved": .moved(items(["x"]), to: "l1", named: "Groceries")
            case "done": .done(c.words)
            default: .problem(c.words)
            }
            #expect(toast.seconds == c.seconds, "\(c.words)")
        }
        #expect(Toast.working("Restoring the backup…").seconds == nil)
    }

    /// A short message is drawn; the whole sentence stays for VoiceOver.
    @Test func aProblemIsShort() {
        let theme = Refusal(type: .setting, settings: ["theme": "Classic"], reason: "is not allowed for theme", status: 422)
        #expect(theme.toast.words == "Couldn't save the theme." && theme.toast.message == theme.message)
        #expect(Refusal(type: .listPreference, settings: ["group_by": "due"], reason: "is not known", status: 200).toast.words == "Couldn't save Group By.")
        #expect(Refusal(type: .task, reason: "can't be blank", status: 422).toast.words == "Couldn't save your change.")
        #expect(Refusal(type: .task, reason: "This list is full.", status: 422).toast.words == "This list is full.")
        let export = Toast.problem("Couldn't export: Needs a connection to the server.")
        #expect(export.words == "Couldn't export." && export.message == "Couldn't export: Needs a connection to the server.")
        #expect(Toast.problem("That list isn't in this account").words == "That list isn't in this account")
        #expect(ImportResult.restored(Backup.Restored(lists: 1)).toast.words == "Backup restored")
    }

    @Test func severalSoonAfterEachOtherAreOneUndo() {
        let milk = Toast.Item(id: "a", title: "Milk"), eggs = Toast.Item(id: "b", title: "Eggs")
        let both = Toast.completed([milk]).followed(by: .completed([eggs]))
        #expect(both.items == [milk, eggs] && both.words == "Undo 2")
        // Ticked, reopened and ticked again: once.
        #expect(both.followed(by: .completed([milk])).items == [eggs, milk])
        // Reopened by hand: the message is about the other one, then goes.
        #expect(both.without("a") == .completed([eggs]))
        #expect(both.without("a")?.without("b") == nil)
        #expect(both.without("other") == both)
        // Something else takes its place.
        #expect(both.followed(by: .deleted([milk])) == .deleted([milk]))
        #expect(both.followed(by: .done("Copied")) == .done("Copied"))
    }
}
