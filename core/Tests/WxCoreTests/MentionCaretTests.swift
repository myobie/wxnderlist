import Testing
@testable import WxCore

/// An "@" typed anywhere in a comment offers people, on a field that doesn't say where its
/// caret is (Android's): the caret is worked out from each edit.
struct MentionCaretTests {
    let names = ["Ben Brooks", "Ann Avery"]

    /// Types `typed` one character at a time at `at`, as a keyboard does; the offers at the end.
    func offers(typing typed: String, into text: String, at: Int) -> [String] {
        var current = text
        var caret = at
        for c in typed {
            var chars = Array(current)
            chars.insert(c, at: caret)
            let next = String(chars)
            caret = Mention.caretAfterEdit(old: current, new: next)
            current = next
        }
        guard let typing = Mention.typing(current, caret: caret) else { return [] }
        return Mention.offers(typing.query, names: names).map { names[$0] }
    }

    @Test func atTheStartOfAnEmptyComment() {
        #expect(offers(typing: "@Be", into: "", at: 0) == ["Ben Brooks"])
    }

    @Test func afterOtherWords() {
        #expect(offers(typing: "@Be", into: "Thanks ", at: 7) == ["Ben Brooks"])
    }

    @Test func inTheMiddleOfAComment() {
        #expect(offers(typing: "@An", into: "Thanks  for the keys", at: 7) == ["Ann Avery"])
    }

    @Test func notInsideAWord() {
        #expect(offers(typing: "@Be", into: "mail", at: 4) == [])
    }

    @Test func theCaretAfterEdits() {
        #expect(Mention.caretAfterEdit(old: "ab", new: "a@b") == 2)
        #expect(Mention.caretAfterEdit(old: "abc", new: "ac") == 1)
        #expect(Mention.caretAfterEdit(old: "", new: "hi") == 2)
        // A doubled letter: the caret is after the inserted one either way.
        #expect(Mention.caretAfterEdit(old: "see", new: "seee") == 4)
        // A keyboard replacing a word (autocorrect): after the replacement.
        #expect(Mention.caretAfterEdit(old: "teh keys", new: "the keys") == 3)
    }
}
