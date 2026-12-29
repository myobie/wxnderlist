import AppKit
import Testing
@testable import WxCore
@testable import Wxnderlist

/// A list's chat in the detail pane: opened from the list's people, written in, read, and always what the
/// store and the session say. What it shows is WxCore's ChatPane (fixtures/list_chat.json).
@MainActor @Suite(.serialized) final class ListChatViewTests {
    let model: AppModel
    let controller: MainWindowController
    let list: String, home: String
    private let defaults = ["lastSelection", "lastBeside"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
    /// Deleted when the app quits: a view can still read its store after its test.
    nonisolated(unsafe) private static var folders: [URL] = []
    private static let deletesAtExit: Void = { atexit { ListChatViewTests.folders.forEach { try? FileManager.default.removeItem(at: $0) } } }()

    init() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("list-chat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = Self.deletesAtExit
        Self.folders.append(folder)
        let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
        setenv("WX_APP_HOME", folder.path, 1)
        defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
        try #require(Account.directory.path == folder.path)
        model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "ann"))
        try model.store.setMeta("user_id", "ann")
        try model.store.setMeta(Store.listChatKey, "on")
        list = try await model.engine.createList(title: "Weekend trip").id
        home = try await model.engine.createList(title: "Home").id
        try model.store.write { [list] db in
            for (id, name, kind) in [("ann", "Ann Avery", "person"), ("ben", "Ben Okafor", "person"), ("claude", "Claude", "agent")] {
                var user = UserRecord(id: id, revision: 1, name: name, email: "\(id)@example.com")
                user.kind = kind
                if kind == "agent" { user.ownerID = "ann" }
                try user.save(db)
                guard id != "ann" else {
                    // Ann was on the list before anything was said: what came earlier isn't unread.
                    try db.execute(sql: "UPDATE list_memberships SET id = ? WHERE list_id = ? AND user_id = 'ann'",
                                   arguments: [UUIDv7.generate(now: Date().addingTimeInterval(-10_000)), list])
                    continue
                }
                try MembershipRecord(id: UUIDv7.generate(now: Date().addingTimeInterval(-9000)), revision: 1, userID: id, listID: list, role: "editor", canInvite: false,
                                     status: "accepted", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
        }
        controller = MainWindowController(model: model)
        controller.window?.setContentSize(NSSize(width: 1200, height: 800))
        model.selection = .list(list)
        chat.isLookedAt = { false }
        await turn()
    }

    isolated deinit {
        for (key, was) in defaults { UserDefaults.standard.set(was, forKey: key) }
    }

    var detail: TaskDetailViewController { controller.pages.activeDetail }
    var chat: ListChatView { detail.chat }
    var tasks: TaskListViewController { controller.pages.tasks }

    /// Changes post on the main queue's next turns.
    func turn() async {
        for _ in 0..<4 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func until(_ what: () throws -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if try what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @discardableResult func says(_ who: String, _ text: String, ago: TimeInterval = 60) throws -> String {
        let at = Date().addingTimeInterval(-ago), id = UUIDv7.generate(now: at)
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try model.store.write { [list] db in
            try MessageRecord(id: id, revision: 1, createdAt: time.string(from: at), listID: list, authorID: who, text: text).insert(db)
        }
        return id
    }

    /// The chat as it reads, top to bottom.
    func shown(_ chat: ListChatView) -> [String] {
        var out = [chat.titleLabel.stringValue]
        for v in chat.scroll.isHidden ? [] : chat.content.arrangedSubviews {
            if let c = v as? CommentView {
                out += [c.text.stringValue, c.meta.stringValue]
            } else if let s = v as? ChatStatusView {
                out.append(s.line.stringValue)
                if s.detail.superview != nil { out.append(s.detail.stringValue) }
                if let start = s.start { out.append(start.title) }
            }
        }
        for v in chat.empty.isHidden ? [] : chat.empty.arrangedSubviews {
            if let words = (v as? NSTextField)?.stringValue ?? (v as? NSButton)?.accessibilityLabel() { out.append(words) }
        }
        if !chat.well.isHidden { out.append("[\(chat.field.stringValue)]") }
        return out
    }

    // MARK: Opening and closing

    @Test func thePeopleOpenAndCloseIt() async throws {
        #expect(tasks.people.label == "Chat with Ben Okafor and Claude (Ann)" || tasks.people.label == "Chat with Claude (Ann) and Ben Okafor", "\(tasks.people.label)")
        #expect(tasks.peopleRim.isHidden && !model.showsDetail)
        tasks.peopleClicked()
        await turn()
        #expect(model.openChat == list && detail.showsChat && !tasks.peopleRim.isHidden)
        #expect(detail.scroll.isHidden && detail.header.isHidden && detail.commentRow.isHidden && detail.star.isHidden)
        tasks.peopleClicked()
        await turn()
        #expect(!model.showsDetail && tasks.peopleRim.isHidden)
    }

    @Test func aToDoTakesItsPlaceAndAnotherListClosesIt() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        await turn()
        model.chatOpen = true
        await turn()
        model.selectedTaskIDs = [pack]
        await turn()
        #expect(!model.chatOpen && !detail.showsChat && !detail.scroll.isHidden && detail.titleField.stringValue == "Pack the tent")
        model.chatOpen = true
        await turn()
        #expect(model.selectedTaskIDs.isEmpty && detail.showsChat)
        model.selection = .list(home)
        await turn()
        #expect(!model.chatOpen)
        // Back, to the list and its chat.
        model.goBack()
        await turn()
        #expect(model.selection == .list(list) && model.openChat == list && detail.showsChat)
    }

    @Test func aLinkedToDoOpensAndBackReturnsToTheChat() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        try says("claude", "I added [Pack the tent](wx://task/\(pack)).")
        model.chatOpen = true
        await turn()
        let row = try #require(chat.content.arrangedSubviews.first as? CommentView)
        #expect(row.text.stringValue == "I added Pack the tent.")
        #expect(row.text.onLink?(try #require(URL(string: "wx://task/\(pack)"))) == true)
        await turn()
        #expect(model.selectedTaskIDs == [pack] && !model.chatOpen)
        model.goBack()
        await turn()
        #expect(model.selectedTaskIDs.isEmpty && detail.showsChat)
        #expect(row.text.onLink?(try #require(URL(string: "https://example.com"))) == false)
    }

    @Test func withoutChatsThePeopleShareAsBefore() async throws {
        model.chatOpen = true
        await turn()
        try model.store.setMeta(Store.listChatKey, "off")
        model.storeChanged()
        await turn()
        #expect(!model.chatOpen && model.chatList == nil && tasks.people.label == "Members" && tasks.peopleRim.isHidden)
    }

    @Test func besideAnotherListOnlyOneIsOpen() async throws {
        model.toggleBeside(.list(home))
        await turn()
        let task = try await model.engine.createTask(listID: home, title: "Laundry").id
        model.chatOpen = true
        await turn()
        #expect(controller.pages.detailInPages && model.showsDetail)
        let beside = try #require(model.beside.first)
        beside.selectedTaskIDs = [task]
        await turn()
        #expect(!model.chatOpen && beside.showsDetail && !model.showsDetail)
    }

    // MARK: What it shows

    /// After every change, what's there is what a chat opened now would show.
    @Test func itShowsWhatAFreshOneWould() async throws {
        model.chatOpen = true
        func expectFresh(_ step: String) async throws {
            _ = try await until { self.model.writing == 0 }
            model.storeChanged()
            await turn()
            let fresh = ListChatView(model: model)
            fresh.isLookedAt = { false }
            fresh.frame = chat.frame
            fresh.draw(try #require(try model.store.chatPane(list: list)))
            #expect(shown(chat) == shown(fresh), "\(step)")
        }
        try await expectFresh("empty")
        let first = try says("ben", "The cabin is booked.", ago: 900)
        try await expectFresh("a message")
        try says("ann", "@Claude split what’s left", ago: 600)
        try await expectFresh("Claude hasn't picked it up")
        try await model.store.write { db in try db.execute(sql: "UPDATE messages SET text = 'The cabin is booked for two.', edited_at = '2026-12-29T10:00:00.000Z' WHERE id = ?", arguments: [first]) }
        try await expectFresh("edited")
        try says("claude", "Done.", ago: 5)
        try await expectFresh("answered")
        try await model.store.write { db in try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [first]) }
        try await expectFresh("deleted")
        chat.write("Half a thought")
        try await expectFresh("being written")
        try await model.store.write { [list] db in
            try db.execute(sql: "UPDATE list_memberships SET role = 'viewer' WHERE list_id = ? AND user_id = 'ann'", arguments: [list])
        }
        try await expectFresh("only looking")
        #expect(!chat.field.isEnabled && chat.field.placeholderAttributedString?.string == "You can only view this list" && shown(chat).last == "[]")
        // A click on it, or beside its words, starts nothing.
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: chat.well.convert(NSPoint(x: 4, y: 4), to: nil), modifierFlags: [], timestamp: 0,
                                                    windowNumber: controller.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        chat.well.mouseDown(with: click)
        chat.field.mouseDown(with: click)
        #expect(chat.field.currentEditor() == nil && !(controller.window?.firstResponder === chat.field))
    }

    @Test func theTimeShowsOnlyUnderThePointer() async throws {
        try says("ben", "The cabin is booked.", ago: 300)
        model.chatOpen = true
        await turn()
        let row = try #require(chat.content.arrangedSubviews.first as? CommentView)
        #expect(row.meta.stringValue == "Ben Okafor")
        row.onPoint?(true)
        #expect(row.meta.stringValue.hasPrefix("Ben Okafor · "))
        row.onPoint?(false)
        #expect(row.meta.stringValue == "Ben Okafor")
    }

    @Test func whoAMessageNamesIsInTheLinkColour() {
        let palette = model.palette
        let text = ListChatView.text("**Hi** @Claude, can you?", names: ["Ann Avery", "Claude"], palette: palette)
        #expect(text.string == "Hi @Claude, can you?")
        #expect(text.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor == palette.link)
        #expect(text.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? NSColor == palette.fgPrimary)
    }

    @Test func anEmptyChatWritesAQuestionInTheBox() async throws {
        model.chatOpen = true
        await turn()
        #expect(shown(chat) == ["Weekend trip", "Talk about this list", "Everyone on it can read along. Type @ to ask Claude.",
                                "What’s left to do?", "Split this between Ben and me", "What did we forget?", "[]"])
        let question = try #require(chat.empty.arrangedSubviews.compactMap { $0 as? ChatPill }.first)
        question.performClick(nil)
        // Written, not sent: everyone on the list would read it.
        #expect(model.chatDraft(list) == "@Claude What’s left to do?")
        #expect(try model.store.messages(inList: list).isEmpty)
    }

    /// One agent of yours by its name; several to choose from, or none yet: "Add an Agent".
    @Test func withoutAnAgentItOffersYours() async throws {
        try await model.store.write { [list] db in try db.execute(sql: "DELETE FROM list_memberships WHERE list_id = ? AND user_id = 'claude'", arguments: [list]) }
        let one = AgentOffer.add(id: "claude", name: "Claude"), two = AgentOffer.add(id: "robin", name: "Robin")
        for (offers, button) in [([one], "Add Claude"), ([one, two], "Add an Agent"), ([.new], "Add an Agent"), ([], nil)] as [([AgentOffer], String?)] {
            let fresh = ListChatView(model: model)
            fresh.agentOffers = { _ in offers }
            fresh.isLookedAt = { false }
            fresh.draw(try #require(try model.store.chatPane(list: list)))
            #expect(fresh.empty.arrangedSubviews.compactMap { $0 as? ChatPill }.allSatisfy { $0.image?.size == NSSize(width: 16, height: 16) })
            #expect(shown(fresh) == ["Weekend trip", "Talk about this list", "Everyone on it can read along."] + (button.map { [$0] } ?? []) + ["[]"])
        }
    }

    /// A link is drawn in the theme's colour, not the system's blue, where it is.
    @Test func linksAreDrawnInTheirColour() throws {
        let view = CommentView(model: model)
        view.text.attributedStringValue = CommentView.text("See https://example.com now", palette: model.palette)
        let cell = try #require(view.text.cell as? CommentTextCell)
        #expect(cell.drawn.attribute(.link, at: 6, effectiveRange: nil) == nil)
        #expect(cell.drawn.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor == model.palette.link)
        #expect(cell.attributedStringValue.attribute(.link, at: 6, effectiveRange: nil) != nil)
    }

    // MARK: Writing

    @Test func whatIsHalfWrittenStaysWithItsList() async throws {
        model.chatOpen = true
        await turn()
        chat.write("Who drives")
        model.selection = .list(home)
        await turn()
        model.selection = .list(list)
        model.chatOpen = true
        await turn()
        #expect(chat.field.stringValue == "Who drives")
    }

    @Test func returnSendsAndTheBoxIsEmptyAtOnce() async throws {
        model.chatOpen = true
        await turn()
        chat.write("Who drives?")
        #expect(chat.control(chat.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(chat.field.stringValue.isEmpty && chat.send.isHidden)
        #expect(try await until { try self.model.store.messages(inList: self.list).map(\.text) == ["Who drives?"] })
        await turn()
        #expect(shown(chat).prefix(3) == ["Weekend trip", "Who drives?", "You"])
    }

    /// Typed as a person does: into the box's editor, so its delegate hears of it.
    func type(_ text: String) throws {
        // (Again while it's being written in would select it all.)
        if chat.field.currentEditor() == nil { controller.window?.makeFirstResponder(chat.field) }
        try #require(chat.field.currentEditor() as? NSTextView).insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// "@" and a word finds to-dos after the people; the picked one shows as its title and is sent as a link.
    @Test func aToDoIsPickedWithAt() async throws {
        let wood = try await model.engine.createTask(listID: list, title: "Buy firewood").id
        model.chatOpen = true
        await turn()
        try type("Take care of @fire")
        #expect(chat.mentionList.names.map(\.words) == ["Buy firewood"])
        #expect(chat.control(chat.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(chat.field.stringValue == "Take care of Buy firewood " && chat.mentionList.isHidden)
        try type("please")
        #expect(chat.field.stringValue == "Take care of Buy firewood please")
        #expect(model.chatDraft(list) == "Take care of [Buy firewood](wx://task/\(wood)) please")
        let storage = try #require((chat.field.currentEditor() as? NSTextView)?.textStorage)
        #expect(storage.attribute(.foregroundColor, at: 14, effectiveRange: nil) as? NSColor == model.palette.link)
        #expect(storage.attribute(.foregroundColor, at: 27, effectiveRange: nil) as? NSColor == model.palette.fgPrimary)
        // Kept as it was while elsewhere.
        model.selection = .list(home)
        await turn()
        model.selection = .list(list)
        model.chatOpen = true
        await turn()
        #expect(chat.field.stringValue == "Take care of Buy firewood please")
        chat.sendMessage()
        #expect(try await until { try self.model.store.messages(inList: self.list).map(\.text) == ["Take care of [Buy firewood](wx://task/\(wood)) please"] })
        await turn()
        #expect(shown(chat).prefix(2) == ["Weekend trip", "Take care of Buy firewood please"])
    }

    @Test func aPastedToDoLinkIsItsTitle() async throws {
        let tent = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        model.chatOpen = true
        await turn()
        try type("Who does wx://task/\(tent)")
        #expect(chat.field.stringValue == "Who does Pack the tent")
        try type("?")
        #expect(model.chatDraft(list) == "Who does [Pack the tent](wx://task/\(tent))?")
        // Sent bare from somewhere else, it shows as its title too.
        try says("ben", "wx://task/\(tent) is done", ago: 1)
        model.storeChanged()
        await turn()
        #expect(shown(chat).prefix(2) == ["Weekend trip", "Pack the tent is done"])
    }

    @Test func commentsTakeToDosToo() async throws {
        let wood = try await model.engine.createTask(listID: list, title: "Buy firewood").id
        let tent = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        model.selectedTaskIDs = [tent]
        await turn()
        let field = detail.commentField
        controller.window?.makeFirstResponder(field)
        try #require(field.currentEditor() as? NSTextView).insertText("After @fire", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(detail.mentionList.names.map(\.words) == ["Buy firewood"])
        detail.pickMention(try #require(detail.mentionList.chosenName))
        #expect(field.stringValue == "After Buy firewood ")
        detail.addComment()
        #expect(field.stringValue.isEmpty)
        #expect(try await until { try self.model.store.comments(forTask: tent).map(\.text) == ["After [Buy firewood](wx://task/\(wood))"] })
    }

    @Test func whatTheServerRefusesGoesBackInTheBox() async throws {
        model.chatOpen = true
        await turn()
        chat.write("and bring snacks")
        model.putBack("Who drives?", in: list)
        await turn()
        #expect(chat.field.stringValue == "Who drives?\nand bring snacks")
    }

    @Test func escapeClosesIt() async throws {
        model.chatOpen = true
        await turn()
        #expect(chat.control(chat.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        await turn()
        #expect(!model.chatOpen)
    }

    // MARK: Beside the people, and from the add field

    @Test func whatsNewShowsBesideThePeopleUntilItsRead() async throws {
        #expect(tasks.glancePill.isHidden)
        try says("ben", "I have the **keys**\nand a map", ago: 1)
        model.storeChanged()
        await turn()
        let pill = tasks.glancePill
        #expect(!pill.isHidden && pill.glance?.words == "I have the keys and a map" && pill.badge.stringValue == "1")
        let open = pill.width.constant
        #expect((pill.label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode == .byTruncatingTail)
        tasks.drawGlance(now: Date().addingTimeInterval(9))
        #expect(pill.glance?.words == nil && pill.width.constant < open && pill.width.constant == 60)
        tasks.glancePointed = true
        tasks.drawGlance(now: Date().addingTimeInterval(9))
        #expect(pill.width.constant == open)
        // No room beside a long name: it stays small.
        pill.draw(pill.glance, listID: list, room: 100, palette: model.palette, animated: false)
        #expect(pill.width.constant == 60)
        pill.onClick?()
        await turn()
        #expect(model.openChat == list && pill.isHidden)
        chat.isLookedAt = { true }
        model.storeChanged()
        #expect(try await until { try self.model.store.unreadMessages(inList: self.list).isEmpty })
        model.chatOpen = false
        await turn()
        #expect(pill.isHidden)
    }

    @Test func aMessageThatWasThereAlreadyDoesntOpen() async throws {
        model.selection = .list(home)
        await turn()
        try says("ben", "Hello", ago: 1)
        model.selection = .list(list)
        await turn()
        #expect(!tasks.glancePill.isHidden && tasks.glancePill.glance?.words == nil && tasks.glancePill.glance?.unread == 1)
    }

    func typeInAddField(_ text: String) throws {
        let field = tasks.addField
        if field.currentEditor() == nil { controller.window?.makeFirstResponder(field) }
        try #require(field.currentEditor() as? NSTextView).insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func aNameFirstInTheAddFieldWritesToTheChat() async throws {
        let mic = tasks.micButton.frame
        #expect(mic.width == tasks.micButton.intrinsicContentSize.width)
        try typeInAddField("@Cl")
        #expect(tasks.nameList.names.map(\.name) == ["Claude"] && !tasks.writesMessage)
        #expect(tasks.control(tasks.addField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(tasks.addField.stringValue == "@Claude " && tasks.writesMessage && !tasks.sendButton.isHidden && tasks.micButton.isHidden)
        try typeInAddField("what is left tomorrow?")
        #expect(tasks.addChips.isEmpty && tasks.addMenu.isEmpty && tasks.nameList.isHidden)
        tasks.addTask()
        #expect(tasks.addField.stringValue.isEmpty && !tasks.writesMessage && !tasks.micButton.isHidden)
        #expect(try await until { try self.model.store.messages(inList: self.list).map(\.text) == ["@Claude what is left tomorrow?"] })
        #expect(try model.store.tasks(inList: list).isEmpty)
        await turn()
        #expect(tasks.micButton.frame == mic)
        // You stay in the list, and see that it waits for Claude.
        #expect(!model.chatOpen && tasks.glancePill.glance?.words == "Waiting for Claude…" && tasks.glancePill.glance?.unread == 0)
    }

    @Test func aMessageCanBeAToDoAfterAll() async throws {
        try typeInAddField("@Ben buy firewood")
        #expect(tasks.writesMessage)
        tasks.writeToDo(nil)
        #expect(!tasks.writesMessage && tasks.addField.stringValue == "@Ben buy firewood")
        tasks.addTask()
        #expect(try await until { try self.model.store.tasks(inList: self.list).map(\.title) == ["buy firewood"] })
        #expect(try model.store.tasks(inList: list).first?.assigneeID == "ben" && model.store.messages(inList: list).isEmpty)
    }

    @Test func chatInTheMenuWritesAMessageAndEscGoesBack() async throws {
        let entries = tasks.plusMenu().items
        #expect(entries.first?.title == "Chat" && entries.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil })
        tasks.writeToChat(nil)
        #expect(tasks.writesMessage && tasks.addField.placeholderAttributedString?.string == "Message Weekend trip…")
        #expect(tasks.addIcon.contentTintColor == model.palette.link)
        try typeInAddField("Who drives?")
        #expect(tasks.control(tasks.addField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(!tasks.writesMessage && tasks.addField.stringValue == "Who drives?")
        tasks.writeToChat(nil)
        tasks.addTask()
        #expect(try await until { try self.model.store.messages(inList: self.list).map(\.text) == ["Who drives?"] })
        await turn()
        #expect(tasks.glancePill.glance?.words == "Who drives?")
        // Alone on a list, the chat itself opens: there you can add someone.
        model.selection = .list(home)
        await turn()
        tasks.writeToChat(nil)
        #expect(model.openChat == home && !tasks.writesMessage)
    }

    @Test func someoneWhoCanOnlyViewWritesNoMessages() async throws {
        try await model.store.write { [list] db in
            try db.execute(sql: "UPDATE list_memberships SET role = 'viewer' WHERE list_id = ? AND user_id = 'ann'", arguments: [list])
        }
        tasks.addField.stringValue = "@Claude hi"
        #expect(tasks.messageList == nil && !tasks.writesMessage)
    }

    // MARK: Reading

    @Test func itOpensAtTheFirstUnreadAndIsReadOnceLookedAt() async throws {
        for i in 0..<60 { try says("ann", "Mine \(i)", ago: 8000 - Double(i)) }
        let first = try says("ben", "New one", ago: 500)
        for i in 0..<60 { try says("ben", "More \(i)", ago: 400 - Double(i)) }
        model.chatOpen = true
        await turn()
        #expect(try model.store.unreadMessages(inList: list).first?.id == first)
        let row = try #require(chat.content.arrangedSubviews.first { ($0 as? CommentView)?.text.stringValue == "New one" })
        let top = row.convert(row.bounds, to: chat.scroll.contentView).minY - chat.scroll.contentView.bounds.minY
        #expect(abs(top - ListChatView.headerBelow) < 1, "\(top)")
        // One more while reading further up: nothing moves.
        let at = chat.scroll.contentView.bounds.minY
        try says("ben", "Last", ago: 1)
        model.storeChanged()
        await turn()
        #expect(chat.scroll.contentView.bounds.minY == at)
        chat.isLookedAt = { true }
        model.storeChanged()
        #expect(try await until { try self.model.store.unreadMessages(inList: self.list).isEmpty })
    }
}
