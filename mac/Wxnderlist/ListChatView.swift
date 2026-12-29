import AppKit
import WxCore

/// A list's chat, in the detail pane over a to-do's details: the list's name and people with a +
/// (sharing), its messages drawn as comments are, what the agents are doing, and a box to write in.
/// What it shows is `ChatPane` (WxCore), read from the store each time. Of its own it keeps the
/// scroll and the box's height; what's being written is the model's (`AppModel.chatDraft`).
final class ListChatView: NSView, NSTextFieldDelegate {
    let model: AppModel
    let titleLabel = NSTextField(labelWithString: "")
    let people = PeopleStack(AvatarStack(size: 24, overlap: 3, gap: 1.4, initialsScale: 0.36))
    let addButton = GlassButton()
    let scroll = NSScrollView()
    /// The messages, then a line per agent that's asked something.
    let content = FlippedStackView()
    let empty = NSStackView()
    let well = FieldWell()
    let field = MessageField()
    let send = NSButton(title: "", target: nil, action: nil)
    let mentionList = MentionList()
    /// Esc in the box.
    var onClose: (() -> Void)?

    private(set) var pane: ChatPane?
    private var rows: [String: Row] = [:]
    private var statusViews: [String: ChatStatusView] = [:]
    private var mentionTyping: Mention.Typing?
    private var drawnTheme: String?
    /// The newest message VoiceOver was told of (or that was there already).
    private var heardThrough: String?
    /// When the agents' last seen was last asked for.
    private var askedAgents = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    static let headerHeight: CGFloat = 32, headerBelow: CGFloat = 16
    static let maxHeight: CGFloat = 140

    private struct Row {
        var message: ChatPane.Message
        let view: CommentView
    }

    private lazy var wellHeight = well.heightAnchor.constraint(equalToConstant: DetailLayout.controls)
    private lazy var fieldTop = field.topAnchor.constraint(equalTo: well.topAnchor)
    private lazy var fieldBottom = field.bottomAnchor.constraint(equalTo: well.bottomAnchor)

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        let L = DetailLayout.self, pad = L.cardPadding
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addButton.image = NSImage.icon("plus", String(localized: "Add people"), side: 16)
        addButton.imagePosition = .imageOnly
        addButton.isCircle = true
        addButton.toolTip = String(localized: "Add people")
        addButton.setAccessibilityLabel(String(localized: "Add people"))
        addButton.target = self
        addButton.action = #selector(share)
        people.onClick = { [weak self] in self?.share() }

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = L.commentGap
        content.edgeInsets = NSEdgeInsets(top: Self.headerBelow, left: pad, bottom: 8, right: pad)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        empty.orientation = .vertical
        empty.alignment = .leading
        empty.spacing = 8

