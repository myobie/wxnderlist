import Accelerate
import AppKit
import IOSurface
import WxCore

/// A list's chat: its messages in bubbles, what the agents are doing, and a box to write in. It floats over its list
/// (`floats`; FloatingChatView draws the people, ⋯ and × over its top), or fills a window of its own, under the list's
/// name and people with a + (sharing).
/// What it shows is `ChatPane` (WxCore), read from the store each time. Of its own it keeps the
/// scroll and the box's height; what's being written is the model's (`AppModel.chatWriting`).
final class ListChatView: NSView, NSTextFieldDelegate {
    let model: AppModel
    let floats: Bool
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
    /// At the top of the box while a message of yours is being changed: that it is, and an × to stop.
    let editing = NSStackView()
    private let editingIcon = NSImageView(), editingLabel = NSTextField(labelWithString: "")
    let stopEditing = NSButton(title: "", target: nil, action: nil)
    let mentionList = MentionList()
    /// Opens a to-do a message links to somewhere else (the chat's own window); nil: here, instead of the chat.
    var openTask: ((TaskRecord) -> Void)?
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
    /// Floating: under the header (and from there to the first message), and over, between and under the box.
    static let floatingTop = CGFloat(FloatingChat.mac.header), firstBelow: CGFloat = 8, lastAbove: CGFloat = 18, boxAbove: CGFloat = 6
    /// The colours: a floating chat's are a step lighter in dark.
    private var palette: Palette { floats ? model.palette.floating : model.palette }
    /// Floating: the messages go under the header and the box, softly.
    private(set) lazy var edges = ChatEdges(scroll)
    /// Floating: back to the newest message, filled when one came in meanwhile.
    let latest = GlassButton()
    private var missed = false
    /// Floating: what it needs in height may be different now.
    var onResize: (() -> Void)?
    /// Beside the bubbles: the faces start where the box does, and yours end where it does.
    static let side = DetailLayout.cardPadding
    static let maxHeight: CGFloat = 140
    /// The room the line about changing a message takes, over the words.
    static let editingHeight: CGFloat = 22

    private struct Row {
        var message: ChatPane.Message
        let view: ChatMessageView
    }

    private lazy var wellHeight = well.heightAnchor.constraint(equalToConstant: DetailLayout.controls)
    private lazy var fieldTop = field.topAnchor.constraint(equalTo: well.topAnchor)
    private lazy var fieldBottom = field.bottomAnchor.constraint(equalTo: well.bottomAnchor)

