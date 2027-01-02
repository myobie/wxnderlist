import SwiftUI
import UIKit
@testable import WxCore
import XCTest
@testable import Wxnderlist

/// A list's chat: a place in the path, what's being written in it, and the field it's written in.
/// Its server is nowhere, and each test has a store of its own. (The rules are WxCore's: fixtures/list_chat.json.)
@MainActor final class ListChatTests: XCTestCase {
    private var session: Session!
    private var list = "", other = ""

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        session = try Session(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "test", userID: "ann"),
                              storePath: folder.appendingPathComponent("store.sqlite").path)
        try session.store.setMeta("user_id", "ann")
        try session.store.setMeta(Store.listChatKey, "on")
        list = try await session.engine.createList(title: "Weekend trip").id
        other = try await session.engine.createList(title: "Home").id
        try session.store.write { [list] db in
            for (id, name) in [("ann", "Ann Avery"), ("ben", "Ben Okafor")] {
                try UserRecord(id: id, revision: 1, name: name, email: "\(id)@example.com").save(db)
            }
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "ben", listID: list, role: "editor", canInvite: false,
                                 status: "accepted", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)
        }
    }

    private func until(_ what: () throws -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if try what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: The path

    func testALinkedToDoOpensOverTheChatAndBackReturnsToIt() async throws {
        let tent = try await session.engine.createTask(listID: list, title: "Pack the tent").id
        session.path = [.list(list)]
        session.openChat(list)
        XCTAssertEqual(session.path, [.list(list), .chat(list)])
        XCTAssertTrue(session.openLinked(URL(string: "wx://task/\(tent)")!))
        XCTAssertTrue(session.openLinked(URL(string: "wx://task/\(tent)")!), "tapped twice")
        XCTAssertEqual(session.path, [.list(list), .chat(list), .task(tent)])
        session.path.removeLast()
        XCTAssertEqual(session.path.last, .chat(list))
        // Another address is the system's to open, and so is a to-do that isn't here.
        XCTAssertFalse(session.openLinked(URL(string: "https://example.com")!))
        XCTAssertFalse(session.openLinked(URL(string: "wx://task/\(UUIDv7.generate())")!))
    }

    func testAChatThatIsGoneLeavesThePath() async throws {
        let tent = try await session.engine.createTask(listID: list, title: "Pack the tent").id
        session.path = [.list(list), .chat(list), .task(tent)]
        session.followChat()
        XCTAssertEqual(session.path.count, 3)
        try session.store.setMeta(Store.listChatKey, "off")
        session.followChat()
        XCTAssertEqual(session.path, [.list(list)])
        session.openChat(list)
        XCTAssertEqual(session.path, [.list(list)], "no chat to open")
    }

    func testTheActivityOpensTheChatAMessageIsIn() async throws {
        let tent = try await session.engine.createTask(listID: list, title: "Pack the tent").id
        try session.store.write { [list] db in
            try CommentRecord(id: UUIDv7.generate(now: Date().addingTimeInterval(-60)), revision: 1, taskID: tent, listID: list, authorID: "ben", text: "The big one", editedAt: nil).insert(db)
            try MessageRecord(id: UUIDv7.generate(), revision: 1, listID: list, authorID: "ben", text: "@Ann can you bring the stove?").insert(db)
        }
        let events = ActivityFeed.build(try session.store.activity()).days.flatMap(\.events)
        for (kind, place) in [(Store.ActivityItem.Kind.mentioned, Destination.chat(list)), (.commented, .task(tent))] {
            let e = try XCTUnwrap(events.first { $0.kind == kind })
            session.path = [.list(other)]
            session.openFromActivity(task: e.taskID, list: e.listID, chat: e.messageID != nil)
            XCTAssertEqual(session.path, [.list(list), place])
        }
    }

    func testWhatIsPointedAtGoesWithTheChat() {
        session.openChat(list)
        session.chat.pointed = "message"
        session.path = [.list(list)]
        XCTAssertNil(session.chat.pointed)
    }

    /// No banner for what's in front of you: the chat with nothing over it.
    func testWhetherAChatIsLookedAt() {
        XCTAssertFalse(session.looksAtChat(list))
        session.openChat(list)
        XCTAssertTrue(session.looksAtChat(list))
        XCTAssertFalse(session.looksAtChat(other))
        session.sharing = .list(list)
        XCTAssertFalse(session.looksAtChat(list))
        session.sharing = nil
        session.showActivity = true
        XCTAssertFalse(session.looksAtChat(list))
        session.showActivity = false
        session.path.append(.task("t"))
        XCTAssertFalse(session.looksAtChat(list))
    }

    // MARK: Writing

    func testWhatIsHalfWrittenStaysWithItsList() async throws {
        session.chat.setDraft(LinkedText(markdown: "Who drives?"), list)
        XCTAssertEqual(session.chat.draft(other).text, "")
        session.path = [.list(other), .chat(other)]
        session.path = [.list(list), .chat(list)]
        XCTAssertEqual(session.chat.draft(list).text, "Who drives?")
        session.sendDraft(list)
        XCTAssertEqual(session.chat.draft(list).text, "", "empty at once")
        let sent = try await until { try session.store.messages(inList: list).map(\.text) == ["Who drives?"] }
        XCTAssertTrue(sent)
        session.sendDraft(list)
        session.chat.setDraft(LinkedText(markdown: "  \n"), list)
        session.sendDraft(list)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(try session.store.messages(inList: list).count, 1, "nothing isn't sent")
    }

    /// A message of mine changed in the box: what was half written waits, and is back.
    func testAMessageIsChangedInTheBox() async throws {
        let id = try await session.engine.addMessage(toList: list, text: "I will").id
        func edit() throws { let m = try XCTUnwrap(session.store.chatPane(list: list)?.messages.first); session.chat.changeWriting(list) { $0.start(m) } }
        session.chat.setDraft(LinkedText(markdown: "and snacks"), list)
        try edit()
        XCTAssertEqual(session.chat.draft(list).text, "I will")
        session.sendDraft(list)
        XCTAssertNil(session.chat.writing(list).edit, "nothing changed: it only stops")
        XCTAssertEqual(session.chat.draft(list).text, "and snacks")
        // Too long: the words stay, still being changed.
        try edit()
        let long = String(repeating: "a", count: 200_000)
        session.chat.setDraft(LinkedText(markdown: long), list)
        session.sendDraft(list)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.chat.writing(list).edit?.text.text, long)
        session.chat.setDraft(LinkedText(markdown: "I will, on Friday"), list)
        session.sendDraft(list)
        let saved = try await until { session.chat.writing(list).edit == nil }
        XCTAssertTrue(saved)
        XCTAssertEqual(try session.store.messages(inList: list).map(\.text), ["I will, on Friday"])
        XCTAssertEqual(session.chat.draft(list).text, "and snacks")
        // Deleted elsewhere.
        try edit()
        try await session.engine.deleteMessage(id)
        session.followChat()
        XCTAssertNil(session.chat.writing(list).edit)
    }

    func testARefusedMessageGoesBackInTheBox() async throws {
        let long = String(repeating: "a", count: 200_000)
        session.path = [.list(list)]
        session.chat.sent = ChatGlance.Line(userID: "ann", words: "a", at: Date())
        session.sendMessage(long, to: list)
        session.chat.setDraft(LinkedText(markdown: "and snacks"), list)
        let back = try await until { session.chat.draft(list).text == long + "\nand snacks" }
        XCTAssertTrue(back)
        XCTAssertNil(session.chat.sent)
        XCTAssertEqual(session.path, [.list(list), .chat(list)], "its words are in the chat's box")
        XCTAssertEqual(try session.store.messages(inList: list).count, 0)
    }

    func testAtOffersPeopleThenToDos() async throws {
        let bench = try await session.engine.createTask(listID: list, title: "Bench for the fire").id
        let offers = try XCTUnwrap(MentionChips.offers("Ask @be", caret: 7, listID: list, session))
        XCTAssertEqual(offers.names, ["Ben Okafor"])
        XCTAssertEqual(offers.tasks.map(\.id), [bench])
        // Not the to-do a comment is on; and first in the add field, a name only.
        XCTAssertEqual(MentionChips.offers("@be", caret: 3, listID: list, except: bench, session)?.tasks.count, 0)
        XCTAssertEqual(MentionChips.offers("@be", caret: 3, listID: list, tasks: false, session)?.tasks.count, 0)
        XCTAssertNil(MentionChips.offers("Ask Ben", caret: 7, listID: list, session))
    }

    // MARK: The field

    /// The field the chat, the add field and the comments are written in, in a window.
    @MainActor private final class Box {
        var text = LinkedText(), caret = 0, focused = false, returned = 0
        let titles: [String: String], returns: Bool, done: Bool
        private(set) var host: UIHostingController<AnyView>!
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))

        init(_ titles: [String: String] = [:], returns: Bool = false, done: Bool = false) {
            (self.titles, self.returns, self.done) = (titles, returns, done)
            host = UIHostingController(rootView: field)
            window.rootViewController = host
            window.makeKeyAndVisible()
            draw()
        }

        var about: String?, saysStop = false
        private var field: AnyView {
            AnyView(WritingField(text: Binding { self.text } set: { self.text = $0 }, caret: Binding { self.caret } set: { self.caret = $0 },
                                 focused: Binding { self.focused } set: { self.focused = $0 }, placeholder: "Message…",
                                 swatch: Swatch(appearance: .default, systemDark: false),
                                 message: .init(names: ["Ben Okafor"], linkTitle: { [titles] in titles[$0] }),
                                 about: about, saysStop: saysStop, onReturn: returns ? { self.returned += 1 } : nil, doneWhenEmpty: done))
        }

        func draw() {
            host.rootView = field
            // (SwiftUI draws on the run loop's next turns.)
            for _ in 0..<3 { host.view.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }

        var view: WritingTextView {
            func find(_ v: UIView) -> WritingTextView? { v as? WritingTextView ?? v.subviews.lazy.compactMap(find).first }
            return find(host.view)!
        }

        func type(_ words: String) {
            if view.delegate?.textView?(view, shouldChangeTextIn: view.selectedRange, replacementText: words) != false { view.insertText(words) }
            draw()
        }

        func colour(at i: Int) -> UIColor? { view.textStorage.attribute(.foregroundColor, at: i, effectiveRange: nil) as? UIColor }
    }

    func testAPastedToDoLinkIsItsTitle() {
        let id = UUIDv7.generate(), box = Box([id: "Pack the tent"])
        box.type("Who does wx://task/\(id)")
        XCTAssertEqual(box.view.text, "Who does Pack the tent")
        box.type("?")
        XCTAssertEqual(box.text.markdown, "Who does [Pack the tent](wx://task/\(id))?")
        XCTAssertEqual(box.view.selectedRange.location, "Who does Pack the tent?".count)
    }

    func testNamesAndTitlesAreInTheLinkColour() {
        let swatch = Swatch(appearance: .default, systemDark: false), box = Box()
        box.text = LinkedText(markdown: "@Ben Okafor take [Firewood](wx://task/01a2c3ed-342f-7f86-ba8c-c9f545c96eaa) 👍 now")
        box.draw()
        let words = box.view.text as NSString
        for (part, colour) in [("@Ben Okafor", swatch.link), (" take ", swatch.fgPrimary), ("Firewood", swatch.link), ("now", swatch.fgPrimary)] {
            let range = words.range(of: part)
            XCTAssertEqual(box.colour(at: range.location), UIColor(colour), part)
            XCTAssertEqual(box.colour(at: NSMaxRange(range) - 1), UIColor(colour), part)
        }
    }

    /// With no × beside the field, VoiceOver puts the keyboard away with an action, while there's one to put away.
    func testVoiceOverCanStopWriting() throws {
        let box = Box()
        (box.saysStop, box.focused) = (true, true)
        box.draw()
        let stop = try XCTUnwrap(box.view.accessibilityCustomActions?.first)
        XCTAssertEqual(stop.name, "Stop writing")
        XCTAssertEqual(stop.actionHandler?(stop), true)
        XCTAssertFalse(box.focused)
        box.draw()
        XCTAssertNil(box.view.accessibilityCustomActions)
        // The add field has its ×.
        (box.saysStop, box.focused) = (false, true)
        box.draw()
        XCTAssertNil(box.view.accessibilityCustomActions)
    }

    func testReturnIsANewLineOrAdds() {
        let message = Box(), toDo = Box(returns: true)
        message.type("One"); message.type("\n"); message.type("two")
        XCTAssertEqual(message.text.text, "One\ntwo")
        toDo.type("One"); toDo.type("\n")
        XCTAssertEqual(toDo.text.text, "One")
        XCTAssertEqual(toDo.returned, 1)
    }

    /// With nothing written, a message's Return is Done. It's a new line with words there, and Done again once they're sent.
    func testReturnIsDoneInAnEmptyMessage() {
        let box = Box(done: true)
        box.focused = true
        box.draw()
        XCTAssertEqual(box.view.returnKeyType, .done)
        box.type("One")
        XCTAssertEqual(box.view.returnKeyType, .default)
        box.type("\n")
        XCTAssertEqual(box.text.text, "One\n")
        XCTAssert(box.focused)
        (box.text, box.caret) = (LinkedText(), 0)
        box.draw()
        XCTAssertEqual(box.view.returnKeyType, .done)
        box.type("\n")
        XCTAssertEqual(box.text.text, "")
        XCTAssertFalse(box.focused)
    }

    /// While a first letter is being composed (Japanese, an accent) the key stays as it is: changing it would end that.
    func testTheReturnKeyWaitsForAComposedLetter() {
        let box = Box(done: true)
        box.focused = true
        box.draw()
        box.view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        box.draw()
        XCTAssertEqual(box.text.text, "\u{304B}")
        XCTAssertNotNil(box.view.markedTextRange, "the letter isn't being composed any more")
        XCTAssertEqual(box.view.returnKeyType, .done)
        box.view.unmarkText()
        box.type("\u{306A}")
        XCTAssertEqual(box.text.text, "\u{304B}\u{306A}")
        XCTAssertEqual(box.view.returnKeyType, .default)
    }

    /// Words put in from outside (a name picked, a draft emptied by Send) show, with the caret where it's said to be.
    func testWhatIsPutInShows() {
        let box = Box()
        box.type("Ask @be")
        XCTAssertEqual(box.caret, 7)
        box.caret = box.text.write("Ben Okafor", at: Mention.typing(box.text.text, caret: box.caret)!)
        box.draw()
        XCTAssertEqual(box.view.text, "Ask @Ben Okafor ")
        box.type("too")
        XCTAssertEqual(box.text.text, "Ask @Ben Okafor too")
        (box.text, box.caret) = (LinkedText(), 0)
        box.draw()
        XCTAssertEqual(box.view.text, "")
        XCTAssertFalse(box.view.placeholderLabel.isHidden)
    }

    /// A message to change, and what was half written after it: the caret is at the words' end, wherever it was.
    func testTheCaretIsAtTheEndOfAMessageToChange() {
        let box = Box()
        box.type("Hi")
        (box.text, box.about) = (LinkedText(markdown: "I’ll bring it."), "message")
        box.draw()
        XCTAssertEqual(box.view.caret, 14)
        box.type("!")
        XCTAssertEqual(box.text.text, "I’ll bring it.!")
        (box.text, box.about) = (LinkedText(markdown: "And snacks for the evening"), nil)
        box.draw()
        XCTAssertEqual(box.view.caret, 26)
    }

    // MARK: Beside the list

    /// Beside the list (an iPad), a to-do and the chat leave each other open. Over it (an iPhone), a to-do from a notification takes the chat's place.
    func testAToDoBesideTheListLeavesTheChatOpen() async throws {
        let tent = try await session.engine.createTask(listID: list, title: "Pack the tent").id, milk = try await session.engine.createTask(listID: other, title: "Oat milk").id
        session.besideList = true
        session.openChat(list)
        session.open(taskID: tent)
        XCTAssertEqual(session.path, [.list(list), .chat(list), .task(tent)])
        XCTAssertTrue(session.looksAtChat(list), "both are in front")
        XCTAssertEqual(session.screens, [.list(list), .task(tent)])
        session.closeChat(list)
        XCTAssertEqual(session.path, [.list(list), .task(tent)])
        session.openChat(list)
        session.openChat(list)
        XCTAssertEqual(session.path, [.list(list), .chat(list), .task(tent)])
        session.screens = [.list(list)]
        XCTAssertEqual(session.path, [.list(list), .chat(list)], "the to-do closed alone")
        session.open(taskID: milk)
        XCTAssertEqual(session.path, [.list(other), .task(milk)], "another list hasn't this chat")
        session.besideList = false
        session.openChat(list)
        session.open(taskID: tent)
        XCTAssertEqual(session.path, [.list(list), .task(tent)])
    }
}