        well.radius = L.controlsRadius
        well.field = field
        well.inset = 0
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.linkTitle = { [model] in model.store.linkTitle($0) }
        field.target = self
        field.action = #selector(sendMessage)
        field.cell?.sendsActionOnEndEditing = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.usesSingleLineMode = false
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        send.isBordered = false
        send.target = self
        send.action = #selector(sendMessage)
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        for v in [field, send] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(v)
        }
        for v in [titleLabel, people, addButton, scroll, empty, well] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        mentionList.onPick = { [weak self] in self?.pickMention($0) }
        addSubview(mentionList)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + L.checkInset),
            titleLabel.centerYAnchor.constraint(equalTo: topAnchor, constant: pad + Self.headerHeight / 2),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: people.leadingAnchor, constant: -12),
            people.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            people.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -8),
            addButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(pad + L.checkInset)),
            addButton.widthAnchor.constraint(equalToConstant: 24),
            addButton.heightAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: pad + Self.headerHeight),
            scroll.bottomAnchor.constraint(equalTo: well.topAnchor, constant: -L.controlsAbove),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            empty.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(pad + L.checkInset)),
            empty.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -6),
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            well.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            well.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad),
            wellHeight, fieldTop, fieldBottom,
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: L.commentFieldLeft),
            field.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -6),
            send.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -10),
            send.centerYAnchor.constraint(equalTo: well.bottomAnchor, constant: -L.controls / 2),
            mentionList.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            mentionList.trailingAnchor.constraint(lessThanOrEqualTo: well.trailingAnchor),
            mentionList.bottomAnchor.constraint(equalTo: well.topAnchor, constant: -6),
        ])
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        // Your agents (what an empty chat offers, when one was last seen) come from the server; what's read waits until you look.
        for (name, object) in [(Agents.didChange, nil), (NSApplication.didBecomeActiveNotification, nil)] as [(Notification.Name, Any?)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.redraw() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func redraw() {
        guard !isHidden, let id = model.openChat, let pane = (try? model.store.chatPane(list: id)) ?? nil else { return }
        draw(pane)
    }

    // MARK: Drawing

    func draw(_ pane: ChatPane, now: Date = Date()) {
        let opening = self.pane?.listID != pane.listID || !drawn
        let palette = model.palette
        // (A new name on the list can be one a message names.)
        let themed = drawnTheme != palette.signature || self.pane?.names != pane.names
        let atEnd = isAtEnd, sent = pane.messages.last.map { $0.isMine && $0.id != self.pane?.messages.last?.id } ?? false
        self.pane = pane
        drawn = true
        drawnTheme = palette.signature
        layer?.backgroundColor = palette.bgRaised.cgColor

        titleLabel.attributedStringValue = NSAttributedString(string: pane.title, attributes: DetailLayout.attributes(
            palette.font(DetailLayout.titleSize, .bold), line: DetailLayout.titleLine, color: palette.fgPrimary, wraps: false))
        titleLabel.toolTip = pane.title
        people.show(Array(pane.others.prefix(3)), model: model)
        people.isHidden = pane.others.isEmpty
        people.label = String(localized: "Share \(pane.title)")
        addButton.glass = palette.fillArea
        addButton.border = .clear
        addButton.ink = palette.fgPrimary

        drawRows(pane, palette: palette, themed: themed, now: now)
        drawEmpty(pane, palette: palette)
        scroll.isHidden = pane.isEmpty
        drawBox(pane, palette: palette)

        if opening {
            mentionTyping = nil
            mentionList.hide()
            openAt(pane.firstUnread)
            takeKeys()
        } else if atEnd || sent {
            scrollToEndNow()
        }
        askForLastSeen(pane, now: now)
        announce(pane, opening: opening)
        markRead(pane)
    }

    /// Drawn since it was last closed.
    private var drawn = false

    override func viewDidHide() {
        super.viewDidHide()
        drawn = false
    }

    private func drawRows(_ pane: ChatPane, palette: Palette, themed: Bool, now: Date) {
        var kept: [String: Row] = [:]
        for message in pane.messages {
            var row = rows[message.id] ?? Row(message: message, view: makeRow(message.id))
            if rows[message.id] == nil || row.message != message || themed {
                row.message = message
                row.view.avatar.userID = message.authorID
                row.view.text.attributedStringValue = Self.text(message.text, names: pane.names, palette: palette)
                drawMeta(row, pointing: row.view.isPointed, now: now)
            }
            kept[message.id] = row
        }
        rows = kept
        var lines: [String: ChatStatusView] = [:]
        for status in pane.statuses {
            let line = statusViews[status.id] ?? ChatStatusView(model: model)
            let isMine = status.agent.ownerID == model.me
            line.draw(status, listID: pane.listID, mine: Agents.shared?.agents?.first { $0.id == status.id }, isMine: isMine, palette: palette, now: now)
            lines[status.id] = line
        }
        statusViews = lines
        let views = pane.messages.compactMap { kept[$0.id]?.view as NSView? } + pane.statuses.compactMap { lines[$0.id] }
        guard views != content.arrangedSubviews else { return }
        let had = Set(content.arrangedSubviews.map(ObjectIdentifier.init))
        content.setViews(views, in: .top)
        for v in views where !had.contains(ObjectIdentifier(v)) {
            v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * DetailLayout.cardPadding).isActive = true
        }
    }

    private func makeRow(_ id: String) -> CommentView {
        let view = CommentView(model: model)
        view.onPoint = { [weak self] pointing in
            if let row = self?.rows[id] { self?.drawMeta(row, pointing: pointing, now: Date()) }
        }
        view.text.onLink = { [weak self] in self?.open($0) ?? false }
        return view
    }

    /// Who; under the pointer, when too.
    private func drawMeta(_ row: Row, pointing: Bool, now: Date) {
        let m = row.message
        row.view.meta.attributedStringValue = CommentView.meta(m.author, owner: m.owner, [
            pointing ? RelativeTime.text(m.written, now: now) : "", m.edited ? String(localized: "edited") : "",
        ], palette: model.palette)
        row.view.setAccessibilityHelp(RelativeTime.text(m.written, now: now))
    }

    /// A message as a comment is drawn, and who it names in the link colour.
    static func text(_ text: String, names: [String], palette: Palette) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: CommentView.text(text, palette: palette))
        for range in Mention.ranges(out.string, names: names) {
            out.addAttribute(.foregroundColor, value: palette.link, range: NSRange(range, in: out.string))
        }
        return out
    }

    /// A to-do opens here (Back comes back to the chat); anything else as in a comment.
    private func open(_ url: URL) -> Bool {
        guard TaskLinks.isTaskLink(url) else { return false }
        if let id = TaskLink.id(from: url.absoluteString), model.openFromChat(id) { return true }
        if let window = window?.windowController as? MainWindowController { TaskLinks.open(url, in: window) }
        return true
    }

    // MARK: Nothing written yet

    /// What an empty chat shows, so that it's made again only when that changes.
    private struct Empty: Equatable {
        var pane: ChatPane, offers: [AgentOffer], theme: String
    }
    private var drawnEmpty: Empty?
    /// Your agents to add, in a list with none.
    lazy var agentOffers: (String) -> [AgentOffer] = { [model] in Agents.offers(inList: $0, model: model)?.offers ?? [] }

    private func drawEmpty(_ pane: ChatPane, palette: Palette) {
        empty.isHidden = !pane.isEmpty
        guard pane.isEmpty else { drawnEmpty = nil; return }
        let offers = pane.canWrite ? agentOffers(pane.listID) : []
        let wanted = Empty(pane: pane, offers: offers, theme: palette.signature)
        guard wanted != drawnEmpty else { return }
        drawnEmpty = wanted
        var views: [NSView] = []
        if let agent = pane.agent {
            let face = AvatarView(model: model, size: 32)
            face.userID = agent.id
            views.append(face)
        }
        let title: String, words: String
        if !pane.canWrite {
            title = String(localized: "Nothing here yet")
            words = String(localized: "You can read what people write about this list.")
        } else if pane.alone {
            title = String(localized: "It’s just you here")
            words = String(localized: "Add someone to talk to.")
        } else {
            title = String(localized: "Talk about this list")
            words = pane.agent.map { String(localized: "Everyone on it can read along. Type @ to ask \($0.name).") }
                ?? String(localized: "Everyone on it can read along.")
        }
        let heading = NSTextField(labelWithString: title), note = NSTextField(wrappingLabelWithString: words)
        heading.attributedStringValue = NSAttributedString(string: title, attributes: DetailLayout.attributes(palette.font(14, .semibold), line: 20, color: palette.fgPrimary, wraps: false))
        note.isSelectable = false
        note.attributedStringValue = NSAttributedString(string: words, attributes: DetailLayout.attributes(palette.font(13), line: 18, color: palette.fgSecondary))
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views += [heading, note]
        if let agent = pane.agent {
            views += pane.questions.map { question in
                ChatPill(question, palette: palette) { [weak self] _ in self?.write(ChatQuestions.message(question, to: agent.name)) }
            }
        }
        if pane.alone, pane.canWrite {
            views.append(ChatPill(String(localized: "Invite People"), icon: .icon("person.2", side: 16), palette: palette) { [weak self] _ in self?.share() })
        }
        if offers.count == 1, case .add(let id, let name)? = offers.first {
            // Its own face, as it will be in the list's people.
            let color = Agents.shared?.agents?.first { $0.id == id }.map { AgentColor.of($0.user) } ?? AgentColor.of(key: nil, id: id)
            views.append(ChatPill(String(localized: "Add \(name)"), icon: AgentFaceDrawing.image(color, size: 16, dark: palette.dark), palette: palette) { [weak self] _ in self?.pick(offers[0]) })
        } else if !offers.isEmpty {
            views.append(ChatPill(String(localized: "Add an Agent"), icon: .icon("hexagon", side: 16), palette: palette) { [weak self] in self?.pickAgent(offers, from: $0) })
        }
        empty.setViews(views, in: .top)
        empty.setCustomSpacing(2, after: heading)
        empty.setCustomSpacing(12, after: note)
        for v in views where v is ChatPill || v === note { v.widthAnchor.constraint(lessThanOrEqualTo: empty.widthAnchor).isActive = true }
    }

    /// Several agents of yours, or a new one.
    private func pickAgent(_ offers: [AgentOffer], from view: NSView) {
        guard offers.count > 1 else { return pick(offers[0]) }
        let menu = NSMenu()
        for offer in offers {
            guard case .add(_, let name) = offer else { continue }
            menu.addItem(ClosureMenuItem(title: name) { [weak self] in self?.pick(offer) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: String(localized: "New Agent…")) { [weak self] in self?.pick(.new) })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }

    /// It joins the list (asked first), and the chat offers what to ask it. (`.mention` is what that's for; nothing is written.)
    private func pick(_ offer: AgentOffer) {
        guard let pane else { return }
        Agents.pick(offer, inList: pane.listID, then: .mention(Mention.Typing(start: 0, query: "")), model: model)
    }

    // MARK: Scrolling

    private var isAtEnd: Bool {
        guard !scroll.isHidden, content.frame.height > 0 else { return true }
        return scroll.contentView.bounds.maxY >= content.frame.height - 24
    }

    /// The first unread message at the top; all read, the newest at the end.
    private func openAt(_ unread: String?) {
        layoutSubtreeIfNeeded()
        guard let unread, let view = rows[unread]?.view else { return scrollToEndNow() }
        scroll(to: view.convert(view.bounds, to: content).minY - Self.headerBelow)
    }

    private func scrollToEndNow() {
        layoutSubtreeIfNeeded()
        scroll(to: .greatestFiniteMagnitude)
    }

    private func scroll(to y: CGFloat) {
        let limit = max(0, content.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Read, heard, last seen

    /// Everything here is seen once it's in front of you.
    private func markRead(_ pane: ChatPane) {
        guard pane.firstUnread != nil, isLookedAt() else { return }
        let id = pane.listID
        guard markedThrough != pane.messages.last?.id else { return }
        markedThrough = pane.messages.last?.id
        model.perform { try await $0.markChatRead(list: id) }
    }

    lazy var isLookedAt: () -> Bool = { [weak self] in self?.window != nil && (NSApp.isActive || Checks.running) }

    /// What was already asked to be marked (redraws don't ask again).
    private var markedThrough: String?

    /// VoiceOver says a message that comes in while the chat is open, once.
    private func announce(_ pane: ChatPane, opening: Bool) {
        defer { heardThrough = pane.messages.last?.id }
        guard !opening, let last = pane.messages.last, !last.isMine, last.id > heardThrough ?? "" else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(last.author): \(CommentText.plain(last.text))", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// An agent of yours hasn't picked something up: when it was last seen, asked once a minute.
    private func askForLastSeen(_ pane: ChatPane, now: Date) {
        guard pane.statuses.contains(where: { $0.doing == .notPickedUp && $0.agent.ownerID == model.me }), now.timeIntervalSince(askedAgents) > 55 else { return }
        askedAgents = now
        Task { await Agents.shared?.refresh() }
    }

    // MARK: Writing

    private func drawBox(_ pane: ChatPane, palette: Palette) {
        well.fill = palette.fillArea
        field.draw(palette)
        field.names = pane.names
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        // Someone who can only view the list: the box is there, off, and says why.
        field.isEnabled = pane.canWrite
        let words = pane.canWrite ? String(localized: "Message \(pane.title)…") : String(localized: "You can only view this list")
        field.placeholderAttributedString = NSAttributedString(string: words, attributes: [
            .foregroundColor: pane.canWrite ? palette.detailActions : palette.fgTertiary, .font: palette.font(14), .paragraphStyle: line])
        // Another list's, or one that couldn't be sent: what's written comes from the model.
        let draft = pane.canWrite ? model.chatDraft(pane.listID) : ""
        if field.markdown != draft {
            field.markdown = draft
            // (A bare link in it is a title now: kept that way, or each drawing would write it again.)
            if pane.canWrite { model.setChatDraft(field.markdown, pane.listID) }
        }
        drawSend()
        fitBox()
    }

    private func drawSend() {
        let palette = model.palette
        send.isHidden = field.stringValue.allSatisfy(\.isWhitespace)
        send.attributedTitle = NSAttributedString(string: String(localized: "Send"), attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)])
    }

    override func layout() {
        super.layout()
        fitBox()
    }

    /// The box grows with what's written, up to `maxHeight` (then the text scrolls).
    private func fitBox() {
        guard let cell = field.cell?.copy() as? NSCell else { return }
        let width = max(field.bounds.width, 40), text = field.currentEditor()?.string ?? field.stringValue
        func height(_ string: String) -> CGFloat {
            cell.stringValue = string
            return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        }
        let pad = max(0, (DetailLayout.controls - height("X")) / 2)
        if fieldTop.constant != pad { fieldTop.constant = pad; fieldBottom.constant = -pad }
        let wanted = min(max(DetailLayout.controls, height(text.isEmpty ? "X" : text) + 2 * pad), Self.maxHeight)
        if wellHeight.constant != wanted { wellHeight.constant = wanted }
    }

    /// The keys go to the box as the chat opens.
    private func takeKeys() {
        guard pane?.canWrite == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !isHiddenOrHasHiddenAncestor, let window, field.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    /// Puts words in the box (a picked question), to change or send.
    func write(_ text: String) {
        guard let pane else { return }
        model.setChatDraft(text, pane.listID)
        drawBox(pane, palette: model.palette)
        takeKeys()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let pane else { return }
        field.typed()
        model.setChatDraft(field.markdown, pane.listID)
        drawSend()
        fitBox()
        drawMentions()
    }

    @objc func sendMessage() {
        mentionTyping = nil
        mentionList.hide()
        let text = field.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pane, pane.canWrite, !text.isEmpty else { return }
        field.markdown = ""
        drawSend()
        fitBox()
        model.sendMessage(text, to: pane.listID)
    }

    /// The people and to-dos "@…" at the caret could be, as a list above the box.
    func drawMentions() {
        guard let pane else { return }
        let typing = Mention.typing(field.stringValue, caret: field.caret)
        let all = (try? model.store.mentionNames(inList: pane.listID, me: model.me)) ?? []
        let names = typing.map { t in Mention.offers(t.query, names: all).prefix(6).map { all[$0] } } ?? []
        let offers = typing.flatMap { Agents.offers(inList: pane.listID, model: model)?.typed($0.query) } ?? []
        let tasks = typing.flatMap { try? model.store.taskOffers($0.query, inList: pane.listID, names: all) } ?? []
        mentionTyping = names.isEmpty && offers.isEmpty && tasks.isEmpty ? nil : typing
        let members = (try? model.store.mentionMembers(inList: pane.listID, me: model.me)) ?? [:]
        mentionList.show(names.map { MentionList.Name(name: $0, owner: members[$0]?.owner, spoken: members[$0]?.spoken) }
            + offers.map { MentionList.Name(name: $0.title, offer: $0) }
            + tasks.map { MentionList.Name(name: $0.title, task: $0.id) }, palette: model.palette)
    }

    private func pickMention(_ name: MentionList.Name) {
        guard let typing = mentionTyping, let pane else { return }
        mentionTyping = nil
        mentionList.hide()
        if let id = name.task {
            field.put(id, title: name.name, at: typing)
            return wrote()
        }
        guard let offer = name.offer else { return writeMention(name.name, at: typing) }
        Agents.pick(offer, inList: pane.listID, then: .mention(typing), model: model) { [weak self] agent in
            if self?.pane?.listID == pane.listID { self?.writeMention(agent, at: typing) }
        }
    }

    private func writeMention(_ name: String, at typing: Mention.Typing) {
        field.write(name, at: typing)
        wrote()
    }

    /// The box was written in (not typed): the model keeps it, the caret stays where it was put.
    private func wrote() {
        guard let pane else { return }
        model.setChatDraft(field.markdown, pane.listID)
        drawBox(pane, palette: model.palette)
        takeKeys()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let up = selector == #selector(NSResponder.moveUp(_:)), down = selector == #selector(NSResponder.moveDown(_:))
        let returns = selector == #selector(NSResponder.insertNewline(_:)), escapes = selector == #selector(NSResponder.cancelOperation(_:))
        if !mentionList.isHidden {
            if returns || selector == #selector(NSResponder.insertTab(_:)), let name = mentionList.chosenName {
                pickMention(name)
                return true
            }
            if up || down { mentionList.move(down ? 1 : -1); return true }
            if escapes { mentionTyping = nil; mentionList.hide(); return true }
        }
        if escapes { onClose?(); return true }
        if selector == #selector(NSResponder.insertLineBreak(_:)) || selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || (returns && TaskDetailViewController.returnAddsLine(NSApp.currentEvent?.modifierFlags ?? [])) {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        if returns { sendMessage(); return true }
        return false
    }

    // MARK: Sharing

    @objc func share() {
        guard let pane, let list = model.list(pane.listID) else { return }
        SharingWindowController.show(model: model.windowModel, target: .list(list))
    }

    /// A click on nothing in particular stays here (what's under it is a to-do's details).
    override func mouseDown(with event: NSEvent) {}
}

/// What an agent is doing with what it was asked, at the chat's end: its face (the eyes move only while
/// it works) and a line; not picked up for a while, why that may be and how to start it.
final class ChatStatusView: NSView {
    let avatar: AvatarView
    let line = NSTextField(wrappingLabelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    private(set) var start: ChatPill?
    private let model: AppModel
    private let stack = NSStackView()

    init(model: AppModel) {
        self.model = model
        avatar = AvatarView(model: model, size: DetailLayout.commentAvatar)
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for l in [line, detail] {
            l.isSelectable = false
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(avatar)
        addSubview(stack)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DetailLayout.checkInset),
            avatar.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: DetailLayout.commentAvatarGap),
            // Nudged up 1, as a comment's text is.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: -1),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomAnchor.constraint(greaterThanOrEqualTo: avatar.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func draw(_ status: ChatStatus, listID: String, mine: Agent?, isMine: Bool, palette: Palette, now: Date) {
        avatar.userID = status.agent.id
        avatar.agentTaskID = listID
        if case .working(let until) = status.doing {
            avatar.agentStatus = .working
            avatar.agentLiveUntil = until
        } else {
            avatar.agentStatus = nil
            avatar.agentLiveUntil = nil
        }
        let late = status.doing == .notPickedUp
        line.attributedStringValue = NSAttributedString(string: status.text, attributes: DetailLayout.attributes(
            palette.font(DetailLayout.commentSize), line: 20, color: late ? palette.fgPrimary : palette.fgSecondary))
        var views: [NSView] = [line]
        if late {
            detail.attributedStringValue = NSAttributedString(string: status.detail(mine: mine, isMine: isMine, now: now), attributes: DetailLayout.attributes(
                palette.font(13), line: 18, color: palette.fgSecondary))
            views.append(detail)
            // Only its owner can start it.
            if isMine {
                let id = status.agent.id
                start = ChatPill(String(localized: "How to start \(status.agent.name)"), palette: palette) { [model] _ in
                    SettingsWindowController.show(model: model)
                    SettingsWindowController.shared?.choose(agent: id)
                }
                views.append(start!)
            }
        }
        if !isMine || !late { start = nil }
        stack.setViews(views, in: .top)
        if start != nil { stack.setCustomSpacing(10, after: detail) }
        for v in [line, detail] where views.contains(v) { v.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true }
    }
}

/// A capsule with words, 30 high: what to ask, who to add (with an icon or a face, 16 square, before the words).
final class ChatPill: NSButton {
    private let fill: NSColor
    private let run: (NSView) -> Void

    init(_ words: String, icon: NSImage? = nil, palette: Palette, _ run: @escaping (NSView) -> Void) {
        fill = palette.fillArea
        self.run = run
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        attributedTitle = NSAttributedString(string: (icon == nil ? "" : " ") + words, attributes: [.font: palette.font(13), .foregroundColor: palette.fgPrimary])
        setAccessibilityLabel(words)
        if let icon {
            image = icon
            imagePosition = .imageLeading
            imageHugsTitle = true
            contentTintColor = palette.fgPrimary
        }
        cell?.lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        target = self
        action = #selector(clicked)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 24 + (image.map { $0.size.width } ?? 0), height: 30) }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        super.draw(dirtyRect)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    @objc private func clicked() { run(self) }
}
