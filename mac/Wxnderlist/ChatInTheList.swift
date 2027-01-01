import AppKit
import WxCore

// What's new in a list's chat, shown in its button (FloatingChatView), and a message written in the add field.

extension TaskListViewController {
    /// The chat's button, a new message or the chat, from the store and the time; drawn again by itself when it's due to change.
    func drawChat(now: Date = Date(), animated: Bool = true) {
        glanceTimer?.invalidate()
        glanceTimer = nil
        let list = pendingInvitation == nil ? model.chatList : nil
        if list != glanceList {
            // Another list: what's unread there was there already.
            glanceList = list
            chatArrivals = ChatArrivals()
            sentLine = nil
            glancePointed = false
        }
        guard let list else {
            chatRoomWidth.constant = 0
            return floating.draw(nil, animated: false)
        }
        var shown = FloatingChatView.Shown(listID: list, faces: chatFaces)
        shown.open = model.openChat != nil
        shown.unread = (try? model.store.unreadMessages(inList: list).count) ?? 0
        shown.bare = shown.open && (try? model.store.messages(inList: list).isEmpty) == true
        if !shown.faces.isEmpty {
            shown.glance = (try? model.store.chatGlance(list: list, arrivals: &chatArrivals, sent: sentLine, now: now, pointing: glancePointed, notified: Notifications.shows)) ?? nil
        }
        // (What its own window shows isn't said here too.)
        if shown.open || model.chatWindow(list)?.isSeen == true { shown.glance = nil; glancePointed = false }
        floating.place = chatPlace
        floating.draw(shown, animated: animated)
        if chatRoomWidth.constant != floating.room { chatRoomWidth.constant = floating.room }
        if let at = shown.glance?.changesAt {
            let timer = Timer(timeInterval: max(0.05, at.timeIntervalSince(now)), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.drawChat() }
            }
            RunLoop.main.add(timer, forMode: .common)
            glanceTimer = timer
        }
    }

    /// Where the button is, and what the chat has to leave free: from the header as it's laid out.
    private var chatPlace: FloatingChatView.Place {
        func top(_ rect: NSRect) -> CGFloat { view.isFlipped ? rect.minY : view.bounds.height - rect.maxY }
        let button = menuButton.frame, title = titleLabel.frame
        let share = shareButton.isHidden ? nil : NSRect(x: shareButton.frame.minX, y: top(shareButton.frame), width: shareButton.frame.width, height: shareButton.frame.height)
        return .init(right: chatFaces.isEmpty ? share?.maxX ?? button.minX - 10 : button.minX - 10, top: top(button) + (button.height - FloatingChat.mac.button) / 2,
                     title: title.minX + min(title.width, ceil(titleLabel.intrinsicContentSize.width)), side: view.bounds.width - addWell.frame.maxX, share: share)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        floating.place = chatPlace
    }

    /// The pointer is on a new message: it stays. (On the button alone, nothing opens.) Left, it stays as long again.
    func pointAtGlance(_ pointing: Bool) {
        let points = pointing && floating.shown?.glance?.words != nil
        guard glancePointed != points else { return }
        glancePointed = points
        if !points, let glanceList { chatArrivals.again(glanceList, now: Date()) }
        drawChat()
    }

    // MARK: The add field

    /// The list a message from the add field would go to; nil where you can't write one.
    var messageList: String? { model.chatList.flatMap { (try? model.store.canWriteChat(list: $0)) == true ? $0 : nil } }

    /// What's in the add field is a message for the list's chat, not a to-do.
    var writesMessage: Bool {
        guard let list = messageList else { return false }
        return ListChat.isMessage(addField.stringValue, mode: addMode, names: (try? model.store.mentionNames(inList: list, me: model.me)) ?? [])
    }

    /// + ▸ Chat: what's typed next is a message. With nobody else on the list, the chat itself: there you can add someone.
    @objc func writeToChat(_ sender: Any?) {
        guard let list = messageList else { return }
        if (try? model.store.people(inList: list))?.contains(where: { $0 != model.me }) != true {
            model.openItsChat()
            return
        }
        addMode = .message
        view.window?.makeFirstResponder(addField)
        drawMessageMode()
    }

    /// The bubble in place of the +: a to-do after all.
    @objc func writeToDo(_ sender: Any?) {
        addMode = addMode == .message ? .auto : .toDo
        // (Its text still starts with someone's name.)
        if writesMessage { addMode = .toDo }
        view.window?.makeFirstResponder(addField)
        drawMessageMode()
    }

    /// The field for a to-do or a message: its icon, its words, Send for the mic, no dates and stars.
    func drawMessageMode() {
        let writes = writesMessage, palette = model.palette
        let label = writes ? String(localized: "Write a to-do instead") : String(localized: "Add")
        addIcon.image = NSImage.icon(writes ? "bubble.left" : "plus", label)
        addIcon.toolTip = writes ? label : String(localized: "Add a page, photo, scan or file")
        addIcon.action = writes ? #selector(writeToDo(_:)) : #selector(showAddMenu(_:))
        sendButton.isHidden = !writes || addField.isHidden || addField.stringValue.allSatisfy(\.isWhitespace)
        fieldToSend.isActive = !sendButton.isHidden
        sendButton.attributedTitle = NSAttributedString(string: String(localized: "Send"), attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)])
        micButton.isHidden = addField.isHidden || !sendButton.isHidden
        addField.names = writes ? messageList.flatMap { try? model.store.mentionNames(inList: $0, me: model.me) } ?? [] : []
        drawPlaceholder()
        drawAddChips()
        drawAddFieldFocus()
    }

    /// Sends what's typed to the list's chat. You stay in the list: its button says what happens with it.
    func sendFromAddField() {
        let text = addField.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        hideNames()
        guard let list = messageList, !text.isEmpty else { return }
        addField.markdown = ""
        addMode = .auto
        sentLine = ChatGlance.Line(userID: model.me, words: model.store.chatLine(text), at: Date())
        model.sendMessage(text, to: list)
        drawMessageMode()
        drawChat()
    }

    // MARK: Names, as in the chat's own box

    /// Who "@…" could be, under the field: at its start (that's what makes it a message), or anywhere in a message; to-dos too in one.
    func drawNames() {
        guard let list = messageList, addMode != .toDo, let typing = Mention.typing(addField.stringValue, caret: addField.caret),
              typing.start == 0 || writesMessage else { return hideNames() }
        let all = (try? model.store.mentionNames(inList: list, me: model.me)) ?? []
        let members = (try? model.store.mentionMembers(inList: list, me: model.me)) ?? [:]
        let names = Mention.offers(typing.query, names: all).prefix(6).map { all[$0] }
        let tasks = writesMessage ? (try? model.store.taskOffers(typing.query, inList: list, names: all)) ?? [] : []
        guard !names.isEmpty || !tasks.isEmpty else { return hideNames() }
        nameTyping = typing
        nameList.show(names.map { MentionList.Name(name: $0, owner: members[$0]?.owner, spoken: members[$0]?.spoken) }
            + tasks.map { MentionList.Name(name: $0.title, task: $0.id) }, palette: model.palette)
    }

    func hideNames() {
        nameTyping = nil
        nameList.hide()
    }

    func pickName(_ name: MentionList.Name) {
        guard let typing = nameTyping else { return }
        hideNames()
        if let id = name.task { addField.put(id, title: name.name, at: typing) } else { addField.write(name.name, at: typing) }
        drawMessageMode()
    }

    /// The keys that are the names' while they show. True: taken.
    func nameKey(_ selector: Selector) -> Bool {
        guard !nameList.isHidden else { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            if let name = nameList.chosenName { pickName(name) }
        case #selector(NSResponder.moveDown(_:)): nameList.move(1)
        case #selector(NSResponder.moveUp(_:)): nameList.move(-1)
        case #selector(NSResponder.cancelOperation(_:)): hideNames()
        default: return false
        }
        return true
    }
}
