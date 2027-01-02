import AppKit
import IOSurface
import Testing
@testable import WxCore
@testable import Wxnderlist

/// A list's chat over its list: opened from the other people's faces, written in, read, and always what the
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
        model.chatHeight = nil
        controller = MainWindowController(model: model)
        controller.window?.setContentSize(NSSize(width: 1200, height: 800))
        model.selection = .list(list)
        await turn()
    }

    isolated deinit {
        model.stopListening()
        for (key, was) in defaults { UserDefaults.standard.set(was, forKey: key) }
    }

    var detail: TaskDetailViewController { controller.pages.activeDetail }
    var floating: FloatingChatView { tasks.floating }
    var chat: ListChatView { floating.chat }
    var showsChat: Bool { !floating.isHidden && !chat.isHidden && floating.open.value == 1 }
    /// The button or the chat as it's drawn, in the list's own coordinates from the top left.
    var card: NSRect { floating.shape.frame }
    var menuEdge: CGFloat { floating.convert(tasks.menuButton.bounds, from: tasks.menuButton).minX - 10 }
    func press(_ button: NSButton) { button.performClick(nil) }
    var tasks: TaskListViewController { controller.pages.tasks }

    /// Changes post on the main queue's next turns.
    func turn() async {
        for _ in 0..<4 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        chat.isLookedAt = looks
    }
    /// Whether the chat is in front of someone.
    var looks: () -> Bool = { false }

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
        var out = [chat.pane?.title ?? ""]
        for v in chat.scroll.isHidden ? [] : chat.content.arrangedSubviews {
            if let c = v as? ChatMessageView {
                out += [c.text.stringValue, c.accessibilityLabel() ?? "", c.who?.stringValue ?? ""]
            } else if let s = v as? ChatStatusView {
                out.append(s.isWorking ? "…" : s.line.stringValue)
                if s.detail.superview != nil { out.append(s.detail.stringValue) }
                if let start = s.start { out.append(start.title) }
            }
            if let b = v as? ChatBubbleView {
                let c = b.corners
                out.append("\(b.isMine ? "me" : b.avatar.isHidden ? "" : b.avatar.userID ?? "?") \(b.bubble.frame.width) \([c.nearTop, c.nearBottom, c.farTop, c.farBottom].map { Int($0) })")
            }
        }
        for v in chat.empty.isHidden ? [] : chat.empty.arrangedSubviews {
            if let words = (v as? NSTextField)?.stringValue ?? (v as? NSButton)?.accessibilityLabel() { out.append(words) }
        }
        if !chat.well.isHidden { out.append("[\(chat.field.stringValue)]") }
        return out
    }

    // MARK: Opening and closing

    /// The chat comes over the list: nothing of the list or of the open to-do beside it moves.
    @Test func theFacesOpenIt() async throws {
        var ids: [String] = []
        for i in 0..<40 { ids.append(try await model.engine.createTask(listID: list, title: "To-do \(i)").id) }
        model.selectedTaskIDs = [ids[3]]
        await turn()
        #expect(floating.button.label == "Chat with Ben Okafor and Claude (Ann)")
        #expect(!floating.button.isHidden && chat.isHidden && model.showsDetail)
        let clip = try #require(tasks.table.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 120))
        tasks.addField.stringValue = "half a to-do"
        await turn()
        func looks() -> [NSRect] { [tasks.view.frame, tasks.table.frame, clip.bounds, tasks.addWell.frame, tasks.titleLabel.frame, tasks.menuButton.frame, detail.view.frame] }
        let before = looks()
        floating.button.clicked()
        await turn()
        #expect(model.openChat == list && showsChat && floating.button.isHidden)
        #expect(looks() == before && model.selectedTaskIDs == [ids[3]] && detail.titleField.stringValue == "To-do 3" && tasks.addField.stringValue == "half a to-do")
        press(floating.close)
        await turn()
        #expect(!model.chatOpen && !showsChat && !floating.button.isHidden && model.selectedTaskIDs == [ids[3]])
        #expect(looks() == before)
    }

    /// One capsule beside the ⋯: the other people's faces, then a bubble, or how many messages you haven't read.
    @Test func theButtonIsAsWideAsItsFaces() async throws {
        for (others, shown, more) in [(["ben"], 1, false), (["ben", "claude"], 2, false), (["ben", "claude", "mia", "cleo"], 3, true)] {
            try await model.store.write { [list] db in
                try db.execute(sql: "DELETE FROM list_memberships WHERE list_id = ? AND user_id != 'ann'", arguments: [list])
                for id in others {
                    if try UserRecord.fetchOne(db, key: id) == nil { try UserRecord(id: id, revision: 1, name: id.capitalized, email: "\(id)@example.com").insert(db) }
                    try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: id, listID: list, role: "editor", canInvite: false,
                                         status: "accepted", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)
                }
            }
            model.storeChanged()
            await turn()
            #expect(card.height == 32 && card.maxX == menuEdge && floating.button.frame == card)
            let least = FloatingChat.buttonWidth(faces: shown, count: nil, FloatingChat.mac)
            #expect(more ? card.width > least : card.width == least)
            let faces = floating.facesShown
            #expect(faces.map(\.frame.minX) == (0..<shown).map { 6 + 16 * CGFloat($0) } && faces.allSatisfy { $0.frame.size == NSSize(width: 20, height: 20) && $0.frame.minY == 6 })
            #expect(!faces.contains { $0.id == "ann" })
            #expect(tasks.titleLabel.frame.maxX <= tasks.view.convert(NSPoint(x: card.minX, y: 0), from: floating).x - 12)
        }
        // Nobody else: Share, as ever.
        try await model.store.write { [list] db in try db.execute(sql: "DELETE FROM list_memberships WHERE list_id = ? AND user_id != 'ann'", arguments: [list]) }
        model.storeChanged()
        await turn()
        #expect(floating.button.isHidden && floating.alphaValue == 0 && !tasks.shareButton.isHidden)
        let share = tasks.shareButton
        #expect(share.frame.height == 32 && share.frame.width == 8 + share.image!.size.width + 6 + ceil(share.attributedTitle.size().width) + 14, "\(share.frame)")
    }

    /// The card's top right corner is where the button's was. It's as tall as its messages, at least 440 and up to 600, or the window.
    @Test func theCardGrowsFromTheButton() async throws {
        let window = try #require(controller.window), button = card
        model.chatOpen = true
        await turn()
        #expect(card.minY == button.minY && card.maxX == button.maxX && card.width == 376 && card.height < 200, "\(card)")
        #expect(floating.facesShown.map(\.frame) == [NSRect(x: 12, y: 12, width: 24, height: 24), NSRect(x: 33, y: 12, width: 24, height: 24)])
        #expect(floating.close.frame == NSRect(x: 376 - 38, y: 10, width: 28, height: 28) && floating.more.frame.maxX == floating.close.frame.minX - 8)
        // Round, as When and Who with nothing set.
        #expect([floating.more, floating.close].allSatisfy { $0.glass == model.palette.floating.surface(\.fillOver) && $0.isCircle })
        #expect(floating.handle.isHidden, "an empty chat is as tall as what it says")
        #expect([floating.more, floating.close].allSatisfy { $0.image?.size == NSSize(width: 20, height: 20) })
        #expect(floating.shape.layer?.cornerRadius == 22 && chat.well.frame.minX == 12 && chat.well.frame.maxX == 364 && chat.well.radius == 10)
        for i in 0..<5 { try says("ben", "Message \(i)", ago: 300 - Double(i) * 200 / 5) }
        model.storeChanged()
        await turn()
        #expect(card.height == 440)
        // A few start right under the header, however tall it is; the room is over the box.
        let first = try #require(chat.bubbles.first)
        func gap() -> Double { chat.bounds.maxY - 48 - chat.convert(first.bounds, from: first).maxY }
        #expect(gap() == 8, "\(gap())")
        for height in [500.0, 700, 400] {
            model.chatHeight = height
            await turn()
            #expect(card.height == height && gap() == 8, "\(height): \(gap())")
        }
        model.chatHeight = nil
        await turn()
        // One more goes under them.
        let before = try #require(chat.bubbles.last), was = chat.convert(before.bounds, from: before)
        try says("ben", "One more", ago: 95)
        model.storeChanged()
        await turn()
        let newest = try #require(chat.bubbles.last)
        func place(_ view: NSView) -> NSRect { chat.convert(view.bounds, from: view) }
        #expect(newest !== before && place(before).maxY == was.maxY && place(newest).maxY <= place(before).minY, "\(place(newest)) under \(place(before)), \(was)")
        for i in 0..<30 { try says("ben", "Another \(i)", ago: 90 - Double(i)) }
        model.storeChanged()
        await turn()
        #expect(card.height == 600 && card.minY == button.minY)
        // The messages go under all of the header, and its edge a little further.
        let header = chat.edges.convert(chat.edges.header, to: chat)
        #expect(header == NSRect(x: 0, y: chat.edges.isFlipped ? 0 : 516, width: 376, height: 84), "\(header)")
        window.setContentSize(NSSize(width: 1200, height: 420))
        await turn()
        #expect(card.maxY <= floating.bounds.maxY - 12 && card.height < 600, "\(card) in \(floating.bounds)")
        // No room beside the name: under it, as wide as the rows.
        window.setContentSize(NSSize(width: 1200, height: 800))
        model.toggleBeside(.list(home))
        await turn()
        model.chatOpen = true
        await turn()
        if floating.bounds.width < 600 {
            let rows = tasks.addWell.frame
            #expect(card.minY > button.maxY)
            #expect(card.width == min(376, rows.width) && card.maxX == rows.maxX, "\(card) in \(rows)")
        }
    }

    /// A few messages start under the header, also in a chat made when a height was kept from before, taller than they are.
    @Test func aFewStartAtTheTopAtAKeptHeight() async throws {
        defer { model.chatHeight = nil }
        for (i, text) in ["Hi!", "Hello", "Who has the key?", "I do."].enumerated() { try says(i % 2 == 0 ? "ben" : "ann", text, ago: 90 - Double(i) * 10) }
        model.chatHeight = 540
        model.chatOpen = true
        await turn()
        let fresh = FloatingChatView(model: model)
        fresh.frame = floating.frame
        fresh.place = floating.place
        fresh.draw(floating.shown, animated: false)
        fresh.layoutSubtreeIfNeeded()
        for view in [floating, fresh] {
            let chat = view.chat, first = try #require(chat.bubbles.first), last = try #require(chat.bubbles.last)
            #expect(view.shape.frame.height == 540)
            let top = chat.convert(first.bounds, from: first), end = chat.convert(last.bounds, from: last), box = chat.convert(chat.well.bounds, from: chat.well)
            let down = chat.isFlipped ? top.minY : chat.bounds.height - top.maxY, room = chat.isFlipped ? box.minY - end.maxY : end.minY - box.maxY
            #expect(abs(down - ListChatView.floatingTop - ListChatView.firstBelow) < 1 && room > 100, "\(top), \(end), \(box)")
        }
    }

    /// Words under the header are blurred, more the further up, and clear where the messages rest. The same above the box.
    @Test func wordsBlurUnderTheEdges() async throws {
        for i in 0..<30 { try says("ben", "lllllllllllllllllllllllllllllll \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let window = controller.window
        chat.scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        chat.scroll.reflectScrolledClipView(chat.scroll.contentView)
        chat.layoutSubtreeIfNeeded()
        let all = try #require(window?.contentView)
        /// The sharpest step from one pixel to the next in these points from the card's top, over every scroll position of a row.
        var sharp: [Range<Int>: Double] = [:]
        let parts = [0..<12, 20..<32, 44..<52, 70..<100]
        for step in stride(from: 300.0, to: 340, by: 4) {
            chat.scroll.contentView.scroll(to: NSPoint(x: 0, y: step))
            let rep = try #require(LayerPicture.of(all)), scale = rep.pixelsHigh / Int(all.bounds.height)
            let at = all.convert(chat.bounds, from: chat), left = Int(at.minX) * scale, top = Int(all.isFlipped ? at.minY : all.bounds.height - at.maxY) * scale
            for part in parts {
                for y in stride(from: part.lowerBound * scale, to: part.upperBound * scale, by: 2) {
                    var last: Double?
                    for x in 70 * scale..<150 * scale {
                        let now = Double(rep.colorAt(x: left + x, y: top + y)?.usingColorSpace(.sRGB)?.greenComponent ?? 0)
                        if let last { sharp[part] = max(sharp[part] ?? 0, abs(now - last)) }
                        last = now
                    }
                }
            }
        }
        let steps = parts.map { sharp[$0] ?? 0 }
        #expect(max(steps[0], steps[1]) < steps[2] && steps[2] < steps[3], "\(steps)")
        #expect(steps[0] < 0.02 && steps[1] < 0.02 && steps[3] > 0.3, "\(steps)")
    }

    /// The faces are cut out of one another, with nothing painted around them: what's behind shows between them.
    @Test func theFacesAreCutNotRimmed() async throws {
        func cuts() -> [Bool] { floating.facesShown.map { floating.faces[$0.id]!.isCut } }
        #expect(cuts() == [true, false])
        model.chatOpen = true
        await turn()
        #expect(cuts() == [true, false])
        let second = floating.facesShown[1].frame
        let rep = try #require(LayerPicture.of(floating.shape))
        // In the gap left of the face over it (a hexagon, narrower than its box) there's nothing at all; before it, the picture.
        func alpha(_ x: Double) -> Double { Double(rep.colorAt(x: Int(x * 2), y: Int(second.midY * 2))?.alphaComponent ?? -1) }
        #expect(alpha(second.minX + 1) < 0.2 && alpha(second.minX - 4) > 0.9, "\(alpha(second.minX + 1)) \(alpha(second.minX - 4))")
        // And nothing outside the pictures.
        #expect(alpha(floating.facesShown[0].frame.minX - 1) < 0.1)
    }

    /// Dragged under its box, the chat is as tall as you want it, in every list and a fresh view too. A double-click: as its messages.
    @Test func itsAsTallAsYouDragIt() async throws {
        let window = try #require(controller.window)
        for i in 0..<30 { try says("ben", "Message \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let handle = floating.handle, top = card.minY
        #expect(!handle.isHidden && handle.frame == NSRect(x: card.minX, y: card.maxY - 12, width: 376, height: 16))
        func mouse(_ type: NSEvent.EventType, _ y: Double, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 400, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        // The strip is its own; the box over it keeps its clicks.
        let middle = NSPoint(x: card.midX, y: card.maxY - 6)
        #expect(floating.hitTest(floating.convert(middle, to: floating.superview)) === handle)
        #expect(floating.hitTest(floating.convert(NSPoint(x: card.midX, y: card.maxY - 14), to: floating.superview)) !== handle)
        chat.showLatest()
        // It follows the pointer at once, and the newest message stays at the end.
        handle.mouseDown(with: try mouse(.leftMouseDown, 300))
        for (moved, height) in [(-50.0, 650.0), (-90, 690), (200, 400), (580, 240)] {
            handle.mouseDragged(with: try mouse(.leftMouseDragged, 300 + moved))
            #expect(card.height == height && card.minY == top, "\(moved): \(card)")
            floating.layoutSubtreeIfNeeded()
            #expect(chat.isAtEnd, "\(moved)")
        }
        handle.mouseDragged(with: try mouse(.leftMouseDragged, 400))
        handle.mouseUp(with: try mouse(.leftMouseUp, 400))
        #expect(card.height == 500 && model.chatHeight == 500)
        // A hand on the two buttons, not on the strip under the box.
        func center(_ view: NSView) -> NSPoint { floating.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: view) }
        #expect(floating.hasHand(at: center(floating.close)) && floating.hasHand(at: center(floating.more)) && !floating.hasHand(at: center(handle)))
        // A view made now draws the same.
        let fresh = FloatingChatView(model: model)
        fresh.frame = floating.frame
        fresh.place = floating.place
        fresh.draw(floating.shown, animated: false)
        fresh.layoutSubtreeIfNeeded()
        #expect(fresh.shape.frame == card)
        // A smaller window has less room for it; what's kept is kept.
        let size = window.contentLayoutRect.size
        window.setContentSize(NSSize(width: 1200, height: 420))
        await turn()
        #expect(card.height < 500 && model.chatHeight == 500)
        window.setContentSize(size)
        await turn()
        #expect(card.height == 500)
        #expect(handle.accessibilityLabel() == "Chat height" && handle.accessibilityValue() as? Int == 500)
        #expect(handle.accessibilityPerformIncrement() && card.height == 540 && handle.accessibilityPerformDecrement() && card.height == 500)
        handle.mouseDown(with: try mouse(.leftMouseDown, 300, clicks: 2))
        await turn()
        #expect(card.height == 600 && model.chatHeight == nil)
    }

    /// It can be turned round on its way: the same faces all along, and nothing of the list moves.
    @Test func itCanBeCaughtMidway() async throws {
        for i in 0..<5 { try says("ann", "Message \(i)", ago: 300 - Double(i)) }
        model.storeChanged()
        await turn()
        Motion.watched = true
        defer { Motion.watched = false }
        try #require(!Motion.reduced)
        let button = card, rows = tasks.table.frame, faces = floating.facesShown.map(\.id)
        model.chatOpen = true
        await turn()
        var last = card
        #expect(last.width < 376)
        // The chat itself is in its place all along, and only uncovered. (Moved, every message was drawn again in every frame.)
        let place = chat.convert(chat.bounds, to: nil)
        #expect(floating.stage.layer?.contentsAreFlipped() == true, "what's uncovered counts from the top")
        for _ in 0..<8 {
            floating.move(1 / 60)
            #expect(abs(card.maxX - button.maxX) < 0.01 && card.minY == button.minY && card.width > last.width && card.height >= last.height)
            #expect(floating.facesShown.map(\.id) == faces)
            #expect(chat.convert(chat.bounds, to: nil) == place && floating.stage.layer?.mask === floating.uncovered)
            #expect(floating.uncovered.frame.offsetBy(dx: floating.stage.frame.minX, dy: floating.stage.frame.minY) == card)
            last = card
        }
        #expect(floating.open.value > 0.1 && floating.open.value < 1)
        model.chatOpen = false
        await turn()
        #expect(abs(card.width - last.width) < 1, "it jumped")
        #expect(!floating.close.hasHand && !floating.button.hasHand, "no hand while it closes")
        for _ in 0..<90 { floating.move(1 / 60) }
        #expect(card == button && chat.isHidden && tasks.table.frame == rows && !floating.button.isHidden && floating.button.hasHand)
    }

    /// Pointed at, the button has the chat ready: nothing shows, and nothing is read.
    @Test func itsReadyBeforeTheClick() async throws {
        try says("ben", "Who has the key?", ago: 50)
        model.storeChanged()
        await turn()
        let button = card
        floating.button.onPoint?(true)
        #expect(!chat.isHidden && chat.alphaValue == 0 && chat.bubbles.count == 1 && card == button && !floating.button.isHidden)
        let middle = floating.convert(NSPoint(x: button.midX, y: button.midY), to: floating.superview)
        #expect(floating.hitTest(middle) === floating.button)
        await turn()
        #expect(try model.store.unreadMessages(inList: list).count == 1)
        model.chatOpen = true
        await turn()
        #expect(chat.alphaValue == 1 && chat.bubbles.count == 1)
    }

    @Test func aToDoStaysOpenBesideItAndAnotherListClosesIt() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        await turn()
        model.chatOpen = true
        await turn()
        #expect(!model.showsDetail)
        model.selectedTaskIDs = [pack]
        await turn()
        #expect(model.chatOpen && showsChat && model.showsDetail && detail.titleField.stringValue == "Pack the tent")
        model.selection = .list(home)
        await turn()
        #expect(!model.chatOpen && !showsChat)
        // Back, to the list, its chat and its to-do.
        model.goBack()
        await turn()
        #expect(model.selection == .list(list) && model.openChat == list && showsChat && model.selectedTaskIDs == [pack])
    }

    /// Esc closes the chat first, then the to-do.
    @Test func escapeClosesOneAfterTheOther() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        model.selectedTaskIDs = [pack]
        model.chatOpen = true
        await turn()
        let window = try #require(controller.window)
        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.makeFirstResponder(tasks.table)
        // Wherever the keys go, but not from its own box (that has its own Esc).
        #expect(floating.takes(esc))
        await turn()
        #expect(!model.chatOpen && model.selectedTaskIDs == [pack] && !floating.takes(esc))
        tasks.table.keyDown(with: esc)
        #expect(model.selectedTaskIDs.isEmpty)
    }

    /// A click beside it closes it and does nothing else on empty space; on a row it also opens that to-do.
    @Test func aClickBesideItClosesIt() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        let wood = try await model.engine.createTask(listID: list, title: "Buy firewood").id
        model.selectedTaskIDs = [pack]
        model.chatOpen = true
        await turn()
        let window = try #require(controller.window)
        func click(_ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: floating.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 7, clickCount: 1, pressure: 1))
        }
        // On it: it stays, and the list under it hears nothing.
        #expect(!floating.takes(try click(NSPoint(x: card.midX, y: card.midY))) && model.chatOpen)
        let under = try #require(floating.hitTest(floating.superview!.convert(NSPoint(x: card.midX, y: card.minY + 24), from: floating)))
        #expect(under.isDescendant(of: floating))
        #expect(floating.hitTest(floating.superview!.convert(NSPoint(x: card.minX - 20, y: card.midY), from: floating)) == nil)
        // Beside it: the click goes on to what's there.
        #expect(!floating.takes(try click(NSPoint(x: 4, y: floating.bounds.maxY - 4))))
        await turn()
        #expect(!model.chatOpen && model.selectedTaskIDs == [pack])
        model.chatOpen = true
        await turn()
        tasks.table.click(row: -1)
        await turn()
        #expect(!model.chatOpen && model.selectedTaskIDs == [pack])
        tasks.table.click(row: -1)
        #expect(model.selectedTaskIDs.isEmpty)
        func row(_ id: String) throws -> Int { try #require(tasks.rows.firstIndex { if case .task(let t) = $0 { t.id == id } else { false } }) }
        for id in [wood, wood] {
            model.chatOpen = true
            await turn()
            tasks.table.click(row: try row(id))
            await turn()
            #expect(!model.chatOpen && model.selectedTaskIDs == [id])
        }
        // From a list beside it.
        model.toggleBeside(.list(home))
        await turn()
        let beside = try #require(model.beside.first)
        beside.chatOpen = true
        await turn()
        tasks.table.click(row: -1)
        await turn()
        #expect(!beside.chatOpen)
    }

    /// A window of its own (a double-click on the people, or the list's menu): the same chat, for as long as the list has one.
    @Test func itHasAWindowOfItsOwn() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        try says("claude", "I added [Pack the tent](wx://task/\(pack)).")
        let own = ChatWindowController(model: AppModel(windowOf: model), listID: list), ownChat = own.chat
        defer { own.close(); Task { await own.model.stop() } }
        var opened: [String] = []
        own.openTask = { opened.append($0.id) }
        await turn()
        #expect(own.window?.title == "Weekend trip" && own.floating.name.stringValue == "Weekend trip" && own.floating.open.value == 1 && !ownChat.isHidden)
        #expect(!model.chatOpen && model.pages.count == 1)
        // A linked to-do opens in the lists' window: the chat stays.
        let row = try #require(ownChat.bubbles.first as? ChatMessageView)
        #expect(row.text.onLink?(try #require(URL(string: "wx://task/\(pack)"))) == true)
        #expect(opened == [pack] && own.model.openChat == list)
        // So does Esc in its box.
        ownChat.onClose?()
        await turn()
        #expect(own.model.openChat == list && !ownChat.isHidden)
        // What comes in shows there; one not in front of you isn't read.
        try says("ben", "I can get the car", ago: 1)
        await turn()
        #expect(ownChat.bubbles.count == 2 && !own.isLookedAt)
        #expect(try model.store.chatPane(list: list)?.firstUnread != nil)
        // No chats any more: it has nothing to show.
        try model.store.setMeta(Store.listChatKey, "off")
        model.storeChanged()
        own.model.storeChanged()
        await turn()
        #expect(own.model.openChat == nil)
    }

    /// Dragged by its header, the card is with the pointer; let go near its place it springs back, further out it's a window.
    @Test func itsPulledOutByItsHeader() async throws {
        let window = try #require(controller.window)
        for i in 0..<30 { try says("ben", "Message \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let at = card, grip = floating.grip
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 600 + x, y: 700 - y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func under(_ x: Double, _ y: Double) -> NSView? { floating.hitTest(floating.convert(NSPoint(x: card.minX + x, y: card.minY + y), to: floating.superview)) }
        #expect(under(200, 20) === grip && under(20, 20) === grip && under(200, 60) !== grip)
        #expect(under(376 - 24, 24) === floating.close && under(376 - 60, 24) === floating.more)
        var pulled: [(NSRect, NSPoint)] = []
        floating.onPullOut = { pulled.append(($0, $1)) }
        // A click, and a hand that isn't still.
        grip.mouseDown(with: try mouse(.leftMouseDown, 0, 0))
        grip.mouseDragged(with: try mouse(.leftMouseDragged, 2, 2))
        #expect(card == at)
        // With the pointer, and back.
        grip.mouseDragged(with: try mouse(.leftMouseDragged, -20, 24))
        #expect(card == at.offsetBy(dx: -20, dy: 24) && floating.stage.frame == card && model.chatOpen)
        grip.mouseUp(with: try mouse(.leftMouseUp, -20, 24))
        for _ in 0..<120 { floating.move(1 / 60) }
        #expect(card == at && pulled.isEmpty)
        // Caught on its way back, it goes on from there. (Without a window that animates it was back at once.)
        floating.pull(x: 20, y: 0, caught: false, pointer: .zero)
        #expect(floating.grip.from() == (20, 0))
        grip.mouseDown(with: try mouse(.leftMouseDown, 0, 0))
        grip.mouseDragged(with: try mouse(.leftMouseDragged, 1, 0))
        #expect(card == at.offsetBy(dx: 21, dy: 0))
        // Out: where it is on the screen, as large as it was.
        grip.mouseDragged(with: try mouse(.leftMouseDragged, 30, 0))
        let to = try #require(pulled.first)
        #expect(pulled.count == 1 && to.0 == window.convertToScreen(floating.convert(at.offsetBy(dx: 50, dy: 0), to: nil)))
        #expect(to.1 == window.convertPoint(toScreen: NSPoint(x: 630, y: 700)))
        // Closed while it's held: its place is where it was.
        model.chatOpen = false
        await turn()
        grip.mouseDragged(with: try mouse(.leftMouseDragged, 90, 0))
        #expect(floating.pulledX.value == 0 && pulled.count == 1)
    }

    /// The card can lie in the window's title bar: a drag on it is never the window's, and the window moves as before once the
    /// pointer is off it, or it's gone.
    @Test func aDragOnItDoesntMoveTheWindow() async throws {
        let window = try #require(controller.window)
        for i in 0..<30 { try says(i % 3 == 0 ? "ann" : "ben", "Message \(i)", ago: 300 - Double(i)) }
        let tent = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        var at = NSPoint.zero
        floating.pointer = { at }
        func on(_ x: Double, _ y: Double) -> NSPoint { floating.convert(NSPoint(x: card.minX + x, y: card.minY + y), to: nil) }
        func enters(_ point: NSPoint) { at = point; floating.mouseEntered(with: NSEvent()) }
        for beside in [true, false] {
            // Beside the name, and under the add field's row.
            window.setContentSize(NSSize(width: beside ? 1200 : 760, height: 800))
            model.selectedTaskIDs = beside ? [] : [tent]
            model.chatOpen = true
            await turn()
            #expect(window.isMovable)
            // What lies over all of it says no, and lets clicks through.
            let still = floating.still
            #expect(floating.subviews.last === still && still.frame == card && !still.isHidden && !still.mouseDownCanMoveWindow)
            #expect(!floating.grip.mouseDownCanMoveWindow && !floating.chat.mouseDownCanMoveWindow)
            for y in [20.0, 100, card.height - 20] {
                let hit = floating.hitTest(floating.convert(NSPoint(x: card.minX + 100, y: card.minY + y), to: floating.superview))
                #expect(hit != nil && hit !== still)
            }
            enters(on(100, 20))
            #expect(!window.isMovable)
            at = on(-10, 20)
            floating.mouseExited(with: NSEvent())
            #expect(window.isMovable)
            // Closed under the pointer.
            enters(on(100, 20))
            model.chatOpen = false
            await turn()
            #expect(window.isMovable && floating.still.isHidden)
        }
        model.selectedTaskIDs = []
        window.setContentSize(NSSize(width: 1200, height: 800))
        // Another list, or the view gone.
        model.chatOpen = true
        await turn()
        enters(on(100, 20))
        model.selection = .list(home)
        await turn()
        #expect(window.isMovable)
        model.open(chat: list)
        await turn()
        enters(on(100, 20))
        #expect(!window.isMovable)
        let view = floating, above = try #require(view.superview)
        view.removeFromSuperview()
        #expect(window.isMovable)
        above.addSubview(view)
        // Pulled out.
        model.chatOpen = false
        await turn()
        model.chatOpen = true
        await turn()
        enters(on(100, 20))
        #expect(!window.isMovable)
        let frame = window.frame
        floating.onPullOut = { [model] _, _ in model.chatOpen = false }
        floating.pull(x: 40, y: 0, caught: false, pointer: .zero)
        await turn()
        #expect(window.isMovable && window.frame == frame && !model.chatOpen)
    }

    /// Its window is made once the open card rests, and dropped as it closes. Until it's pulled out, it's nobody's window.
    @Test func itsWindowIsMadeAhead() async throws {
        for i in 0..<20 { try says(i % 3 == 0 ? "ann" : "ben", "Message \(i)", ago: 300 - Double(i)) }
        var rests: [Bool] = []
        floating.onRest = { rests.append($0) }
        model.chatOpen = true
        await turn()
        #expect(rests.last == true)
        let ready = ChatWindowController(model: AppModel(windowOf: model), listID: list, from: floating)
        defer { Task { await ready.model.stop() } }
        #expect(ready.steps.count > 5)
        // (Everyone's read state, the faces, the Window menu and VoiceOver know nothing of it.)
        func unknown() -> Bool {
            model.chatWindow(list) == nil && model.openChatWindows.isEmpty && ready.window?.isExcludedFromWindowsMenu == true && ready.window?.isVisible == false && !ready.isLookedAt && !ready.chat.speaks()
                && !(NSApp.windowsMenu?.items ?? []).contains { $0.target === ready.window }
        }
        #expect(unknown())
        try says("ben", "A new one", ago: 1)
        await turn()
        ready.finish()
        #expect(unknown() && ready.steps.isEmpty)
        #expect(ready.chat.bubbles.count == 21 && ready.chat.bubbles.map(\.frame) == chat.bubbles.map(\.frame))
        // A message comes in while it waits, and the card gets another height.
        try says("ben", "And another", ago: 0.5)
        model.chatHeight = 400
        await turn()
        ready.cardRests()
        ready.finish()
        #expect(ready.chat.bubbles.count == 22 && ready.window?.frame.size == card.size && unknown())
        // At rest again, as it was: nothing to do.
        ready.cardRests()
        #expect(ready.steps.isEmpty)
        model.chatHeight = nil
        model.chatOpen = false
        await turn()
        #expect(rests.last == false)
        ready.close()
        #expect(model.chatWindow(list) == nil)
    }

    /// A window made ahead goes with the window its card is in, and as you sign out.
    @Test func itsReadyWindowGoesToo() async throws {
        // (A delegate of its own, with no account: nothing of whoever runs this is touched.)
        let app = AppDelegate()
        for signsOut in [true, false] {
            model.chatOpen = true
            await turn()
            var closed = 0
            let ready = ChatWindowController(model: AppModel(windowOf: model), listID: list, from: floating)
            let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: ready.window, queue: nil) { _ in MainActor.assumeIsolated { closed += 1 } }
            defer { NotificationCenter.default.removeObserver(observer) }
            app.watchClose(ready)
            app.readyChat = ready
            if signsOut { app.closeOtherWindows() } else { controller.window?.close() }
            await turn()
            #expect(closed == 1 && app.readyChat == nil && ready.steps.isEmpty, "signs out: \(signsOut)")
            await ready.model.stop()
        }
    }

    /// With Reduce Transparency nothing shows through: in the card and in its window.
    @Test func itsSolidWithReduceTransparency() async throws {
        defer { Motion.solidInChecks = nil }
        for i in 0..<40 { try says(i % 3 == 0 ? "ann" : "ben", "Message \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let own = ChatWindowController(model: AppModel(windowOf: model), listID: list)
        defer { own.close(); Task { await own.model.stop() } }
        func alphas(_ view: FloatingChatView) -> [CGFloat] { [view.chat.well.fill, view.more.ground].map(\.alphaComponent) }
        for view in [floating, own.floating] {
            view.chat.scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
            #expect(alphas(view).allSatisfy { $0 < 1 })
            Motion.solidInChecks = true
            view.redraw()
            view.layoutSubtreeIfNeeded()
            #expect(alphas(view) == [1, 1])
            // The header's ground is whole, and none of the blurred messages are there.
            for edge in view.chat.edges.both {
                let seen = (edge.layer?.sublayers ?? []).filter { !$0.isHidden }
                #expect(seen.count == 1 && (seen.first as? CAGradientLayer)?.colors?.last.map { ($0 as! CGColor).alpha } == 1)
            }
            Motion.solidInChecks = false
            view.redraw()
            #expect(alphas(view).allSatisfy { $0 < 1 })
        }
    }

    /// The window goes on where the card was: its place, its size, the words, the caret, the message being changed, the scroll.
    @Test func theWindowTakesOverFromTheCard() async throws {
        let window = try #require(controller.window)
        for i in 0..<40 { try says(i == 38 ? "ann" : "ben", "Message \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        chat.edit(try #require(chat.pane?.messages[38]))
        await turn()
        window.makeFirstResponder(chat.field)
        chat.field.currentEditor()?.selectedRange = NSRange(location: 3, length: 2)
        chat.scroll.contentView.scroll(to: NSPoint(x: 0, y: 130))
        chat.scroll.reflectScrolledClipView(chat.scroll.contentView)
        floating.pull(x: 30, y: 10, caught: false, pointer: .zero)
        // (Ready since the press: nobody knows of it until it takes over.)
        let own = ChatWindowController(model: AppModel(windowOf: model), listID: list, from: floating)
        defer { own.close(); Task { await own.model.stop() } }
        #expect(model.chatWindow(list) == nil && own.window?.isVisible == false)
        let frame = window.convertToScreen(floating.convert(card, to: nil)), size = card.size
        own.take(floating, card: frame)
        own.isListsWindow(true)
        #expect(model.chatWindow(list) === own)
        #expect(own.window?.frame == frame && own.floating.shape.frame == NSRect(origin: .zero, size: size))
        #expect(own.chat.scroll.contentView.bounds.minY == 130 && !own.chat.latest.isHidden)
        #expect(own.chat.field.stringValue == "Message 38" && !own.chat.editing.isHidden)
        #expect(own.chat.field.currentEditor()?.selectedRange == NSRange(location: 3, length: 2))
        func messages(_ chat: ListChatView) -> [NSRect] { chat.bubbles.map { chat.convert($0.bubble.frame, from: $0) } }
        #expect(messages(own.chat) == messages(chat))
        // It looks as the card did, and then like one opened now.
        #expect(own.floating.facesShown.map(\.frame) == floating.facesShown.map(\.frame) && own.floating.more.frame == floating.more.frame)
        #expect(own.floating.close.alphaValue == 1 && own.floating.name.alphaValue == 0)
        own.floating.letGo()
        #expect(own.floating.close.isHidden && own.floating.name.alphaValue == 1 && own.floating.more.frame.maxX == size.width - 10)
        #expect(own.floating.facesShown[0].frame.minX > 60 && own.floating.name.frame.minX >= own.floating.facesShown[1].frame.maxX)
        let fresh = FloatingChatView(model: own.model, fillsWindow: true)
        fresh.lights = own.floating.lights
        fresh.frame = own.floating.frame
        fresh.draw(own.floating.shown, animated: false)
        fresh.layoutSubtreeIfNeeded()
        #expect(fresh.facesShown.map(\.frame) == own.floating.facesShown.map(\.frame) && fresh.name.frame == own.floating.name.frame && fresh.more.frame == own.floating.more.frame)
        // The drag goes on with it, not under the menu bar. Kept once it's let go.
        model.chatWindowFrame = nil
        own.follow(from: NSPoint(x: 100, y: 100))
        own.follow(NSPoint(x: 90, y: 60), ends: false)
        #expect(own.window?.frame.origin == NSPoint(x: frame.minX - 10, y: frame.minY - 40))
        own.follow(NSPoint(x: 90, y: 60), ends: true)
        own.follow(NSPoint(x: 0, y: 0), ends: false)
        #expect(own.window?.frame.origin == NSPoint(x: frame.minX - 10, y: frame.minY - 40))
    }

    /// While the chat has a window, a click on the faces shows that. In the Dock, what's new shows beside the list's name.
    @Test func theFacesShowItsWindow() async throws {
        let own = ChatWindowController(model: AppModel(windowOf: model), listID: list)
        var forward = 0, seen = true
        own.forward = { forward += 1 }
        own.seen = { seen }
        await turn()
        floating.button.clicked()
        await turn()
        #expect(forward == 1 && !model.chatOpen && !floating.button.isHidden)
        model.open(chat: list)
        #expect(forward == 2 && !model.chatOpen)
        // It says it there.
        try says("ben", "I can get the car", ago: 1)
        await turn()
        #expect(own.chat.bubbles.count == 1 && floating.shown?.glance == nil && floating.shown?.unread == 1)
        seen = false
        own.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        #expect(floating.shown?.glance?.words == "I can get the car")
        floating.button.clicked()
        #expect(forward == 3 && !model.chatOpen)
        // Clicks beside it and Esc are the list's.
        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: own.window?.windowNumber ?? 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(!own.floating.takes(esc) && own.model.openChat == list)
        // Closed: over the list again.
        own.close()
        await turn()
        #expect(model.chatWindow(list) == nil)
        floating.button.clicked()
        await turn()
        #expect(forward == 3 && showsChat)
        await own.model.stop()
    }

    /// In its window a message is read once the window can be seen.
    @Test func itsWindowReadsWhatCanBeSeen() async throws {
        let own = ChatWindowController(model: AppModel(windowOf: model), listID: list)
        defer { own.close(); Task { await own.model.stop() } }
        var looks = false
        own.chat.isLookedAt = { looks }
        try says("ben", "I can get the car", ago: 1)
        await turn()
        #expect(try model.store.chatPane(list: list)?.firstUnread != nil)
        looks = true
        own.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        #expect(try await until { try self.model.store.chatPane(list: self.list)?.firstUnread == nil })
    }

    /// A tooltip doesn't keep its owner, so it has to be something that stays: the button, which has the words.
    @Test func theFacesTooltipsOutliveARedraw() throws {
        let button = FloatingChatView.Area(frame: NSRect(x: 0, y: 0, width: 80, height: 32))
        let face = NSRect(x: 4, y: 4, width: 24, height: 24)
        // (AppKit's numbers for them are in no order.)
        func said() -> Set<String> {
            Set(button.toolTips.keys.map { (button as NSViewToolTipOwner).view(button, stringForToolTip: $0, point: .zero, userData: nil) })
        }
        // (Made anew each time, as a redraw does.)
        func draw(_ name: String) {
            button.tips = [(face, "\(name) is here")]
            button.label = "Chat with \(name)"
        }
        draw("Ben Okafor")
        #expect(said() == ["Ben Okafor is here", "Chat with Ben Okafor"])
        draw("Ben Okafor")
        #expect(said() == ["Ben Okafor is here", "Chat with Ben Okafor"])
        draw("Zoë Lindqvist")
        #expect(said() == ["Zoë Lindqvist is here", "Chat with Zoë Lindqvist"])
    }

    /// The first click opens the chat at once, and it grows under the pointer: the second counts wherever it lands.
    @Test func aDoubleClickOnTheFacesIsOneWhereverTheSecondLands() async throws {
        let window = try #require(controller.window)
        func click(_ count: Int, in window: NSWindow) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
        }
        var doubles = 0
        floating.onDoubleClick = { doubles += 1 }
        floating.button.clicked()
        await turn()
        #expect(model.chatOpen && doubles == 0)
        #expect(floating.button.takes(try click(2, in: window)) && doubles == 1)
        // A click somewhere else is that thing's own.
        #expect(!floating.button.takes(try click(1, in: window)) && doubles == 1)
    }

    @Test func aLinkedToDoOpensAndBackReturnsToTheChat() async throws {
        let pack = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        try says("claude", "I added [Pack the tent](wx://task/\(pack)).")
        model.chatOpen = true
        await turn()
        let row = try #require(chat.bubbles.first as? ChatMessageView)
        #expect(row.text.stringValue == "I added Pack the tent.")
        #expect(row.text.onLink?(try #require(URL(string: "wx://task/\(pack)"))) == true)
        await turn()
        #expect(model.selectedTaskIDs == [pack] && !model.chatOpen)
        model.goBack()
        await turn()
        #expect(model.selectedTaskIDs.isEmpty && showsChat)
        #expect(row.text.onLink?(try #require(URL(string: "https://example.com"))) == false)
    }

    @Test func withoutChatsThePeopleShareAsBefore() async throws {
        model.chatOpen = true
        await turn()
        #expect(tasks.people.isHidden)
        try model.store.setMeta(Store.listChatKey, "off")
        model.storeChanged()
        await turn()
        #expect(!model.chatOpen && model.chatList == nil && tasks.people.label == "Members" && !tasks.people.isHidden && floating.isHidden)
    }

    @Test func besideAnotherListOnlyOneIsOpen() async throws {
        model.toggleBeside(.list(home))
        await turn()
        let task = try await model.engine.createTask(listID: home, title: "Laundry").id
        let beside = try #require(model.beside.first)
        beside.selectedTaskIDs = [task]
        model.chatOpen = true
        await turn()
        #expect(model.chatOpen && beside.showsDetail && controller.pages.detailInPages)
        beside.chatOpen = true
        await turn()
        #expect(!model.chatOpen && beside.chatOpen && beside.selectedTaskIDs == [task])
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
            fresh.layoutSubtreeIfNeeded()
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

    /// Who and when show only while a message is pointed at, below its run, and nothing moves.
    @Test func whoAndWhenShowOnlyUnderThePointer() async throws {
        try says("ben", "The cabin is booked.", ago: 300)
        try says("ben", "For two nights.", ago: 200)
        try says("ann", "Great", ago: 100)
        model.chatOpen = true
        await turn()
        let rows = chat.bubbles, frames = rows.map(\.frame)
        #expect(rows.count == 3 && rows.allSatisfy { $0.who == nil })
        rows[0].onPoint?(true)
        await turn()
        #expect(rows[0].who == nil && rows[1].who?.stringValue == "Ben Okafor · \(RelativeTime.text(Date().addingTimeInterval(-300), now: Date()))")
        // The next is come to before this one is left.
        rows[2].onPoint?(true)
        rows[0].onPoint?(false)
        #expect(rows[1].who == nil && rows[2].who?.stringValue.hasPrefix("You · ") == true)
        rows[2].onPoint?(false)
        await turn()
        #expect(rows.allSatisfy { $0.who == nil } && chat.pointed == nil)
        #expect(rows.map(\.frame) == frames)
    }

    /// The faces start where the box does and yours end where it does, and a long answer isn't the full width.
    @Test func theBubblesLineUp() async throws {
        try says("ben", "Sure", ago: 300)
        try says("ben", "Both of you, 18:45 at the main exit, and bring the big blue bag with the tent in it please", ago: 290)
        try says("ann", "Thanks!", ago: 200)
        model.chatOpen = true
        await turn()
        for face in ChatBubbles.Face.allCases {
            chat.face = face
            chat.draw(try #require(try model.store.chatPane(list: list)))
            await turn()
            func rect(_ v: ChatBubbleView) -> NSRect { v.convert(v.bubble.frame, to: chat) }
            let all = chat.bubbles, short = rect(all[0]), long = rect(all[1]), mine = rect(all[2])
            let faced = all[face == .beside ? 1 : 0], hidden = all[face == .beside ? 0 : 1]
            let picture = faced.avatar.convert(faced.avatar.bounds, to: chat)
            #expect(mine.maxX == chat.well.frame.maxX)
            #expect(picture.minX == chat.well.frame.minX && hidden.avatar.isHidden && all[2].avatar.isHidden)
            #expect(short.minX == picture.minX + face.indent(ChatBubbles.mac) && long.minX == short.minX)
            #expect(long.width <= ChatBubbles.maxWidth(chat: chat.bounds.width) && short.width < long.width)
            #expect(all[1].frame.minY - all[0].frame.maxY == 3 && all[2].frame.minY - all[1].frame.maxY == 18)
            #expect(short.height == 31 && long.height > 31)
            if face == .beside { #expect(faced.avatar.frame.maxY == faced.bounds.maxY) } else { #expect(abs(faced.avatar.frame.midY - 15.5) <= 0.5) /* (Whole points on a screen that isn't Retina.) */ }
        }
    }

    /// Where the Mac always shows scroll bars, they take no room here either: yours still end where the box does.
    @Test func scrollBarsTakeNoRoom() async throws {
        // The setting itself is the Mac's, so this answers for it.
        let method = try #require(class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)))
        let always: @convention(block) (AnyObject) -> Int = { _ in NSScroller.Style.legacy.rawValue }
        let was = method_setImplementation(method, imp_implementationWithBlock(always))
        defer { method_setImplementation(method, was) }
        try #require(NSScroller.preferredScrollerStyle == .legacy)
        for i in 0..<40 { try says("ann", "Message \(i)", ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let fresh = ListChatView(model: model)
        fresh.isLookedAt = { false }
        fresh.frame = chat.frame
        fresh.draw(try #require(try model.store.chatPane(list: list)))
        fresh.layoutSubtreeIfNeeded()
        let mine = try #require(fresh.bubbles.last)
        #expect(mine.convert(mine.bubble.frame, to: fresh).maxX == fresh.well.frame.maxX)
        // Changed while it's open.
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        fresh.layoutSubtreeIfNeeded()
        #expect(mine.convert(mine.bubble.frame, to: fresh).maxX == fresh.well.frame.maxX)
    }

    /// The text is laid out in the bubble's width as it was measured: no line breaks again.
    @Test func aBubbleIsAsWideAsItsLongestLine() async throws {
        let texts = ["Hi", "I can. I have the rental car from five.", "One\nand a longer one", "**Bold** and `code` and *slanted* words that go on for a while",
                     "https://example.com/a/very/long/address/without/any/spaces/in/it"]
        for (i, text) in texts.enumerated() { try says("ben", text, ago: 300 - Double(i)) }
        model.chatOpen = true
        await turn()
        let rows = chat.bubbles.compactMap { $0 as? ChatMessageView }
        #expect(rows.count == texts.count)
        for row in rows {
            let words = row.text.stringValue, cell = try #require(row.text.cell)
            func height(_ width: CGFloat) -> CGFloat { cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 9999)).height }
            let most = ChatBubbles.maxWidth(chat: chat.bounds.width) - 2 * ChatBubbles.mac.padX + 4
            #expect(row.text.frame.height == height(most) && height(row.text.frame.width) == height(most), "\(words)")
            #expect(row.bubble.frame.height == row.text.frame.height + 12 && row.bubble.frame.width <= ChatBubbles.maxWidth(chat: chat.bounds.width), "\(words)")
        }
    }

    /// Yours can be changed or deleted while you may write, someone else's reported, from the bubble and from its text.
    @Test func aMessagesMenu() async throws {
        let wood = try await model.engine.createTask(listID: list, title: "Buy firewood").id
        try says("ann", "I’ll do wx://task/\(wood)", ago: 30)
        try says("ben", "Thanks", ago: 20)
        model.chatOpen = true
        await turn()
        func menus() -> [[String]] { chat.bubbles.compactMap { ($0 as? ChatMessageView)?.contextMenu().items.map(\.title) } }
        #expect(menus() == [["Copy Text", "Edit", "Delete Message"], ["Copy Text", "", "Report Message…"]])
        let mine = try #require(chat.bubbles.first as? ChatMessageView)
        #expect(mine.text.menu(for: NSEvent())?.items.count == 3 && mine.text.stringValue == "I’ll do Buy firewood", "copied with the to-do's title")
        // Only viewing now: what's yours stays.
        try await model.store.write { [list] db in try db.execute(sql: "UPDATE list_memberships SET role = 'viewer' WHERE list_id = ? AND user_id = 'ann'", arguments: [list]) }
        model.storeChanged()
        await turn()
        #expect(menus() == [["Copy Text"], ["Copy Text", "", "Report Message…"]])
    }

    /// At work: three dots in a bubble with its face.
    @Test func anAgentAtWorkIsThreeDots() async throws {
        let asked = try says("ann", "@Claude split what is left", ago: 20)
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-1))
        try await model.store.write { db in try db.execute(sql: "UPDATE messages SET picked_up = ? WHERE id = ?", arguments: ["{\"claude\":\"\(at)\"}", asked]) }
        model.chatOpen = true
        await turn()
        let status = try #require(chat.bubbles.last as? ChatStatusView)
        #expect(status.isWorking && status.bubble.frame.size == NSSize(width: 46, height: 31))
        #expect(status.avatar.userID == "claude" && !status.avatar.isHidden && status.avatar.agentStatus == .working)
        #expect(status.accessibilityLabel() == "Claude: Working on it…")
    }

    /// Your agent as the server describes it, connected or not.
    func yourAgent(online: Bool) throws {
        let agents = Agents(model: model)
        agents.agents = [try Agent(["id": "claude", "revision": 1, "name": "Claude", "email": "claude@example.com", "kind": "agent", "owner_id": "ann", "online": .bool(online),
                                    "prompts": ["watch": "Set yourself up: wx login -p claude --agent claude --server https://lists.example.org"]])]
        Agents.shared = agents
    }

    /// Late, and connected: what runs it may be from before there were chats, so its setup prompt is there to copy.
    /// Not connected: how to start it.
    @Test func aLateAgentOffersItsSetup() async throws {
        let was = Agents.shared
        defer { Agents.shared = was }
        try yourAgent(online: true)
        try says("ann", "@Claude split what is left", ago: 400)
        model.chatOpen = true
        await turn()
        var status = try #require(chat.bubbles.last as? ChatStatusView)
        #expect(status.line.stringValue == "Claude hasn’t picked this up yet.")
        #expect(status.detail.stringValue == "It’s connected, so it may be busy or need a new setup.")
        let copy = try #require(status.start)
        #expect(copy.title == "Copy Setup Prompt")
        #expect(TaskLinks.pasteboard.name != .general, "a test never writes to the person's clipboard")
        TaskLinks.pasteboard.clearContents()
        copy.performClick(nil)
        #expect(TaskLinks.pasteboard.string(forType: .string) == "Set yourself up: wx login -p claude --agent claude --server https://lists.example.org")

        try yourAgent(online: false)
        chat.redraw()
        status = try #require(chat.bubbles.last as? ChatStatusView)
        #expect(status.start?.title == "How to start Claude" && status.detail.stringValue == "It may not be running.")
    }

    @Test func whoAMessageNamesIsInTheLinkColour() {
        let palette = model.palette
        let text = ListChatView.text("**Hi** @Claude, can you?", names: ["Ann Avery", "Claude"], palette: palette)
        #expect(text.string == "Hi @Claude, can you?")
        #expect(text.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor == palette.link)
        #expect(text.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? NSColor == palette.fgPrimary)
    }

    /// With people on the list, it says nothing of agents.
    @Test func anEmptyChatSaysWhatItsFor() async throws {
        model.chatOpen = true
        await turn()
        #expect(shown(chat) == ["Weekend trip", "Talk about this list", "Everyone on it can read along.", "[]"])
        func remove(_ id: String) async throws {
            try await model.store.write { [list] db in try db.execute(sql: "DELETE FROM list_memberships WHERE list_id = ? AND user_id = ?", arguments: [list, id]) }
            model.storeChanged()
            await turn()
        }
        try await remove("ben")
        #expect(shown(chat) == ["Weekend trip", "Talk about this list", "Type @ to ask Claude.", "[]"])
        try await remove("claude")
        #expect(shown(chat) == ["Weekend trip", "It’s just you here", "Add someone to talk to.", "Invite People", "[]"])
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
        #expect(shown(chat).prefix(2) == ["Weekend trip", "Who drives?"])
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

    /// The blurred messages at the edges are made once, and again only where a message changed, or a scroll stutters.
    @Test func itsBlurredMessagesAreKept() async throws {
        for i in 0..<30 { try says("ben", "Message \(i): bread, eggs, tomatoes and whatever else is left from Saturday", ago: 8000 - Double(i) * 60) }
        model.chatOpen = true
        await turn()
        let clip = chat.scroll.contentView, top = try #require(chat.edges.both.first)
        func go(_ y: CGFloat) { clip.scroll(to: NSPoint(x: 0, y: y)); chat.scroll.reflectScrolledClipView(clip) }
        /// The pictures under the header, by where they are.
        func pictures() -> [CGFloat: ObjectIdentifier] {
            var out: [CGFloat: ObjectIdentifier] = [:]
            for l in top.layer?.sublayers?.first?.sublayers ?? [] where !l.isHidden { if let p = l.contents as? IOSurface { out[l.frame.minY] = ObjectIdentifier(p) } }
            return out
        }
        go(600)
        let first = pictures()
        #expect(first.count >= 2)
        for y in stride(from: 600.0, through: 900, by: 20) { go(y) }
        go(600)
        #expect(pictures() == first, "scrolled away and back")
        // A change elsewhere: what's shown stays, and is made again beside it.
        model.storeChanged()
        await turn()
        #expect(pictures().keys.sorted() == first.keys.sorted())
        #expect(try await until { Set(pictures().values).isDisjoint(with: first.values) })
        // Words and faces are drawn only where they are: unclipped, each is drawn for every strip a scroll shows.
        for case let b as ChatMessageView in chat.bubbles { #expect(b.text.clipsToBounds && b.avatar.clipsToBounds) }
    }

    private func rings() -> [Bool] { chat.bubbles.map { $0.ring != nil } }
    private func choose(_ title: String, at i: Int) throws {
        let item = try #require((chat.bubbles[i] as? ChatMessageView)?.contextMenu().items.first { $0.title == title } as? ClosureMenuItem)
        item.run()
    }

    /// Edit puts its words in the box, with what was half written aside; Save writes them.
    @Test func changingAMessage() async throws {
        let id = try says("ann", "I’ll bring it.")
        try says("ben", "Thanks", ago: 20)
        model.chatOpen = true
        await turn()
        let low = chat.well.frame.height
        model.setChatDraft("And snacks", list)
        try choose("Edit", at: 0)
        #expect(chat.field.stringValue == "I’ll bring it." && !chat.editing.isHidden && chat.send.title == "Save" && rings() == [true, false])
        await turn()
        #expect(chat.well.frame.height == low + ListChatView.editingHeight)
        #expect(chat.field.currentEditor()?.selectedRange == NSRange(location: 14, length: 0), "the caret is at its end")
        // Shown again as a fresh view shows it.
        let kept = shown(chat)
        model.chatOpen = false
        await turn()
        model.chatOpen = true
        await turn()
        #expect(shown(chat) == kept && rings() == [true, false] && chat.send.title == "Save")
        // Empty isn't saved.
        chat.field.markdown = " "
        chat.sendMessage()
        await turn()
        #expect(rings() == [true, false] && model.chatWriting(list).edit?.messageID == id)
        chat.field.markdown = "I’ll bring both."
        chat.sendMessage()
        #expect(try await until { try self.model.store.fetch(MessageRecord.self, id: id)?.text == "I’ll bring both." && self.model.chatWriting(self.list).edit == nil })
        await turn()
        #expect(chat.field.stringValue == "And snacks" && chat.editing.isHidden && chat.send.title == "Send" && rings() == [false, false])
        #expect(chat.well.frame.height == low)
        #expect(try model.store.messages(inList: list).count == 2)
    }

    /// Esc and the × stop it, with the chat still open; so does saving with nothing changed.
    @Test func changingAMessageCanBeStopped() async throws {
        let id = try says("ann", "I’ll bring it.")
        model.chatOpen = true
        await turn()
        let editor = NSTextView()
        for stop in [{ _ = self.chat.control(self.chat.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) },
                     { self.chat.stopEditing.performClick(nil) }, { self.chat.sendMessage() }] {
            try choose("Edit", at: 0)
            #expect(rings() == [true])
            stop()
            await turn()
            #expect(rings() == [false] && chat.editing.isHidden && chat.field.stringValue.isEmpty && model.openChat == list)
        }
        #expect(try model.store.pending(.message, id) == nil, "nothing was written")
    }

    /// A save that fails keeps the words; deleted elsewhere, or only viewing now, it ends.
    @Test func changingAMessageThatCantBeSavedOrIsGone() async throws {
        let id = try says("ann", "I’ll bring it.")
        model.chatOpen = true
        await turn()
        try choose("Edit", at: 0)
        // (More than a message can have.)
        let long = String(repeating: "a line\n", count: 1500)
        chat.field.markdown = long
        chat.sendMessage()
        try await Task.sleep(for: .milliseconds(200))
        await turn()
        #expect(chat.field.stringValue == long && rings() == [true])
        #expect(try await model.store.fetch(MessageRecord.self, id: id)?.text == "I’ll bring it.")
        _ = try await model.store.write { db in try MessageRecord.deleteOne(db, key: id) }
        model.storeChanged()
        await turn()
        #expect(chat.field.stringValue.isEmpty && chat.editing.isHidden && model.chatWriting(list).edit == nil)
        // The server refused one that was saved here: its words are back.
        let other = try says("ann", "Hello", ago: 10)
        await turn()
        var refused = try #require(try await model.store.fetch(MessageRecord.self, id: other))
        refused.text = "Hello Ben"
        model.putBack(refused)
        await turn()
        #expect(chat.field.stringValue == "Hello Ben" && rings() == [true])
        try await model.store.write { [list] db in try db.execute(sql: "UPDATE list_memberships SET role = 'viewer' WHERE list_id = ? AND user_id = 'ann'", arguments: [list]) }
        model.storeChanged()
        await turn()
        #expect(rings() == [false] && chat.editing.isHidden && model.chatWriting(list).edit == nil && !chat.field.isEnabled)
    }

    /// What's half written in the chat stays when a message is sent from the list's add field.
    @Test func sendingFromTheListLeavesTheChatsDraft() async throws {
        model.setChatDraft("Who drives?", list)
        model.sendMessage("I packed the tent", to: list)
        #expect(try await until { try self.model.store.messages(inList: self.list).count == 1 })
        #expect(model.chatDraft(list) == "Who drives?")
    }

    @Test func escapeClosesIt() async throws {
        model.chatOpen = true
        await turn()
        #expect(chat.control(chat.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        await turn()
        #expect(!model.chatOpen)
    }

    /// As a tapped notification does: from another list, and over an open to-do.
    @Test func openingItFromElsewhere() async throws {
        let tent = try await model.engine.createTask(listID: list, title: "Pack the tent").id
        model.selection = .list(home)
        model.open(chat: list)
        await turn()
        #expect(model.selection == .list(list) && model.openChat == list && showsChat)
        model.chatOpen = false
        model.selectedTaskIDs = [tent]
        model.open(chat: list)
        await turn()
        #expect(model.openChat == list && model.selectedTaskIDs == [tent] && showsChat)
        // A to-do gone to from elsewhere isn't under the chat.
        model.open(tent, in: list)
        #expect(!model.chatOpen)
    }

    // MARK: Beside the people, and from the add field

    /// The button grows into the message, as wide as its words and never over the list's name, and folds back.
    @Test func whatsNewShowsInTheButtonUntilItsRead() async throws {
        let closed = card
        #expect(floating.preview.value == 0 && floating.count.isHidden)
        try says("ben", "I have the **keys**\nand a map", ago: 1)
        model.storeChanged()
        await turn()
        let open = card
        #expect(floating.shown?.glance?.words == "I have the keys and a map" && floating.words.stringValue == "I have the keys and a map" && floating.newCount.isHidden)
        #expect(open.height == 32 && open.maxX == closed.maxX && open.minY == closed.minY && open.width > closed.width && open.width < 328)
        #expect(floating.facesShown.map(\.id) == ["ben"] && floating.facesShown.first?.frame == NSRect(x: 6, y: 6, width: 20, height: 20))
        #expect(floating.button.accessibilityValue() as? String == "1 unread, I have the keys and a map")
        // A long one is cut, and the count is there from two.
        try says("ben", String(repeating: "and a very long list of things ", count: 6), ago: 0)
        model.storeChanged()
        await turn()
        #expect(card.width == min(328, menuEdge - tasks.titleLabel.frame.minX - tasks.titleLabel.intrinsicContentSize.width.rounded(.up) - 16) && !floating.newCount.isHidden && floating.newCount.label.stringValue == "2")
        let room = floating.shape.convert(floating.words.bounds, from: floating.words)
        #expect(room.maxX <= floating.newCount.frame.minX - 6, "\(room)")
        // It stays while it's pointed at.
        floating.onPoint?(true)
        tasks.drawChat(now: Date().addingTimeInterval(9))
        #expect(floating.preview.value == 1)
        floating.onPoint?(false)
        tasks.drawChat(now: Date().addingTimeInterval(9))
        #expect(floating.shown?.glance?.words == nil && floating.preview.value == 0 && card.width == FloatingChat.buttonWidth(faces: 2, count: floating.count.digits, FloatingChat.mac) && floating.count.label.stringValue == "2")
        // Pointing at the button alone opens nothing.
        floating.onPoint?(true)
        #expect(floating.preview.value == 0)
        // Nothing of that read it. Opening the chat does.
        #expect(try model.store.unreadMessages(inList: list).count == 2)
        floating.button.clicked()
        await turn()
        #expect(model.openChat == list && showsChat)
        looks = { true }
        chat.isLookedAt = looks
        model.storeChanged()
        #expect(try await until { try self.model.store.unreadMessages(inList: self.list).isEmpty })
        model.chatOpen = false
        await turn()
        #expect(card == closed && floating.count.isHidden)
    }

    /// No room beside a long name: only the count.
    @Test func aNewMessageIsNeverOverTheName() async throws {
        try await model.engine.renameList(list, title: String(repeating: "A very long list name ", count: 8))
        model.storeChanged()
        await turn()
        try says("ben", "I have the keys", ago: 1)
        model.storeChanged()
        await turn()
        #expect(floating.shown?.glance?.words != nil && floating.preview.value == 0 && floating.count.label.stringValue == "1")
    }

    /// The button, a new message and the ⋯ beside a list's name: in the to-dos' colour, with no line and no shadow.
    @Test func whatsBesideTheNameIsFlat() async throws {
        try says("ben", "Hello", ago: 1)
        defer { model.stopListening(); NSApp.appearance = nil }
        for mode in ["light", "dark"] {
            try await model.engine.setSetting("appearance", mode)
            model.storeChanged()
            await turn()
            let palette = model.palette
            #expect(palette.dark == (mode == "dark"))
            #expect(floating.shape.layer?.borderWidth == 0 && floating.ground.layer?.backgroundColor == palette.bgRaised.cgColor)
            #expect(floating.count.layer?.backgroundColor == palette.bgBase.cgColor)
            for button in [tasks.menuButton, tasks.shareButton] { #expect(button.border == .clear && button.glass == palette.bgRaised && button.ink == palette.fgSecondary) }
            // Open, it's a step lighter than the rows in dark.
            model.chatOpen = true
            await turn()
            #expect((palette.floating.bgRaised == palette.bgRaised) == !palette.dark)
            model.chatOpen = false
            await turn()
        }
    }

    @Test func aMessageThatWasThereAlreadyDoesntOpen() async throws {
        model.selection = .list(home)
        await turn()
        try says("ben", "Hello", ago: 1)
        model.selection = .list(list)
        await turn()
        #expect(floating.shown?.glance?.words == nil && floating.shown?.unread == 1 && floating.preview.value == 0 && !floating.count.isHidden)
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
        #expect(!model.chatOpen && floating.shown?.glance?.words == "Waiting for Claude…" && floating.shown?.unread == 0)
    }

    @Test func aMessageCanBeAToDoAfterAll() async throws {
        try typeInAddField("@Ben buy firewood")
        #expect(tasks.writesMessage)
        tasks.writeToDo(nil)
        #expect(!tasks.writesMessage && tasks.addField.stringValue == "@Ben buy firewood")
        tasks.addTask()
        // (Who it's for is written just after the to-do.)
        #expect(try await until { try self.model.store.tasks(inList: self.list).map { [$0.title, $0.assigneeID] } == [["buy firewood", "ben"]] })
        #expect(try model.store.messages(inList: list).isEmpty)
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
        // (As it was sent: a busy Mac can take longer to get here than the words show.)
        tasks.drawChat(now: try #require(tasks.sentLine).at)
        #expect(floating.shown?.glance?.words == "Who drives?")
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

    /// At its end it stays there as the window changes size and the box grows a line; scrolled up, it stays where it is.
    @Test func itsEndStaysInView() async throws {
        for i in 0..<40 { try says("ann", "Mine \(i): bread, eggs, tomatoes and whatever else is left from Saturday", ago: 8000 - Double(i)) }
        model.chatOpen = true
        await turn()
        let window = try #require(controller.window), clip = chat.scroll.contentView
        var hidden: CGFloat { chat.content.frame.height - clip.bounds.maxY }
        #expect(abs(hidden) < 1)
        for size in [NSSize(width: 1200, height: 560), NSSize(width: 1200, height: 900), NSSize(width: 900, height: 700), NSSize(width: 1200, height: 800)] {
            window.setContentSize(size)
            await turn()
            #expect(abs(hidden) < 1, "\(size): \(hidden)")
        }
        let height = clip.bounds.height
        chat.write("Bread\nEggs\nTomatoes")
        await turn()
        #expect(clip.bounds.height == height && abs(hidden) < 1, "a longer draft: \(hidden)")
        let newest = try #require(chat.bubbles.last)
        #expect(newest.convert(newest.bounds, to: chat).intersects(chat.well.frame) == false && chat.latest.isHidden)
        clip.scroll(to: NSPoint(x: 0, y: 300))
        chat.scroll.reflectScrolledClipView(clip)
        window.setContentSize(NSSize(width: 1200, height: 560))
        await turn()
        #expect(clip.bounds.minY == 300 && !chat.latest.isHidden)
        chat.write("Bread")
        await turn()
        #expect(clip.bounds.minY == 300)
        // ↓ is filled once something new came in, and goes back to the end.
        #expect(chat.latest.glass != model.palette.solidBase)
        try says("ben", "New", ago: 1)
        model.storeChanged()
        await turn()
        #expect(chat.latest.glass == model.palette.solidBase && clip.bounds.minY == 300)
        chat.latest.performClick(nil)
        await turn()
        #expect(abs(hidden) < 1 && chat.latest.isHidden)
    }

    @Test func itOpensAtTheFirstUnreadAndIsReadOnceLookedAt() async throws {
        for i in 0..<60 { try says("ann", "Mine \(i)", ago: 8000 - Double(i)) }
        let first = try says("ben", "New one", ago: 500)
        for i in 0..<60 { try says("ben", "More \(i)", ago: 400 - Double(i)) }
        model.chatOpen = true
        await turn()
        #expect(try model.store.unreadMessages(inList: list).first?.id == first)
        let row = try #require(chat.content.arrangedSubviews.first { ($0 as? ChatMessageView)?.text.stringValue == "New one" })
        let top = row.convert(row.bounds, to: chat.scroll.contentView).minY - chat.scroll.contentView.bounds.minY
        #expect(abs(top - ListChatView.floatingTop - ListChatView.firstBelow) < 1, "\(top)")
        // One more while reading further up: nothing moves.
        let at = chat.scroll.contentView.bounds.minY
        try says("ben", "Last", ago: 1)
        model.storeChanged()
        await turn()
        #expect(chat.scroll.contentView.bounds.minY == at)
        looks = { true }
        chat.isLookedAt = looks
        model.storeChanged()
        #expect(try await until { try self.model.store.unreadMessages(inList: self.list).isEmpty })
    }

    // MARK: In the activity

    /// Someone mentioning you, and an agent answering you, read like comments: the list where the to-do
    /// is, the message in a bubble, and "Chat". A click opens the chat.
    @Test func whatIsMeantForYouIsInTheActivity() async throws {
        let asked = try says("ann", "@Claude what's still open?", ago: 300)
        let answer = UUIDv7.generate(now: Date().addingTimeInterval(-200))
        try model.store.write { [list] db in
            try MessageRecord(id: answer, revision: 1, listID: list, authorID: "claude", text: "Only the tent.", answersID: asked).insert(db)
        }
        try says("ben", "@Ann can you bring the stove?", ago: 100)
        try says("ben", "Never mind the rest.", ago: 50)

        let activity = ActivityViewController(model: model)
        _ = activity.view
        activity.reload()
        let rows = activity.rows.indices.filter { if case .event(let e, _) = activity.rows[$0] { e.messageID != nil } else { false } }
        let views = rows.compactMap { activity.tableView(activity.table, viewFor: nil, row: $0) }
        #expect(views.map(words) == [
            ["Ben Okafor", "mentioned you", "Weekend trip", "@Ann can you bring the stove?", "Chat"],
            ["Claude Ann", "answered you", "Weekend trip", "Only the tent.", "Chat"],
        ])
        for view in views {
            #expect(!view.subviews.contains { $0 is ActivityCheckbox })
            for part in [view.subviews.first { $0 is ActivityBubble }, view.subviews.first { $0 is ActivityLink }] {
                model.chatOpen = false
                model.selection = .list(home)
                try #require(part as? ActivityClickable).onClick?()
                #expect(model.selection == .list(list) && model.openChat == list)
            }
        }
    }

    /// An activity row's words, without the face and when it was.
    private func words(_ row: NSView) -> [String] {
        func texts(_ v: NSView) -> [String] { v is AvatarView ? [] : ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        return texts(row).filter { !$0.isEmpty && $0.wholeMatch(of: /now|\d+m/) == nil }
    }
}

/// A view with its layers' masks and gradients (`cacheDisplay` has only what views draw).
@MainActor enum LayerPicture {
    static func of(_ view: NSView, scale: CGFloat = 2) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let wide = Int(view.bounds.width * scale), high = Int(view.bounds.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        if view.isFlipped { context.translateBy(x: 0, y: CGFloat(high)); context.scaleBy(x: scale, y: -scale) } else { context.scaleBy(x: scale, y: scale) }
        view.layer?.render(in: context)
        return rep
    }
}
