import Foundation
import Testing
@testable import WxCore

/// To-dos by their titles in a message or comment being written (fixtures/linked_text.json).
struct LinkedTextTests {
    let file: JSONValue
    init() throws { file = try Fixtures.load("linked_text.json", as: JSONValue.self) }

    private func cases(_ key: String) throws -> [JSONValue] { try #require(file[key]?.arrayValue) }
    private func title(_ id: String) -> String? { file["titles"]?[id]?.stringValue }

    @Test func whatsSentShowsAsTitles() throws {
        for c in try cases("sent") {
            let linked = LinkedText(markdown: c["sent"]?.stringValue ?? "?")
            #expect(linked.text == c["shown"]?.stringValue)
            #expect(linked.links.count == c["links"]?.intValue)
            #expect(linked.markdown == c["sent"]?.stringValue)
        }
    }

    @Test func aLinkKeepsItsPlaceWhileTheTextChanges() throws {
        for c in try cases("edits") {
            var linked = LinkedText(markdown: c["sent"]?.stringValue ?? "?")
            linked.edit(to: c["to"]?.stringValue ?? "?", caret: c["caret"]?.intValue ?? -1)
            #expect(linked.markdown == c["after"]?.stringValue, "\(c["name"]?.stringValue ?? "")")
        }
    }

    @Test func aPastedLinkBecomesTheTitle() throws {
        for c in try cases("pasted") {
            var linked = LinkedText()
            linked.edit(to: c["text"]?.stringValue ?? "?", caret: 0)
            let caret = linked.titleLinks(caret: c["caret"]?.intValue ?? 0, title: title)
            #expect(linked.text == c["shown"]?.stringValue)
            #expect(linked.markdown == c["after"]?.stringValue)
            #expect(caret == c["caret_after"]?.intValue)
        }
    }

    @Test func aPickedToDoTakesTheTypedWordsPlace() throws {
        for c in try cases("put") {
            var linked = LinkedText(markdown: c["sent"]?.stringValue ?? "?")
            let id = try #require(file["titles"]?.objectValue?.first { $0.value == c["title"] }?.key)
            let caret = linked.put(id, title: c["title"]?.stringValue ?? "", at: (c["start"]?.intValue ?? 0)..<(c["end"]?.intValue ?? 0))
            #expect(linked.markdown == c["after"]?.stringValue)
            #expect(caret == c["caret"]?.intValue)
        }
    }

    @Test func theToDosOffered() throws {
        let offers = try #require(file["offers"])
        let strings = { (v: JSONValue?) in (v?.arrayValue ?? []).compactMap(\.stringValue) }
        let titles = strings(offers["titles"])
        for c in try #require(offers["cases"]?.arrayValue) {
            let found = Mention.taskOffers(c["typed"]?.stringValue ?? "?", titles: titles, names: strings(offers["names"])).map { titles[$0] }
            #expect(found == strings(c["titles"]), "\(c["typed"]?.stringValue ?? "")")
        }
    }

    /// A name or a to-do picked for the "@…" typed goes in its place, and a to-do before it stays a link.
    @Test func whatIsPickedReplacesWhatWasTyped() throws {
        var linked = LinkedText(markdown: "After [Firewood](wx://task/01a2c3ed-342f-7f86-ba8c-c9f545c96eaa) ask @be now")
        var caret = "After Firewood ask @be".count
        caret = linked.write("Ben Okafor", at: try #require(Mention.typing(linked.text, caret: caret)))
        #expect(linked.markdown == "After [Firewood](wx://task/01a2c3ed-342f-7f86-ba8c-c9f545c96eaa) ask @Ben Okafor now")
        #expect(String(linked.text.prefix(caret)) == "After Firewood ask @Ben Okafor ")

        linked = LinkedText(markdown: "Take @fi")
        caret = linked.put("01a2c3ed-342f-7f86-ba8c-c9f545c96eaa", title: "Firewood", at: try #require(Mention.typing(linked.text, caret: 8)))
        #expect(linked.markdown == "Take [Firewood](wx://task/01a2c3ed-342f-7f86-ba8c-c9f545c96eaa) " && caret == linked.text.count)
    }
}
