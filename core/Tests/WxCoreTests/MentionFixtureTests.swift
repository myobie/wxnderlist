import Foundation
import Testing
@testable import WxCore

struct MentionFixtureTests {
    struct Fixture: Decodable {
        struct Case: Decodable {
            let input: String
            let title: String
            let assignee: String?
        }
        let members: [String]
        let cases: [Case]
    }

    @Test func mentionsMatchTheSharedFixture() throws {
        let url = Fixtures.directory.appendingPathComponent("mentions.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        for c in fixture.cases {
            let (title, index) = Mention.extract(c.input, names: fixture.members)
            #expect(title == c.title, "\(c.input)")
            #expect(index.map { fixture.members[$0] } == c.assignee, "\(c.input)")
        }
    }

    struct CommentFixture: Decodable {
        struct Case: Decodable {
            let text: String
            let mentioned: [String]
        }
        let members: [String]
        let cases: [Case]
    }

    @Test func commentMentionsMatchTheSharedFixture() throws {
        let url = Fixtures.directory.appendingPathComponent("comment_mentions.json")
        let fixture = try JSONDecoder().decode(CommentFixture.self, from: Data(contentsOf: url))
        for c in fixture.cases {
            #expect(Mention.inComment(c.text, names: fixture.members).map { fixture.members[$0] } == c.mentioned, "\(c.text)")
        }
    }

    @Test func typingAMentionFindsWhatsBeingTyped() {
        #expect(Mention.typing("hi @jo", caret: 6) == .init(start: 3, query: "jo"))
        #expect(Mention.typing("@", caret: 1) == .init(start: 0, query: ""))
        #expect(Mention.typing("hi @Claude (B", caret: 13) == .init(start: 3, query: "Claude (B"))
        #expect(Mention.typing("(@bo", caret: 4) == .init(start: 1, query: "bo"))
        // An email address, another line, or the caret before the @: not a mention.
        #expect(Mention.typing("ann@exa", caret: 7) == nil)
        #expect(Mention.typing("@jo\nok", caret: 6) == nil)
        #expect(Mention.typing("hi @jo", caret: 2) == nil)
    }

    @Test func offersAreNamesTheQueryStarts() {
        let names = ["Ann Lee", "John", "Claude (Ann)", "Bob Smith", "Claude (Bob)"]
        #expect(Mention.offers("", names: names) == [0, 1, 2, 3, 4])
        #expect(Mention.offers("cl", names: names) == [2, 4])
        #expect(Mention.offers("smi", names: names) == [3])
        #expect(Mention.offers("claude (b", names: names) == [4])
        #expect(Mention.offers("ann lee x", names: names) == [])
    }

    @Test func completingWritesTheWholeNameAndASpace() {
        let typing = Mention.typing("thanks @cl", caret: 10)!
        let done = Mention.complete("thanks @cl", typing, name: "Claude (Bob)")
        #expect(done.text == "thanks @Claude (Bob) ")
        #expect(done.caret == done.text.count)
        // In the middle: the words after stay, one space between.
        let mid = Mention.complete("ask @jo about it", Mention.typing("ask @jo about it", caret: 7)!, name: "John")
        #expect(mid.text == "ask @John about it")
        #expect(mid.caret == 10)
        // What's written is the mention a comment finds.
        #expect(Mention.inComment(done.text, names: ["Claude (Ann)", "Claude (Bob)"]) == [1])
    }
}
