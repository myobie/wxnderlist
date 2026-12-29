import AppKit
import WxCore

/// The pill beside a list's people while its chat is closed (WxCore's ChatGlance): a face, for a while the
/// words, and how many messages are unread. A click opens the chat.
final class ChatGlancePill: NSView {
    static let height: CGFloat = 32, most: CGFloat = 380
    /// Less room than this for the pill, and it stays small.
    static let least: CGFloat = 150

    let avatar: AvatarView
    let label = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    private let badgeBox = NSView()
    private let model: AppModel
    var onClick: (() -> Void)?
    /// The pointer came or went.
    var onPoint: ((Bool) -> Void)?
    private(set) var glance: ChatGlance?
    lazy var width = widthAnchor.constraint(equalToConstant: 0)
    private lazy var badgeWidth = badgeBox.widthAnchor.constraint(equalToConstant: 20)
    private lazy var labelToBadge = label.trailingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: -8)
    private lazy var labelToEnd = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13)

    init(model: AppModel) {
        self.model = model
        avatar = AvatarView(model: model, size: 20)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.borderWidth = 0.5
        layer?.masksToBounds = true
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        badge.alignment = .center
        badgeBox.wantsLayer = true
        badgeBox.layer?.cornerRadius = 10
        for v in [avatar, label, badgeBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeBox.addSubview(badge)
        // While the pill is small there's no room for the words: they give way.
        labelToBadge.priority = .init(500)
        labelToEnd.priority = .init(500)
        NSLayoutConstraint.activate([
            width, heightAnchor.constraint(equalToConstant: Self.height),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badgeBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeBox.heightAnchor.constraint(equalToConstant: 20), badgeWidth,
            badge.centerXAnchor.constraint(equalTo: badgeBox.centerXAnchor), badge.centerYAnchor.constraint(equalTo: badgeBox.centerYAnchor),
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `room`: how wide it may be here.
    func draw(_ glance: ChatGlance?, listID: String, room: CGFloat, palette: Palette, animated: Bool) {
        self.glance = glance
        guard let glance else {
            isHidden = true
            width.constant = 0
            return
        }
        layer?.backgroundColor = palette.glass.cgColor
        layer?.borderColor = palette.borderBase.cgColor
        avatar.userID = glance.userID
        avatar.agentTaskID = listID
        avatar.agentStatus = glance.liveUntil == nil ? nil : .working
        avatar.agentLiveUntil = glance.liveUntil
        badge.attributedStringValue = NSAttributedString(string: glance.unread > 99 ? "99+" : "\(glance.unread)", attributes: [
            .font: palette.font(11, .bold), .foregroundColor: palette.onSolid])
        badgeBox.layer?.backgroundColor = palette.solidBase.cgColor
        badgeBox.isHidden = glance.unread == 0
        badgeWidth.constant = max(20, ceil(badge.attributedStringValue.size().width) + 10)
        labelToBadge.isActive = false
        labelToEnd.isActive = glance.unread == 0
        labelToBadge.isActive = glance.unread > 0

        let small = 6 + 20 + (glance.unread > 0 ? 8 + badgeWidth.constant : 0) + 6
        var wanted = small
        let opens = glance.words != nil && room >= Self.least
        if let words = glance.words, opens {
            // (Its own line break, or the words stop without a "…".)
            let line = NSMutableParagraphStyle()
            line.lineBreakMode = .byTruncatingTail
            label.attributedStringValue = NSAttributedString(string: words, attributes: [
                .paragraphStyle: line, .font: palette.font(13), .foregroundColor: glance.isStatus ? palette.fgSecondary : palette.fgPrimary])
            // (A text field keeps 2 points either side of its text.)
            let text = ceil(label.attributedStringValue.size().width) + 4
            wanted = min(6 + 20 + 8 + text + (glance.unread > 0 ? 8 + badgeWidth.constant + 6 : 13), Self.most, room)
        }
        let name = model.member(glance.userID).plain
        let says = glance.words.map { glance.isStatus ? $0 : "\(name): \($0)" } ?? name
        setAccessibilityLabel(glance.unread > 0 ? String(localized: "\(says). \(glance.unread) unread. Open the chat") : String(localized: "\(says). Open the chat"))
        let appears = isHidden
        isHidden = false
        guard wanted != width.constant || label.alphaValue != (opens ? 1 : 0) else { return }
        guard animated, !Motion.reduced else {
            width.constant = wanted
            label.alphaValue = opens ? 1 : 0
            return
        }
        // It comes out of its face.
        if appears {
            width.constant = small
            label.alphaValue = 0
            superview?.layoutSubtreeIfNeeded()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.standard
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            width.animator().constant = wanted
            label.animator().alphaValue = opens ? 1 : 0
        }
    }

    override func mouseEntered(with event: NSEvent) { onPoint?(true) }
    override func mouseExited(with event: NSEvent) { onPoint?(false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

// MARK: - Beside the list's people, and a message from the add field

extension TaskListViewController {
    /// The pill, from the store and the time; drawn again by itself when it's due to change.
    func drawGlance(now: Date = Date(), animated: Bool = true) {
        glanceTimer?.invalidate()
        glanceTimer = nil
        let list = model.chatList
        if list != glanceList {
            // Another list: what's unread there was there already.
            glanceList = list
            chatArrivals = ChatArrivals()
            sentLine = nil
            glancePointed = false
        }
        var glance: ChatGlance?
        if let list, !people.isHidden {
            glance = (try? model.store.chatGlance(list: list, arrivals: &chatArrivals, sent: sentLine, now: now, pointing: glancePointed)) ?? nil
        }
        if model.openChat != nil { glance = nil }
        glanceRoom = roomForGlance
        glancePill.draw(glance, listID: list ?? "", room: glanceRoom, palette: model.palette, animated: animated && Motion.animates(in: view.window))
        titleBeforeGlance.isActive = !glancePill.isHidden
        if let at = glance?.changesAt {
            let timer = Timer(timeInterval: max(0.05, at.timeIntervalSince(now)), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.drawGlance() }
            }
            RunLoop.main.add(timer, forMode: .common)
            glanceTimer = timer
        }
    }

    /// What the name and its 28 to the right leave, up to the people.
    private var roomForGlance: CGFloat {
        people.frame.minX - 10 - titleLabel.frame.minX - ceil(titleLabel.intrinsicContentSize.width) - 28
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !glancePill.isHidden, abs(glanceRoom - roomForGlance) > 0.5 { drawGlance(animated: false) }
    }

    func pointAtGlance(_ pointing: Bool) {
        guard glancePointed != pointing else { return }
        glancePointed = pointing
        drawGlance()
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
            model.chatOpen = true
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

    /// Sends what's typed to the list's chat. You stay in the list: the pill says what happens with it.
    func sendFromAddField() {
        let text = addField.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        hideNames()
        guard let list = messageList, !text.isEmpty else { return }
        addField.markdown = ""
        addMode = .auto
        sentLine = ChatGlance.Line(userID: model.me, words: model.store.chatLine(text), at: Date())
        model.sendMessage(text, to: list)
        drawMessageMode()
        drawGlance()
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