    init(model: AppModel, floats: Bool = false) {
        self.model = model
        self.floats = floats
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
        content.spacing = ChatBubbles.mac.gap
        // (Below the last there's room for who and when.)
        content.edgeInsets = NSEdgeInsets(top: Self.headerBelow, left: Self.side, bottom: 16, right: Self.side)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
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
        editingIcon.image = NSImage.icon("pencil", side: 16)
        stopEditing.image = NSImage.icon("xmark", String(localized: "Stop editing"), side: 16)
        stopEditing.imagePosition = .imageOnly
        stopEditing.isBordered = false
        stopEditing.toolTip = String(localized: "Stop editing")
        stopEditing.setAccessibilityLabel(String(localized: "Stop editing"))
        stopEditing.target = self
        stopEditing.action = #selector(stopEditingMessage)
        editing.orientation = .horizontal
        editing.spacing = 6
        editing.setViews([editingIcon, editingLabel], in: .leading)
        editing.setViews([stopEditing], in: .trailing)
        for v in [field, send, editing] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(v)
        }
        let ground = floats ? edges : scroll
        for v in (floats ? [ground, empty, well, latest] : [titleLabel, people, addButton, scroll, empty, well]) as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        mentionList.onPick = { [weak self] in self?.pickMention($0) }
        if floats {
            latest.image = NSImage.icon("arrow.down", String(localized: "Newest message"))
            latest.imagePosition = .imageOnly
            latest.isCircle = true
            latest.border = .clear
            latest.toolTip = String(localized: "Newest message")
            latest.setAccessibilityLabel(String(localized: "Newest message"))
            latest.target = self
            latest.action = #selector(showLatest)
            latest.isHidden = true
            latest.wantsLayer = true
            NSLayoutConstraint.activate([
                ground.topAnchor.constraint(equalTo: topAnchor), ground.bottomAnchor.constraint(equalTo: bottomAnchor),
                ground.leadingAnchor.constraint(equalTo: leadingAnchor), ground.trailingAnchor.constraint(equalTo: trailingAnchor),
                empty.topAnchor.constraint(equalTo: topAnchor, constant: Self.floatingTop + Self.firstBelow),
                empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + 8),
                empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(pad + 8)),
                latest.widthAnchor.constraint(equalToConstant: 32), latest.heightAnchor.constraint(equalToConstant: 32),
                latest.centerXAnchor.constraint(equalTo: centerXAnchor), latest.bottomAnchor.constraint(equalTo: well.topAnchor, constant: -2 * Self.boxAbove),
            ])
        } else {
            addSubview(mentionList)
            NSLayoutConstraint.activate([
                mentionList.leadingAnchor.constraint(equalTo: well.leadingAnchor),
                mentionList.trailingAnchor.constraint(lessThanOrEqualTo: well.trailingAnchor),
                mentionList.bottomAnchor.constraint(equalTo: well.topAnchor, constant: -6),
            ])
        }
        if !floats { NSLayoutConstraint.activate([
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
            empty.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(pad + L.checkInset)),
            empty.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -6),
        ]) }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            well.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            well.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad),
            wellHeight, fieldTop, fieldBottom,
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: L.commentFieldLeft),
            field.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -6),
            send.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -10),
            editing.topAnchor.constraint(equalTo: well.topAnchor, constant: 8),
            editing.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            editing.trailingAnchor.constraint(equalTo: send.trailingAnchor),
            editing.heightAnchor.constraint(equalToConstant: 16),
            stopEditing.widthAnchor.constraint(equalToConstant: 16),
            stopEditing.heightAnchor.constraint(equalToConstant: 16),
            send.centerYAnchor.constraint(equalTo: well.bottomAnchor, constant: -L.controls / 2),
        ])
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        content.postsFrameChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        scroll.contentView.postsBoundsChangedNotifications = true
        for (name, view) in [(NSView.frameDidChangeNotification, content), (NSView.frameDidChangeNotification, scroll.contentView), (NSView.boundsDidChangeNotification, scroll.contentView)] as [(Notification.Name, NSView)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { name == NSView.frameDidChangeNotification ? self?.sizeChanged() : self?.scrolled() }
            })
        }
        // Your agents (when one was last seen) come from the server; what's read waits until you look.
        for (name, object) in [(Agents.didChange, nil), (NSApplication.didBecomeActiveNotification, nil)] as [(Notification.Name, Any?)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.redraw() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func redraw() {
        guard !isHidden, let id = model.openChat, let pane = (try? model.store.chatPane(list: id)) ?? nil else { return }
        draw(pane)
    }

    /// A list's messages, laid out before its chat opens. Nothing is read or announced yet.
    func prepare(_ listID: String) {
        guard floats, let pane = (try? model.store.chatPane(list: listID)) ?? nil else { return }
        drawRows(pane, palette: palette, themed: drawnTheme != palette.signature, now: Date())
        layoutSubtreeIfNeeded()
    }

    // MARK: Drawing

    func draw(_ pane: ChatPane, now: Date = Date()) {
        let opening = self.pane?.listID != pane.listID || !drawn
        let palette = palette
        // (A new name on the list can be one a message names.)
        let themed = drawnTheme != palette.signature || self.pane?.names != pane.names
        let atEnd = showsEnd, sent = pane.messages.last.map { $0.isMine && $0.id != self.pane?.messages.last?.id } ?? false
        self.pane = pane
        drawn = true
        drawnTheme = palette.signature
        layer?.backgroundColor = palette.bgRaised.cgColor
        if floats { edges.ground = palette.bgRaised }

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
        if floats { edges.isHidden = pane.isEmpty }
        drawBox(pane, palette: palette)

        if !opening, !atEnd, !sent, let last = pane.messages.last?.id, last > heardThrough ?? "" { missed = true }
        if opening {
            missed = false
            mentionTyping = nil
            mentionList.hide()
            openAt(pane.firstUnread)
            takeKeys()
        } else if atEnd || sent {
            scrollToEndNow()
        }
        drawLatest()
        if floats { edges.redraw(); onResize?() }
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
        let edited = model.chatWriting(pane.listID).edit?.messageID
        for message in pane.messages {
            var row = rows[message.id] ?? Row(message: message, view: makeRow(message))
            if rows[message.id] == nil || row.message != message || themed {
                row.message = message
                row.view.avatar.userID = message.authorID
                row.view.fill = message.isMine ? palette.myBubble : palette.fillArea
                row.view.ground = palette.bgRaised
                row.view.draw(Self.text(message.text, names: pane.names, palette: palette))
                row.view.spoken = { message.who(now: Date()) }
            }
            row.view.showRing(message.id == edited ? palette.solidBase : nil)
            kept[message.id] = row
        }
        rows = kept
        if let pointed, kept[pointed] == nil { self.pointed = nil }
        var lines: [String: ChatStatusView] = [:]
        for status in pane.statuses {
            let line = statusViews[status.id] ?? ChatStatusView(model: model)
            let isMine = status.agent.ownerID == model.me
            line.avatar.userID = status.agent.id
            line.fill = palette.fillArea
            line.ground = palette.bgRaised
            line.draw(status, mine: Agents.shared?.agents?.first { $0.id == status.id }, isMine: isMine, palette: palette, now: now)
            lines[status.id] = line
        }
        statusViews = lines
        let views = pane.messages.compactMap { kept[$0.id]?.view as ChatBubbleView? } + pane.statuses.compactMap { lines[$0.id] }
        if views != bubbles {
            let had = Set(bubbles.map(ObjectIdentifier.init))
            content.setViews(views, in: .top)
            for v in views where !had.contains(ObjectIdentifier(v)) {
                v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * Self.side).isActive = true
            }
        }
        places = ChatBubbles.places(pane.messages.map(\.authorID) + pane.statuses.map(\.id))
        for (i, view) in views.enumerated() {
            view.place(places[i], face: face)
            content.setCustomSpacing(places[i].isLast ? ChatBubbles.mac.gap : ChatBubbles.mac.joinedGap, after: view)
            // The run's face looks as its agent does: at work or not, wherever in the run it is.
            let status = pane.statuses.first { $0.id == view.avatar.userID && lines[$0.id] === views[run(of: i).upperBound] }
            view.avatar.agentTaskID = pane.listID
            if case .working(let until)? = status?.doing {
                view.avatar.agentStatus = .working
                view.avatar.agentLiveUntil = until
            } else {
                view.avatar.agentStatus = nil
                view.avatar.agentLiveUntil = nil
            }
        }
        fitBubbles()
        drawWho(now: now)
    }

    /// Where the faces are.
    var face = ChatBubbles.face
    /// The bubbles, from top to bottom, and where each is in its run.
    var bubbles: [ChatBubbleView] { content.arrangedSubviews.compactMap { $0 as? ChatBubbleView } }
    private var places: [ChatBubbles.Place] = []

    /// The bubbles of one run, by where one of them is.
    private func run(of index: Int) -> ClosedRange<Int> {
        var from = index, to = index
        while !places[from].isFirst { from -= 1 }
        while !places[to].isLast { to += 1 }
        return from...to
    }

    /// Each bubble is as wide as what's in it, and its corners go by how wide those it's joined to are.
    private func fitBubbles() {
        guard bounds.width > 0 else { return }
        let views = bubbles, most = ChatBubbles.maxWidth(chat: bounds.width)
        guard views.count == places.count else { return }
        let widths = views.map { $0.fit(most) }
        for (i, view) in views.enumerated() {
            view.setWidth(widths[i])
            view.corners = ChatBubbles.corners(width: widths[i], above: places[i].isFirst ? nil : widths[i - 1], below: places[i].isLast ? nil : widths[i + 1], ChatBubbles.mac)
        }
    }

    private func makeRow(_ message: ChatPane.Message) -> ChatMessageView {
        let view = ChatMessageView(model: model, isMine: message.isMine), id = message.id
        view.onPoint = { [weak self] pointing in self?.point(at: pointing ? id : nil, from: id) }
        view.text.onLink = { [weak self] in self?.open($0) ?? false }
        view.menuItems = { [weak self] in self?.menuItems(id) ?? [] }
        return view
    }

    /// A message's menu after Copy Text: your own, while you may write, can be changed or deleted; someone else's, reported.
    private func menuItems(_ id: String) -> [NSMenuItem] {
        guard let pane, let message = pane.messages.first(where: { $0.id == id }) else { return [] }
        if message.isMine {
            guard pane.canWrite else { return [] }
            return [ClosureMenuItem(title: String(localized: "Edit")) { [weak self] in self?.edit(message) },
                    ClosureMenuItem(title: String(localized: "Delete Message")) { [weak self] in self?.delete(id) }.drawnAsDanger(palette)]
        }
        let record = (try? model.store.fetch(MessageRecord.self, id: id)) ?? nil
        return ReportDialog.item(record.flatMap { ReportPrompt.message($0, store: model.store, me: model.me) }, model: model).map { [.separator(), $0] } ?? []
    }

    /// Its words go in the box, with the caret at their end.
    func edit(_ message: ChatPane.Message) {
        guard let pane, pane.canWrite else { return }
        model.editMessage(message, in: pane.listID)
        editingChanged()
    }

    @objc func stopEditingMessage() {
        guard let pane else { return }
        model.stopEditingMessage(in: pane.listID)
        editingChanged()
    }

    /// The box has other words now: drawn at once, to go on writing.
    private func editingChanged() {
        mentionTyping = nil
        mentionList.hide()
        redraw()
        takeKeys()
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    private func delete(_ id: String) {
        guard Prompt.confirm(String(localized: "Delete this message?"), message: "", button: String(localized: "Delete")) else { return }
        model.perform { try await $0.deleteMessage(id) }
    }

    /// The message under the pointer.
    private(set) var pointed: String?

    private func point(at id: String?, from: String) {
        // (Leaving one can be told after coming to the next.)
        guard id != nil || pointed == from else { return }
        pointed = id
        drawWho(now: Date())
    }

    /// Who wrote the message pointed at, and when, under the last bubble of its run.
    private func drawWho(now: Date) {
        let views = bubbles, row = pointed.flatMap { rows[$0] }
        let at = row.flatMap { row in views.firstIndex { $0 === row.view } }.map { run(of: $0).upperBound }
        // (Scrolling moves other messages under the pointer: only what changed is blurred again.)
        let changed = views.enumerated().filter { i, view in view.showWho(i == at ? row?.message.who(now: now) : nil, palette: palette) }.map(\.element)
        if floats, !changed.isEmpty { edges.redraw(changed) }
    }

    /// A message's text as a comment's, and who it names in the link colour.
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
        if let id = TaskLink.id(from: url.absoluteString) {
            if let openTask, let task = model.task(id) { openTask(task); return true }
            if openTask == nil, model.openFromChat(id) { return true }
        }
        if let window = window?.windowController as? MainWindowController ?? (NSApp.delegate as? AppDelegate)?.mainWindow { TaskLinks.open(url, in: window) }
        return true
    }

    // MARK: Nothing written yet

    /// What an empty chat shows, so that it's made again only when that changes.
    private struct Empty: Equatable { var pane: ChatPane, theme: String }
    private var drawnEmpty: Empty?

    private func drawEmpty(_ pane: ChatPane, palette: Palette) {
        empty.isHidden = !pane.isEmpty
        guard pane.isEmpty else { drawnEmpty = nil; return }
        let wanted = Empty(pane: pane, theme: palette.signature)
        guard wanted != drawnEmpty else { return }
        drawnEmpty = wanted
        let (title, words) = pane.emptyWords
        let heading = NSTextField(labelWithString: title), note = NSTextField(wrappingLabelWithString: words)
        heading.attributedStringValue = NSAttributedString(string: title, attributes: DetailLayout.attributes(palette.font(14, .semibold), line: 20, color: palette.fgPrimary, wraps: false))
        note.isSelectable = false
        note.attributedStringValue = NSAttributedString(string: words, attributes: DetailLayout.attributes(palette.font(13), line: 18, color: palette.fgSecondary))
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [heading, note]
        if pane.alone, pane.canWrite {
            views.append(ChatPill(String(localized: "Invite People"), icon: .icon("person.2", side: 16), palette: palette) { [weak self] _ in self?.share() })
        }
        empty.setViews(views, in: .top)
        empty.setCustomSpacing(2, after: heading)
        empty.setCustomSpacing(12, after: note)
        for v in views where v is ChatPill || v === note { v.widthAnchor.constraint(lessThanOrEqualTo: empty.widthAnchor).isActive = true }
    }

    // MARK: Scrolling

    var isAtEnd: Bool {
        guard !scroll.isHidden, content.frame.height > 0 else { return true }
        return scroll.contentView.bounds.maxY >= content.frame.height - 24
    }

    /// It's at its end, or was before its size changed: it's kept there (`sizeChanged`). Scrolled up, it isn't.
    private var showsEnd = true
    /// The messages' height and the room for them when that was last looked at.
    private var sizes: [CGFloat] = []

    /// The window, the box or what's written changed size.
    private func sizeChanged() {
        let was = sizes.first
        sizes = [content.frame.height, scroll.contentView.frame.height]
        scroll(to: showsEnd ? .greatestFiniteMagnitude : scroll.contentView.bounds.minY)
        if floats, was != sizes.first { onResize?() }
    }

    /// Scrolled. (A size that changes moves it too: that's not someone scrolling.)
    private func scrolled() {
        if sizes == [content.frame.height, scroll.contentView.frame.height] { showsEnd = isAtEnd; drawLatest() }
    }

    /// The ↓ shows while it's scrolled up.
    private func drawLatest() {
        guard floats else { return }
        if showsEnd { missed = false }
        let palette = palette
        latest.isHidden = showsEnd || pane?.isEmpty != false
        latest.glass = missed ? palette.solidBase : palette.surface(\.fillBase, alpha: 0.94)
        latest.ink = missed ? palette.onSolid : palette.ink(\.fgPrimary, on: \.fillBase, least: 4.5)
        placeBehind()
    }

    /// Behind the box and the round buttons the messages are blurred whole.
    private func placeBehind() {
        guard floats else { return }
        func at(_ view: NSView) -> NSRect { edges.convert(view.bounds, from: view) }
        let top = FloatingChatView.controls(edges.bounds.width).map { edges.isFlipped ? $0 : NSRect(x: $0.minX, y: edges.bounds.height - $0.maxY, width: $0.width, height: $0.height) }
        edges.behind = top.map { ($0.insetBy(dx: 0.5, dy: 0.5), 14) } + [(at(well).insetBy(dx: well.inset, dy: well.inset), well.radius)] + (latest.isHidden ? [] : [(at(latest).insetBy(dx: 0.5, dy: 0.5), 16)])
    }

    @objc func showLatest() {
        let end = NSPoint(x: 0, y: max(0, content.frame.height - scroll.contentView.bounds.height))
        guard Motion.animates(in: window), !Motion.reduced else { return scroll(to: end.y) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.standard
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scroll.contentView.animator().setBoundsOrigin(end)
        }
    }

    /// Floating: how tall it is with everything in it, as wide as it is now.
    var wantedHeight: CGFloat {
        layoutSubtreeIfNeeded()
        fitBox()
        layoutSubtreeIfNeeded()
        return pane?.isEmpty == true ? Self.floatingTop + Self.firstBelow + empty.fittingSize.height + Self.lastAbove + boxRoom : content.frame.height
    }

    /// The box, and what's over and under it.
    private var boxRoom: CGFloat { Self.boxAbove + wellHeight.constant + DetailLayout.cardPadding }

    /// The first unread message at the top; all read, the newest at the end.
    private func openAt(_ unread: String?) {
        layoutSubtreeIfNeeded()
        guard let unread, let view = rows[unread]?.view else { return scrollToEndNow() }
        scroll(to: view.convert(view.bounds, to: content).minY - (floats ? Self.floatingTop + Self.firstBelow : Self.headerBelow))
    }

    private func scrollToEndNow() {
        layoutSubtreeIfNeeded()
        scroll(to: .greatestFiniteMagnitude)
    }

    private func scroll(to y: CGFloat) {
        let limit = max(0, content.frame.height - scroll.contentView.bounds.height)
        let to = NSPoint(x: 0, y: min(max(0, y), limit))
        if scroll.contentView.bounds.origin != to {
            scroll.contentView.scroll(to: to)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        showsEnd = isAtEnd
        drawLatest()
    }

    // MARK: Read, heard, last seen

    /// Everything here is seen once it's in front of you.
    private func markRead(_ pane: ChatPane) {
        guard pane.firstUnread != nil, isLookedAt() else { return }
        let id = pane.listID
        guard markedThrough != pane.messages.last?.id else { return }
        markedThrough = pane.messages.last?.id
        model.perform { try await $0.markChatRead(list: id) }
        Notifications.shared.chatRead(id)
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
        well.fill = floats ? palette.surface(\.fillOver) : palette.fillArea
        field.draw(palette)
        field.names = pane.names
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        // Someone who can only view the list: the box is there, off, and says why.
        field.isEnabled = pane.canWrite
        let words = pane.canWrite ? String(localized: "Message \(pane.title)…") : String(localized: "You can only view this list")
        field.placeholderAttributedString = NSAttributedString(string: words, attributes: [
            .foregroundColor: !pane.canWrite ? palette.fgTertiary : floats ? palette.ink(\.detailActions, on: \.fillOver, least: 4.5) : palette.detailActions, .font: palette.font(14), .paragraphStyle: line])
        // Another list's, a message that's being changed, or one that couldn't be sent: what's written comes from the model.
        let draft = pane.canWrite ? model.chatDraft(pane.listID) : ""
        editing.isHidden = !isEditing
        editingLabel.attributedStringValue = NSAttributedString(string: String(localized: "Editing your message"), attributes: DetailLayout.attributes(
            palette.font(12), line: 16, color: palette.fgSecondary, wraps: false))
        editingIcon.contentTintColor = palette.fgSecondary
        stopEditing.contentTintColor = palette.fgSecondary
        if field.markdown != draft {
            field.markdown = draft
            // (A bare link in it is a title now: kept that way, or each drawing would write it again.)
            if pane.canWrite { model.setChatDraft(field.markdown, pane.listID) }
        }
        drawSend()
        fitBox()
    }

    /// A message of yours is being changed in the box.
    private var isEditing: Bool { pane.map { $0.canWrite && model.chatWriting($0.listID).edit != nil } ?? false }

    private func drawSend() {
        let palette = palette
        send.isHidden = field.stringValue.allSatisfy(\.isWhitespace)
        send.attributedTitle = NSAttributedString(string: isEditing ? String(localized: "Save") : String(localized: "Send"), attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)])
    }

    override func layout() {
        super.layout()
        fitBox()
        fitBubbles()
        placeBehind()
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
        let above = isEditing ? Self.editingHeight : 0
        if fieldTop.constant != pad + above || fieldBottom.constant != -pad { fieldTop.constant = pad + above; fieldBottom.constant = -pad }
        let wanted = min(max(DetailLayout.controls, height(text.isEmpty ? "X" : text) + 2 * pad), Self.maxHeight) + above
        if wellHeight.constant != wanted {
            wellHeight.constant = wanted
            if floats, pane?.isEmpty == true { onResize?() }
        }
        guard floats, edges.bottom != boxRoom else { return }
        edges.bottom = boxRoom
        content.edgeInsets = NSEdgeInsets(top: Self.floatingTop + Self.firstBelow, left: Self.side, bottom: Self.lastAbove + boxRoom, right: Self.side)
        scroll.scrollerInsets = NSEdgeInsets(top: Self.floatingTop, left: 0, bottom: boxRoom, right: 0)
    }

    /// The keys go to the box as the chat opens.
    func takeKeys() {
        guard pane?.canWrite == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !isHiddenOrHasHiddenAncestor, let window, field.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    /// Puts words in the box, to change or send.
    func write(_ text: String) {
        guard let pane else { return }
        model.setChatDraft(text, pane.listID)
        drawBox(pane, palette: palette)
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

    /// Send, or Save while a message is being changed.
    @objc func sendMessage() {
        mentionTyping = nil
        mentionList.hide()
        guard let pane, pane.canWrite else { return }
        model.setChatDraft(field.markdown, pane.listID)
        switch model.chatWriting(pane.listID).action {
        case .nothing: break
        case .send(let text):
            model.setChatDraft("", pane.listID)
            field.markdown = ""
            drawSend()
            fitBox()
            model.sendMessage(text, to: pane.listID)
        case .save(let id, let text): model.saveMessage(id, text, in: pane.listID)
        case .stop: stopEditingMessage()
        }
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
            + tasks.map { MentionList.Name(name: $0.title, task: $0.id) }, palette: palette)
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
        drawBox(pane, palette: palette)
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
        if escapes, isEditing { stopEditingMessage(); return true }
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

/// A capsule with words, 30 high (28 in a bubble): what to ask, who to add (with an icon or a face, 16 square, before the words).
final class ChatPill: NSButton {
    private let fill: NSColor
    private let height: CGFloat
    private let run: (NSView) -> Void

    init(_ words: String, icon: NSImage? = nil, height: CGFloat = 30, fill: NSColor? = nil, palette: Palette, _ run: @escaping (NSView) -> Void) {
        self.fill = fill ?? palette.fillArea
        self.height = height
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
        heightAnchor.constraint(equalToConstant: height).isActive = true
        target = self
        action = #selector(clicked)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 24 + (image.map { $0.size.width } ?? 0), height: height) }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        super.draw(dirtyRect)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    @objc private func clicked() { run(self) }
}

/// A floating chat's messages under its header and its box: blurred more the further under they are, with a veil of the
/// card's colour. It's drawn here (Core Image), from the messages as they are: the system's own soft edge
/// (`preferredScrollEdgeEffectStyle`) doesn't blur in a card inside a window (macOS 27.2).
final class ChatEdges: NSView {
    /// How much of the card's colour lies over the messages, and how far out it and the blur come in.
    static let veil = ColorSet.Colors.veil, soft = CGFloat(ColorSet.Colors.veilSoft)
    /// The blurs, one over the other: from none at the inner end, over each of these, to the last at the card's edge.
    /// Each is little stronger than the one before, so a line half way in doesn't look double.
    nonisolated static let radii: [CGFloat] = [0.5, 1, 2, 3.5, 6, 9, 13, 18]
    /// Where each is whole, as part of the way in: it gets stronger with the square of the distance.
    static let places = radii.map { ($0 / radii.last!).squareRoot() }
    /// And behind what lies over the messages: no letter is left, and their colours are a little stronger.
    nonisolated static let behind = (radius: 18.0, saturation: 1.5)
    nonisolated static let pad = (behind.radius * 2).rounded(.up)
    /// How far the edges go past the header and the box: they're whole at the middle of ⋯ and of the box. (They come in as
    /// messages go under them: at rest, the first and the last message are clear.)
    static let past = (top: soft - 24, bottom: soft - 24)

    private final class Edge: NSView {
        let atTop: Bool
        unowned let scroll: NSScrollView, pictures: Pictures
        var ground: NSColor = .clear { didSet { place() } }
        /// For each of the blurs the messages under it, which come in over the blur before, further out. The veil over them all.
        private let blurs = ChatEdges.radii.map { _ in (all: CALayer(), mask: CAGradientLayer()) }
        private let veil = CAGradientLayer()

        init(atTop: Bool, _ scroll: NSScrollView, _ pictures: Pictures) {
            self.atTop = atTop; self.scroll = scroll; self.pictures = pictures
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            for blur in blurs {
                blur.mask.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.cgColor]
                blur.all.mask = blur.mask
                blur.all.masksToBounds = true
                layer?.addSublayer(blur.all)
            }
            layer?.addSublayer(veil)
        }

        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// How much there is under it, 0...1: with the first message (or the last) at rest, nothing is, and there's no edge.
        private var strength: CGFloat {
            guard let messages = scroll.documentView else { return 0 }
            let shown = scroll.contentView.bounds
            let under: CGFloat = atTop ? shown.minY : messages.frame.height - shown.maxY
            return FloatingChat.step(0, 48, under)
        }

        /// The messages' pictures, where the messages are now.
        func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let strength = strength
            guard strength > 0, bounds.height > 0, let messages = scroll.documentView as? NSStackView else {
                for sub in layer?.sublayers ?? [] { sub.isHidden = true }
                return
            }
            /// This far out, as part of its height.
            func at(_ out: CGFloat) -> CGPoint { CGPoint(x: 0.5, y: atTop ? out / bounds.height : 1 - out / bounds.height) }
            let under = pictures.under(messages.convert(bounds.insetBy(dx: 0, dy: -Pictures.pad), from: self), in: messages)
            let way = ChatEdges.soft / strength
            for (k, blur) in blurs.enumerated() {
                // (Only as far as it's seen: where the next one is whole, it's under that.)
                let from = (k == 0 ? 0 : ChatEdges.places[k - 1] * way).rounded(.down), to = k + 1 < blurs.count ? min(bounds.height, (ChatEdges.places[k + 1] * way).rounded(.up)) : bounds.height
                blur.all.isHidden = from >= bounds.height
                guard !blur.all.isHidden else { continue }
                let part = CGRect(x: 0, y: atTop == isFlipped ? bounds.height - to : from, width: bounds.width, height: to - from)
                func at(_ out: CGFloat) -> CGPoint { CGPoint(x: 0.5, y: atTop ? (out - from) / part.height : 1 - (out - from) / part.height) }
                blur.all.frame = part
                blur.all.bounds = part
                blur.all.backgroundColor = ground.cgColor
                blur.mask.frame = part
                blur.mask.startPoint = at(k == 0 ? 0 : ChatEdges.places[k - 1] * way)
                blur.mask.endPoint = at(ChatEdges.places[k] * way)
                while (blur.all.sublayers?.count ?? 0) < under.count { blur.all.addSublayer(CALayer()) }
                for (i, l) in (blur.all.sublayers ?? []).enumerated() {
                    l.isHidden = i >= under.count
                    guard i < under.count else { l.contents = nil; continue }
                    l.contents = under[i].1[k]
                    l.frame = convert(under[i].0, from: messages).insetBy(dx: -Pictures.pad, dy: -Pictures.pad)
                }
            }
            veil.isHidden = false
            veil.frame = bounds
            let soft = min(1, ChatEdges.soft / bounds.height)
            veil.locations = (0..<5).map { NSNumber(value: soft * Double($0) / 4) } + [1]
            veil.startPoint = at(0)
            veil.endPoint = at(bounds.height)
            veil.colors = ChatEdges.veil.map { ground.withAlphaComponent($0 * strength).cgColor }
        }

        override func layout() { super.layout(); place() }
    }

    /// Each message blurred, with the room under it, once for each of the blurs, kept until it changes: a step of a scroll only
    /// puts them in their places. Those a scroll comes to next are made before it does, beside the main thread.
    private final class Pictures {
        /// The blur goes this far out around a message.
        static let pad = ChatEdges.pad
        /// The messages this far above and under what's shown are made ahead, and kept twice as far.
        private static let ahead = 1200.0
        private static let queue = DispatchQueue(label: "chat-edges", qos: .userInitiated, attributes: .concurrent)
        private var kept: [ObjectIdentifier: (at: NSRect, blurs: [IOSurface])] = [:]
        /// To be made again: shown as they were until they are, a moment later, so a sync doesn't hold up a scroll.
        private var old: Set<ObjectIdentifier> = []
        /// Being made, and since which change.
        private var making: [ObjectIdentifier: Int] = [:], change = 0

        func forget() { kept = [:]; old = []; making = [:] }
        func again() { old = Set(kept.keys); making = [:] }
        func again(_ rows: [NSView]) { for id in rows.map(ObjectIdentifier.init) { if kept[id] != nil { old.insert(id) }; making[id] = nil } }

        /// The messages here, from the top, each with the room under it.
        private func rows(_ rect: NSRect, in messages: NSStackView) -> [(row: NSView, id: ObjectIdentifier, part: NSRect)] {
            let rows = messages.arrangedSubviews
            var low = 0, high = rows.count
            while low < high { let mid = (low + high) / 2; if rows[mid].frame.maxY < rect.minY { low = mid + 1 } else { high = mid } }
            var found: [(NSView, ObjectIdentifier, NSRect)] = []
            // (The room under the one before can reach in here.)
            for i in max(0, low - 1)..<max(rows.count, max(0, low - 1)) {
                let row = rows[i].frame, end = i + 1 < rows.count ? rows[i + 1].frame.minY : messages.bounds.maxY
                let part = NSRect(x: 0, y: row.minY, width: messages.bounds.width, height: end - row.minY)
                if part.minY > rect.maxY { break }
                if part.height > 0, part.intersects(rect) { found.append((rows[i], ObjectIdentifier(rows[i]), part)) }
            }
            return found
        }

        func under(_ rect: NSRect, in messages: NSStackView) -> [(NSRect, [IOSurface])] {
            rows(rect, in: messages).compactMap { row, id, part in
                if let (at, blurs) = kept[id], at == part { return (part, blurs) }
                guard let picture = picture(part, of: messages, row), let blurs = Self.blurred(picture, part.size) else { return nil }
                kept[id] = (part, blurs)
                old.remove(id)
                making[id] = nil
                return (part, blurs)
            }
        }

        /// The next messages above and under what's shown, the nearest first. A few at a time: their pictures are taken here.
        func makeAhead(in edges: ChatEdges) {
            guard edges.window != nil, !edges.isHiddenOrHasHiddenAncestor, making.count < 6, let messages = edges.scroll.documentView as? NSStackView else { return }
            let shown = edges.scroll.contentView.bounds
            if kept.count > 24 {
                let near = Set(rows(shown.insetBy(dx: 0, dy: -2 * Self.ahead), in: messages).map(\.id))
                kept = kept.filter { near.contains($0.key) }
                old.formIntersection(near)
            }
            func far(_ part: NSRect) -> Double { max(part.minY - shown.maxY, shown.minY - part.maxY) }
            let next = rows(shown.insetBy(dx: 0, dy: -Self.ahead), in: messages).filter { (kept[$0.id]?.at != $0.part || old.contains($0.id)) && making[$0.id] == nil }
                .sorted { far($0.part) < far($1.part) }.prefix(2)
            for (row, id, part) in next {
                guard let picture = picture(part, of: messages, row) else { continue }
                change += 1
                let mine = change
                making[id] = mine
                Self.queue.async {
                    let blurs = Self.blurred(picture, part.size)
                    DispatchQueue.main.async { [weak self, weak edges] in
                        guard let self, making[id] == mine else { return }
                        making[id] = nil
                        guard let blurs else { return }
                        kept[id] = (part, blurs)
                        if old.remove(id) != nil { edges?.place() }
                        if let edges { makeAhead(in: edges) }
                    }
                }
            }
        }

        /// A message with the room under it, where who wrote it can be. (Of the message alone: from all of them, each was drawn.)
        private func picture(_ part: NSRect, of messages: NSView, _ row: NSView) -> CGImage? {
            let part = row.convert(part, from: messages)
            guard let rep = row.bitmapImageRepForCachingDisplay(in: part) else { return nil }
            row.cacheDisplay(in: part, to: rep)
            return rep.cgImage
        }

        /// A picture of this size in points, in each of the blurs, with `pad` around it.
        nonisolated private static func blurred(_ picture: CGImage, _ size: CGSize) -> [IOSurface]? {
            let fine = CGFloat(picture.width) / size.width
            guard let sharp = Pixels.of(picture, size, scale: fine), let small = fine == 1 ? sharp : Pixels.of(picture, size, scale: 1) else { return nil }
            // (The strong ones a point a pixel: as good, and quicker.)
            var blurs = ChatEdges.radii.map { $0 < 3 ? sharp.blurred($0 * fine * 0.6) : small.blurred($0 * 0.6) }
            blurs.append((blurs.last ?? nil)?.saturated(ChatEdges.behind.saturation))
            let images = blurs.compactMap { $0?.surface }
            return images.count == ChatEdges.radii.count + 1 ? images : nil
        }
    }

    /// A picture's pixels, with nothing around it. They're in memory the graphics card reads too: shown
    /// from a plain picture, they were copied and their colours converted on the main thread, as it scrolled.
    private nonisolated final class Pixels {
        let surface: IOSurface
        private let context: CGContext

        /// Empty, to be written once: `done()` when it is.
        private init?(_ width: Int, _ height: Int, _ space: CGColorSpace) {
            guard let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
            if let space = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
            surface.lock(seed: nil)
            guard let context = CGContext(data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { surface.unlock(seed: nil); return nil }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            self.surface = surface; self.context = context
        }

        private func done() -> Pixels { context.flush(); surface.unlock(seed: nil); return self }

        /// (In colours known by name: a screen's own are a file, read again for each picture shown.)
        static func of(_ picture: CGImage, _ size: CGSize, scale: CGFloat) -> Pixels? {
            let pad = ChatEdges.pad * scale, width = size.width * scale, height = size.height * scale
            guard let space = CGColorSpace(name: CGColorSpace.displayP3), let to = Pixels(Int((width + 2 * pad).rounded(.up)), Int((height + 2 * pad).rounded(.up)), space) else { return nil }
            to.context.interpolationQuality = .high
            to.context.draw(picture, in: CGRect(x: pad, y: CGFloat(to.context.height) - pad - height, width: width, height: height))
            return to.done()
        }

        private var buffer: vImage_Buffer { vImage_Buffer(data: context.data, height: vImagePixelCount(context.height), width: vImagePixelCount(context.width), rowBytes: context.bytesPerRow) }

        func blurred(_ sigma: CGFloat) -> Pixels? {
            guard let space = context.colorSpace, let to = Pixels(context.width, context.height, space) else { return nil }
            let reach = max(1, Int((sigma * 3).rounded(.up))), plain = (-reach...reach).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
            let all = plain.reduce(0, +), kernel = plain.map { $0 / all }
            var from = buffer, out = to.buffer
            let none: [UInt8] = [0, 0, 0, 0]
            // (Each colour by itself, and rounded: nothing gets darker.)
            guard vImageSepConvolve_ARGB8888(&from, &out, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count), 0, none, vImage_Flags(kvImageBackgroundColorFill)) == kvImageNoError else { return nil }
            return to.done()
        }

        /// Its colours this much stronger.
        func saturated(_ by: Double) -> Pixels? {
            guard let space = context.colorSpace, let to = Pixels(context.width, context.height, space) else { return nil }
            // (Blue, green, red, opacity: as they are in the picture.)
            let light = [0.0722, 0.7152, 0.2126]
            var matrix = [Int16](repeating: 0, count: 16)
            for i in 0..<3 { for o in 0..<3 { matrix[i * 4 + o] = Int16((4096 * ((1 - by) * light[i] + (i == o ? by : 0))).rounded()) } }
            matrix[15] = 4096
            var from = buffer, out = to.buffer
            guard vImageMatrixMultiply_ARGB8888(&from, &out, matrix, 4096, nil, [2048, 2048, 2048, 2048], vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
            return to.done()
        }
    }

    /// Behind what lies over the messages (the box, the round buttons): the last of the blurs, whole, under a little of the card's colour.
    private final class Behind: NSView {
        unowned let scroll: NSScrollView, pictures: Pictures
        var ground: NSColor = .clear { didSet { place() } }
        var shapes: [(NSRect, CGFloat)] = [] { didSet { if !shapes.elementsEqual(oldValue, by: ==) { place() } } }
        private let all = CALayer(), mask = CAShapeLayer(), veil = CALayer()

        init(_ scroll: NSScrollView, _ pictures: Pictures) {
            self.scroll = scroll; self.pictures = pictures
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.addSublayer(all)
            layer?.addSublayer(veil)
            layer?.mask = mask
        }

        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard let messages = scroll.documentView as? NSStackView else { return }
            let path = CGMutablePath()
            for (rect, radius) in shapes where rect.width > 0 && rect.height > 0 {
                let corner = min(radius, rect.width / 2, rect.height / 2)
                path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
            }
            mask.frame = bounds
            mask.path = path
            for l in [all, veil] { l.frame = bounds }
            all.backgroundColor = ground.cgColor
            veil.backgroundColor = ground.withAlphaComponent(ColorSet.Colors.surfaceVeil).cgColor
            var under: [(NSRect, [IOSurface])] = []
            for (rect, _) in shapes {
                for part in pictures.under(messages.convert(rect.insetBy(dx: -Pictures.pad, dy: -Pictures.pad), from: self), in: messages) where !under.contains(where: { $0.0 == part.0 }) { under.append(part) }
            }
            while (all.sublayers?.count ?? 0) < under.count { all.addSublayer(CALayer()) }
            for (i, l) in (all.sublayers ?? []).enumerated() {
                l.isHidden = i >= under.count
                guard i < under.count else { l.contents = nil; continue }
                l.contents = under[i].1.last
                l.frame = convert(under[i].0, from: messages).insetBy(dx: -Pictures.pad, dy: -Pictures.pad)
            }
        }

        override func layout() { super.layout(); place() }
    }

    private let scroll: NSScrollView
    private let pictures = Pictures()
    private let back: Behind
    /// What lies over the messages, and how round it is.
    var behind: [(NSRect, CGFloat)] { get { back.shapes } set { back.shapes = newValue } }
    private let over: Edge, under: Edge
    private lazy var height = under.heightAnchor.constraint(equalToConstant: 0)
    var ground: NSColor = .clear { didSet { if ground != oldValue { pictures.forget(); over.ground = ground; under.ground = ground; back.ground = ground } } }
    /// How much the box takes, with its room.
    var bottom: CGFloat { get { height.constant - Self.past.bottom } set { height.constant = newValue + Self.past.bottom } }

    init(_ scroll: NSScrollView) {
        self.scroll = scroll
        over = Edge(atTop: true, scroll, pictures); under = Edge(atTop: false, scroll, pictures); back = Behind(scroll, pictures)
        super.init(frame: .zero)
        for v in [scroll, over, under, back] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor)])
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            back.topAnchor.constraint(equalTo: topAnchor), back.bottomAnchor.constraint(equalTo: bottomAnchor),
            over.topAnchor.constraint(equalTo: topAnchor), under.bottomAnchor.constraint(equalTo: bottomAnchor),
            over.heightAnchor.constraint(equalToConstant: ListChatView.floatingTop + Self.past.top), height,
        ])
        // What's under them is another part of the messages, or the messages are others.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    /// The messages changed, or how they look.
    func redraw() { pictures.again(); moved() }
    /// Only these messages changed.
    func redraw(_ rows: [NSView]) { pictures.again(rows); moved() }
    private func place() { over.place(); under.place(); back.place() }
    @objc private func moved() {
        place()
        pictures.makeAhead(in: self)
    }
    override func layout() { super.layout(); moved() }

    /// Where the header's edge is, for the checks.
    var header: NSRect { over.frame }
    /// The edges, for the checks.
    var both: [NSView] { [over, under] }

    required init?(coder: NSCoder) { fatalError() }
}
