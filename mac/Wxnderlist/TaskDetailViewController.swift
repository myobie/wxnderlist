import AppKit
import UniformTypeIdentifiers
import WxCore

/// The right pane: one item in full (DetailLayout has its measures): the title with its
/// checkbox (or icon) and the star, When and Who, a file's or link's preview, related items,
/// the page, comments; the controls row (+, a comment, ⋯) pinned at the bottom.
final class TaskDetailViewController: NSViewController, NSTextFieldDelegate {
    let model: AppModel
    /// The theme the pane last drew with (drawTheme sets it before each redraw).
    var drawnPalette: Palette?
    let check = ThemeCheckbox()
    let titleField = DetailTitleField()
    /// The title's height: as many lines as it takes at the field's width (fitTitle).
    lazy var titleHeight = titleField.heightAnchor.constraint(equalToConstant: DetailLayout.titleLine)
    let star = StarButton()
    /// When and Who as pills on one line under the title (and the title's #tags after them).
    let whenChip = ChipButton(symbol: "calendar")
    let whoChip = ChipButton(symbol: "person")
    /// The list it's in, after When and Who, when it's open from a smart list or a search (WxCore ListPill).
    let listChip = ChipButton(symbol: "list.bullet")
    private lazy var listChipLeft = listChip.leadingAnchor.constraint(equalTo: titleField.leadingAnchor)
    private lazy var listChipTop = listChip.topAnchor.constraint(equalTo: chipsRow.topAnchor)
    private lazy var listChipWidth = listChip.widthAnchor.constraint(equalToConstant: ChipButton.height)
    private lazy var headerBottom = header.bottomAnchor.constraint(equalTo: chipsRow.bottomAnchor, constant: DetailLayout.pillsBottom)
    let chipsRow = NSStackView()
    /// The item's writing with its subtasks, files and links in place.
    let pageHost = NSStackView()
    var pageEditor: PageEditor?
    /// A window of its own (not the main window's pane): no card, the to-do fills the window.
    /// Set before the view loads.
    var fillsWindow = false
    /// A page beside lists open side by side (ListPagesViewController): no room around the card.
    var inPages = false {
        didSet {
            guard inPages != oldValue, isViewLoaded else { return }
            let inset = inPages ? 0 : DetailLayout.paneInset
            cardTop.constant = inset
            cardBottom.constant = -inset
            cardTrailing.constant = -inset
            drawTheme(model.palette)
            view.needsLayout = true
        }
    }
    /// It's about to be emptied: its to-do closed, and nothing opened instead.
    var willEmpty: (() -> Void)?
    private lazy var cardBottom = card.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    private lazy var cardTrailing = card.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    /// The card's top: up in the window's top row, or under the toolbar's own strip in full screen.
    var cardTop: NSLayoutConstraint!
    let commentsStack = NSStackView()
    let commentField = MessageField()
    let sendComment = NSButton(title: String(localized: "Send"), target: nil, action: nil)
    /// The bottom bar: +, the comment box, ⋯ (laid out by hand so + can shrink away
    /// smoothly while a comment is written, and ⋯ becomes ×; see `drawCommentFocus`).
    let commentRow = NSView()
    /// "@" and some letters in the comment: the people it could be, above the box (Tab or Return
    /// takes the first, a click any). WxCore's Mention.typing, offers and complete.
    let mentionList = MentionList()
    private var mentionTyping: Mention.Typing?
    let card = CardView()
    lazy var relatedView = RelatedView(model: model)
    let commentWell = FieldWell()
    /// The comment box's height: 40 for a line, growing with the text up to `maxCommentHeight`.
    lazy var commentWellHeight = commentWell.heightAnchor.constraint(equalToConstant: Self.commentBarHeight)
    /// The comment bar's height: the + and ⋯ squares and a one-line comment box.
    static let commentBarHeight: CGFloat = DetailLayout.controls
    /// The text field's padding in the comment box: a line of text centred in it.
    lazy var commentFieldTop = commentField.topAnchor.constraint(equalTo: commentWell.topAnchor, constant: 11)
    lazy var commentFieldBottom = commentField.bottomAnchor.constraint(equalTo: commentWell.bottomAnchor, constant: -11)
    /// The text runs up to Send while Send shows, else to the mic.
    lazy var commentFieldToSend = commentField.trailingAnchor.constraint(equalTo: sendComment.leadingAnchor, constant: -6)
    lazy var commentFieldToEnd = commentField.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -4)
    /// The + width and its gap to the box: 0 while a comment is being written.
    lazy var plusWidth = plusButton.widthAnchor.constraint(equalToConstant: Self.commentBarHeight)
    lazy var plusGap = commentWell.leadingAnchor.constraint(equalTo: plusButton.trailingAnchor, constant: Self.commentBarGap)
    lazy var optionsGap = optionsButton.leadingAnchor.constraint(equalTo: commentWell.trailingAnchor, constant: Self.commentBarGap)
    static let commentBarGap: CGFloat = DetailLayout.controlsGap
    /// Whether the bar is drawn for writing (+ away, ⋯ drawn as ×).
    var commentBarWriting = false
    /// Whether the click on ⋯ that's under way began on its × (the keys leave the
    /// box as the mouse goes down, so the bar may be drawn back before the button acts).
    var optionsClickCloses = false
    /// Watches clicks in the window (see `leaveCommentBox`).
    var clickWatch: Any?
    /// Watches the window's first responder (see `drawCommentFocus`).
    var focusWatch: NSKeyValueObservation?
    static let maxCommentHeight: CGFloat = 140
    let plusButton = GlassButton()
    let optionsButton = GlassButton()
    let content = FlippedStackView()
    /// The pane's scroll view (a different to-do starts at its top).
    let scroll = NSScrollView()
    var task: TaskRecord?
    var shownComments: [CommentContent] = []
    /// The title when editing began: only a change from it is written, and to
    /// the to-do being edited (not whatever is selected when editing ends).
    var titleBase: (taskID: String, title: String)?
    /// The title last drawn (what the field showed before editing began).
    var drawnTitle: String?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let L = DetailLayout.self
        // The title: 18/24 bold, wrapping, at the design's fixed line height (TitleFieldCell).
        titleField.cell = titleCell
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.isBordered = false
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.font = .systemFont(ofSize: L.titleSize, weight: .bold)
        titleField.delegate = self
        titleField.onTag = { [weak self] tag in
            guard let self else { return }
            NotificationCenter.default.post(name: .searchFor, object: self.model.windowModel, userInfo: ["query": tag])
        }
        titleField.focusRingType = .none
        // The whole title, on as many lines as it takes (rows show one line; the detail shows it all).
        titleField.lineBreakMode = .byWordWrapping
        titleField.usesSingleLineMode = false
        titleField.maximumNumberOfLines = 0
        titleField.cell?.wraps = true
        titleField.cell?.isScrollable = false
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleHeight.isActive = true
        check.side = L.checkSide
        check.target = self
        check.action = #selector(toggleCompleted(_:))
        star.isBordered = false
        star.setButtonType(.momentaryChange)
        star.imagePosition = .imageOnly
        star.imageScaling = .scaleNone
        star.target = self
        star.action = #selector(toggleStarred(_:))

        whenChip.target = self
        whenChip.action = #selector(showDuePlan(_:))
        whoChip.target = self
        whoChip.action = #selector(showAssignMenu(_:))
        listChip.target = self
        listChip.action = #selector(openItsList(_:))
        listChip.isHidden = true
        chipsRow.setViews([whenChip, whoChip], in: .leading)
        chipsRow.spacing = L.pillsGap
        chipsRow.setClippingResistancePriority(.init(200), for: .horizontal)
        pageHost.orientation = .vertical
        pageHost.alignment = .leading
        commentsStack.orientation = .vertical
        commentsStack.alignment = .leading
        commentsStack.spacing = L.commentGap
        commentField.placeholderString = String(localized: "Add a comment…")
        commentField.target = self
        commentField.action = #selector(addComment)
        commentField.isBordered = false
        commentField.drawsBackground = false
        commentField.focusRingType = .none
        commentField.font = .systemFont(ofSize: 14)
        commentField.delegate = self
        commentField.linkTitle = { [model] in model.store.linkTitle($0) }
        // It wraps and grows with what's typed (up to about six lines).
        commentField.cell?.wraps = true
        commentField.cell?.isScrollable = false
        commentField.usesSingleLineMode = false
        commentField.maximumNumberOfLines = 0
        commentField.lineBreakMode = .byWordWrapping
        // Return sends too; the button shows that it's needed (and when it'll work).
        sendComment.target = self
        sendComment.action = #selector(addComment)
        sendComment.isBordered = false
        sendComment.keyEquivalent = ""
        sendComment.isEnabled = false
        // The design's controls row: + (attach), the comment field, ⋯ (options).
        plusButton.image = NSImage.icon("plus", String(localized: "Add to this to-do"))
        plusButton.imagePosition = .imageOnly
        plusButton.target = self
        plusButton.action = #selector(showPlusMenu(_:))
        plusButton.toolTip = String(localized: "Add to this to-do")
        optionsButton.image = NSImage.icon("ellipsis", String(localized: "To-do options"))
        optionsButton.imagePosition = .imageOnly
        optionsButton.target = self
        optionsButton.action = #selector(optionsOrClose(_:))
        optionsButton.toolTip = String(localized: "To-do options")
        // + and ⋯: 40 squares rounded 10, the comment field 40 tall rounded 10 between them, 12 apart.
        for b in [plusButton, optionsButton] {
            b.isCircle = true
            b.cornerRadius = L.controlsRadius
            b.setContentHuggingPriority(.required, for: .vertical)
            b.setContentCompressionResistancePriority(.required, for: .vertical)
            b.heightAnchor.constraint(equalToConstant: Self.commentBarHeight).isActive = true
        }
        commentWell.radius = L.controlsRadius
        commentWell.field = commentField
        commentWell.inset = 0
        // The mic (dictation into the comment): shows while the pointer is over the field or you're writing in it.
        micButton.isBordered = false
        micButton.imagePosition = .imageOnly
        micButton.image = NSImage.icon("mic", String(localized: "Dictate"))
        micButton.toolTip = String(localized: "Dictate")
        micButton.target = self
        micButton.action = #selector(dictateComment)
        micButton.isHidden = true
        commentWell.onHover = { [weak self] inside in
            self?.commentHover = inside
            self?.drawMic()
        }
        // One line of text and Send are centred in the field. As the box grows (upward),
        // both keep that place: the text field's top and bottom keep the same padding,
        // so its last line stays where the first one was, and Send stays beside it.
        for v in [commentField, sendComment, micButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            commentWell.addSubview(v)
        }
        NSLayoutConstraint.activate([
            commentField.leadingAnchor.constraint(equalTo: commentWell.leadingAnchor, constant: L.commentFieldLeft),
            commentFieldTop,
            commentFieldBottom,
            sendComment.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -4),
            sendComment.centerYAnchor.constraint(equalTo: commentWell.bottomAnchor, constant: -Self.commentBarHeight / 2),
            micButton.trailingAnchor.constraint(equalTo: commentWell.trailingAnchor, constant: -L.commentFieldRight),
            micButton.centerYAnchor.constraint(equalTo: commentWell.bottomAnchor, constant: -Self.commentBarHeight / 2),
            micButton.widthAnchor.constraint(equalToConstant: 28),
            micButton.heightAnchor.constraint(equalToConstant: 28),
            commentWellHeight,
        ])
        sendComment.setContentCompressionResistancePriority(.required, for: .horizontal)
        for v in [plusButton, commentWell, optionsButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            commentRow.addSubview(v)
        }
        NSLayoutConstraint.activate([
            plusButton.leadingAnchor.constraint(equalTo: commentRow.leadingAnchor),
            plusWidth, plusGap, optionsGap,
            optionsButton.widthAnchor.constraint(equalToConstant: Self.commentBarHeight),
            optionsButton.trailingAnchor.constraint(equalTo: commentRow.trailingAnchor),
            // The box sets the bar's height; as it grows, + and ⋯ stay by its last line.
            commentWell.topAnchor.constraint(equalTo: commentRow.topAnchor),
            commentWell.bottomAnchor.constraint(equalTo: commentRow.bottomAnchor),
            plusButton.bottomAnchor.constraint(equalTo: commentRow.bottomAnchor),
            optionsButton.bottomAnchor.constraint(equalTo: commentRow.bottomAnchor),
        ])
        commentWell.setContentHuggingPriority(.defaultLow, for: .horizontal)
        commentField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // The scroll: one for the title, the item's preview, related items, the page and comments.
        // The title and When/Who stay at its top (the header, over it), so what scrolls goes under them.
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.onLayout = { [weak self] in
            self?.fitCommentsFold()
            self?.drawLatestComment()
        }
        content.edgeInsets = NSEdgeInsets(top: 0, left: L.cardPadding - 1, bottom: 8, right: L.cardPadding - 1)
        commentsRule.boxType = .custom
        commentsRule.borderWidth = 0
        commentsRule.titlePosition = .noTitle
        commentsBox.addSubview(commentsRule)
        commentsBox.addSubview(commentsStack)
        for v in [commentsRule, commentsStack] { v.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            commentsRule.topAnchor.constraint(equalTo: commentsBox.topAnchor, constant: L.commentsTop),
            commentsRule.leadingAnchor.constraint(equalTo: commentsBox.leadingAnchor),
            commentsRule.trailingAnchor.constraint(equalTo: commentsBox.trailingAnchor),
            commentsRule.heightAnchor.constraint(equalToConstant: 0.5),
            commentsStack.topAnchor.constraint(equalTo: commentsRule.bottomAnchor, constant: L.commentsRulePad),
            commentsStack.leadingAnchor.constraint(equalTo: commentsBox.leadingAnchor),
            commentsStack.trailingAnchor.constraint(equalTo: commentsBox.trailingAnchor),
            commentsStack.bottomAnchor.constraint(equalTo: commentsBox.bottomAnchor),
        ])
        content.setViews([headerRoom, itemPreview, relatedView, pageHost, commentsFold, commentsBox], in: .top)
        content.setCustomSpacing(L.previewBelow, after: itemPreview)
        content.setCustomSpacing(L.relatedBelow, after: relatedView)
        content.setCustomSpacing(L.pageBelow, after: pageHost)
        for v in content.views { v.translatesAutoresizingMaskIntoConstraints = false }
        itemPreview.isHidden = true

        // The header: the title (after a to-do's checkbox) and When/Who, on the card's colour.
        header.wantsLayer = true
        header.layer?.cornerRadius = L.cardRadius - 1
        // The top corners (the header is flipped: its top is its least y).
        header.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        for v in [check, titleField, chipsRow, listChip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }

        let scroll = self.scroll
        // The card already sits below the title bar: no automatic inset at the top.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawLatestComment() }
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = DropView()
        // Dropped anywhere on the detail: onto the page, at the cursor or the end.
        root.onDrop = { [weak self] pasteboard in
            guard let self, !showsChat, let page = pageEditor else { return false }
            return PageDrop.perform(pasteboard, on: page, at: nil)
        }
        // The title's height comes from the pane's width, so it's set before the pane lays out at it.
        root.beforeLayout = { [weak self] in
            self?.fitTitle()
            self?.fitListChip()
        }
        latestBubble.onClick = { [weak self] in self?.scrollToComments() }
        latestBubble.isHidden = true
        latestBubble.fade.isHidden = true
        for v in [card, scroll, header, commentRow, star, latestBubble.fade, latestBubble] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        root.addSubview(card)
        card.addSubview(scroll)
        card.addSubview(header)
        card.addSubview(latestBubble.fade)
        card.addSubview(latestBubble)
        card.addSubview(commentRow)
        card.addSubview(star)
        mentionList.onPick = { [weak self] name in self?.pickMention(name) }
        card.addSubview(mentionList)
        // Over all of it while the list's chat is open instead.
        chat.translatesAutoresizingMaskIntoConstraints = false
        chat.isHidden = true
        chat.onClose = { [weak self] in
            // (A window of its own stays: Esc only leaves the box.)
            if self?.fillsWindow == false { self?.model.chatOpen = false }
            self?.leaveToList()
        }
        card.addSubview(chat)
        NSLayoutConstraint.activate([
            chat.topAnchor.constraint(equalTo: card.topAnchor), chat.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            chat.leadingAnchor.constraint(equalTo: card.leadingAnchor), chat.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            mentionList.leadingAnchor.constraint(equalTo: commentWell.leadingAnchor),
            mentionList.trailingAnchor.constraint(lessThanOrEqualTo: commentRow.trailingAnchor),
            mentionList.bottomAnchor.constraint(equalTo: commentRow.topAnchor, constant: -6),
        ])
        cardTop = card.topAnchor.constraint(equalTo: root.topAnchor, constant: fillsWindow || inPages ? 0 : L.paneInset)
        view = root
        cardBottom.constant = fillsWindow || inPages ? 0 : -L.paneInset
        cardTrailing.constant = fillsWindow || inPages ? 0 : -L.paneInset
        let pad = L.cardPadding
        NSLayoutConstraint.activate([
            // 12 around the card (none on the left: it follows the list).
            cardTop,
            cardBottom,
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cardTrailing,
            // The scroll runs to the card's edges (inside its hairline), down to 10 above the controls.
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 1),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: commentRow.topAnchor, constant: -L.controlsAbove),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 1),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1),
            // The title block starts 12 down (the card's padding); its text 4 further, 38 in (6 with no
            // checkbox: `titleLeft`), 40 from the right.
            titleField.topAnchor.constraint(equalTo: card.topAnchor, constant: pad + L.titlePad),
            titleLeft,
            titleField.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -(pad + L.titleRight)),
            // A to-do's checkbox: 20 square at 6, 6 in the title block.
            check.widthAnchor.constraint(equalToConstant: L.checkSide),
            check.heightAnchor.constraint(equalToConstant: L.checkSide),
            check.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad + L.checkInset),
            check.topAnchor.constraint(equalTo: card.topAnchor, constant: pad + L.checkInset),
            // When and Who: 4 under the title block, where the title's text starts; 20 below them.
            chipsRow.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: L.titlePad + L.pillsTop),
            chipsRow.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            chipsRow.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -pad),
            headerBottom, listChipLeft, listChipTop, listChipWidth,
            // The scroll's content starts under the header (it scrolls under it).
            headerRoom.heightAnchor.constraint(equalTo: header.heightAnchor),
            // The controls: 12 from the card's sides and bottom.
            commentRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad),
            commentRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -pad),
            commentRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -pad),
            // The star: 24 × 51 from the card's top edge, 16 from its right. Its view is the ribbon's 26,
            // its right edge the button's (the plain star draws at its right, in the 24 button's place).
            star.topAnchor.constraint(equalTo: card.topAnchor),
            star.heightAnchor.constraint(equalToConstant: L.starHeight),
            star.widthAnchor.constraint(equalToConstant: L.ribbonWidth),
            star.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -L.ribbonRight),
            // The latest comment: over the controls, 10 above them, the page fading out above it.
            latestBubble.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad),
            latestBubble.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -pad),
            latestBubble.bottomAnchor.constraint(equalTo: commentRow.topAnchor, constant: -L.controlsAbove),
            latestBubble.fade.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            latestBubble.fade.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1),
            latestBubble.fade.topAnchor.constraint(equalTo: latestBubble.topAnchor, constant: -FadeView.height),
            latestBubble.fade.bottomAnchor.constraint(equalTo: latestBubble.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            commentsFoldHeight,
        ])
        let inner = -2 * (L.cardPadding - 1)
        for v in [headerRoom, commentsBox, commentsFold] {
            v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: inner).isActive = true
        }
        // Every block spans the content, from its left edge to its right: a preview, related rows,
        // the page (its subtasks, links and files), as the bubble and the controls do.
        itemPreview.widthAnchor.constraint(equalTo: content.widthAnchor, constant: inner).isActive = true
        itemPreviewLeft.isActive = true
        relatedView.widthAnchor.constraint(equalTo: content.widthAnchor, constant: inner).isActive = true
        // The page reaches `rowOut` past the content on each side, where its subtask rows reach
        // (its writing's container is inset by as much, so the writing starts at the content's edge).
        pageHost.widthAnchor.constraint(equalTo: content.widthAnchor, constant: inner + 2 * PageEmbedDrawing.rowOut).isActive = true
        relatedLeft.isActive = true
        pageLeft.isActive = true
    }

    /// The list's chat (ListChatView.swift).
    lazy var chat = ListChatView(model: model)
    var showsChat: Bool { !chat.isHidden }

    /// The chat while it's open. Closed with nothing opened instead, it stays as the pane slides away.
    func drawChat() {
        if let id = model.openChat, let pane = (try? model.store.chatPane(list: id)) ?? nil {
            placeChat(true)
            drawTheme(model.palette)
            chat.layer?.cornerRadius = card.radius
            chat.draw(pane)
        } else if !model.selectedTaskIDs.isEmpty {
            placeChat(false)
        }
    }

    /// What it covers is hidden, so that Tab and VoiceOver don't go there.
    private func placeChat(_ shown: Bool) {
        guard showsChat != shown else { return }
        chat.isHidden = !shown
        for v in [scroll, header, commentRow, star] as [NSView] { v.isHidden = shown }
        if shown { mentionList.hide() }
        drawLatestComment()
    }

    /// The scroll's room for the header (the title and pills sit over it).
    let headerRoom = NSView()
    /// The title and pills, pinned at the scroll's top (the design's sticky title). Flipped: what's in
    /// it is placed from its top, so the title and checkbox stay where they are as it grows a line.
    let header = FlippedView()
    /// The title's (and so the pills') left edge: after a to-do's checkbox, or where it would be.
    lazy var titleLeft = titleField.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: DetailLayout.cardPadding + DetailLayout.titleLeft)
    lazy var titleCell = TitleFieldCell(textCell: "")
    let micButton = NSButton()
    var commentHover = false
    /// A file's, photo's or link's preview, under the title.
    let itemPreview = ItemPreview()
    lazy var itemPreviewLeft = itemPreview.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: DetailLayout.cardPadding - 1)
    lazy var relatedLeft = relatedView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: DetailLayout.cardPadding - 1)
    lazy var pageLeft = pageHost.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: DetailLayout.cardPadding - 1 - PageEmbedDrawing.rowOut)
    /// The comments: a rule, then each comment.
    let commentsBox = NSView()
    let commentsRule = NSBox()
    /// Room that puts the comments just below the visible part of the scroll (only the newest
    /// one's bubble shows until you scroll to them).
    let commentsFold = NSView()
    lazy var commentsFoldHeight = commentsFold.heightAnchor.constraint(equalToConstant: 0)
    lazy var latestBubble = LatestCommentBubble(model: model)

    /// The title's text attributes: 18/24 bold in the text colour, in the middle of its line.
    func titleAttributes(_ palette: Palette) -> [NSAttributedString.Key: Any] {
        DetailLayout.attributes(palette.font(DetailLayout.titleSize, .bold), line: DetailLayout.titleLine, color: palette.fgPrimary)
    }

    /// Shows a title (not while it's being edited).
    func drawTitle(_ title: String) {
        let palette = model.palette
        titleCell.lineAttributes = titleAttributes(palette)
        let text = NSMutableAttributedString(string: title, attributes: titleCell.lineAttributes)
        Hashtags.highlight(text, color: palette.link)
        titleField.attributedStringValue = text
        drawnTitle = title
        fitTitle()
    }

    /// Colours and fonts from the theme (every redraw: a theme set elsewhere shows at once).
    func drawTheme(_ palette: Palette) {
        // The pane's own ground (as an inspector item it would get the system's material).
        view.wantsLayer = true
        view.layer?.backgroundColor = palette.bgBase.cgColor
        card.drawnTheme = palette.signature
        card.fill = palette.bgRaised
        // No border and no shadow: the card is only its colour on the pane's ground.
        card.border = .clear
        // Among lists side by side the pages round it (ListPages: the side by its list is cut).
        card.radius = fillsWindow || inPages ? 0 : DetailLayout.cardRadius
        card.shadowed = false
        if fillsWindow { view.layer?.backgroundColor = palette.bgRaised.cgColor }
        if inPages { view.layer?.backgroundColor = .clear }
        header.layer?.backgroundColor = palette.bgRaised.cgColor
        header.layer?.cornerRadius = fillsWindow || inPages ? 0 : DetailLayout.cardRadius - 1
        check.empty = palette.fillBase
        check.fill = palette.solidBase
        check.tick = palette.onSolid
        titleField.font = palette.font(DetailLayout.titleSize, .bold)
        titleField.textColor = palette.fgPrimary
        titleCell.lineAttributes = titleAttributes(palette)
        // While it's edited, the field's font and colour go to its editor as plain attributes (any
        // store change redraws this): its writing and what's typed next keep the shown line height.
        if let editor = titleField.currentEditor() { titleCell.setLineAttributes(editor) }
        var placeholder = titleAttributes(palette)
        placeholder[.foregroundColor] = palette.fgTertiary
        titleField.placeholderAttributedString = NSAttributedString(string: String(localized: "Title"), attributes: placeholder)
        commentWell.fill = palette.fillArea
        commentField.draw(palette)
        commentField.placeholderAttributedString = NSAttributedString(string: String(localized: "Add a comment…"), attributes: [.foregroundColor: palette.detailActions, .font: palette.font(14)])
        micButton.contentTintColor = palette.detailActions
        drawSend()
        for b in [plusButton, optionsButton] { b.glass = palette.fillArea; b.border = .clear; b.ink = palette.detailActions }
        commentsRule.fillColor = palette.borderSubtle
        drawnPalette = palette
    }

    /// The mic shows while the pointer is over the comment field or you're writing in it.
    func drawMic() {
        micButton.isHidden = !(commentHover || isWritingComment)
        if sendComment.superview != nil {
            commentFieldToEnd.isActive = false
            commentFieldToEnd = commentField.trailingAnchor.constraint(equalTo: micButton.isHidden ? commentWell.trailingAnchor : micButton.leadingAnchor,
                                                                       constant: micButton.isHidden ? -DetailLayout.commentFieldRight - 4 : -4)
            commentFieldToEnd.isActive = sendComment.isHidden
        }
    }

    /// The mic: system dictation into the comment field.
    @objc func dictateComment() {
        view.window?.makeFirstResponder(commentField)
        NSApp.perform(NSSelectorFromString("startDictation:"), with: nil)
    }

    /// Send in the primary colour when there's something to send.
    func drawSend() {
        let palette = drawnPalette ?? model.palette
        sendComment.isHidden = !sendComment.isEnabled
        if sendComment.superview != nil {
            commentFieldToEnd.isActive = false
            commentFieldToSend.isActive = !sendComment.isHidden
            commentFieldToEnd.isActive = sendComment.isHidden
        }
        sendComment.attributedTitle = NSAttributedString(string: String(localized: "Send"), attributes: [.foregroundColor: sendComment.isEnabled ? palette.buttons : palette.fgSecondary, .font: palette.font(13, .semibold)])
    }

    @objc func linkItem(_ sender: NSMenuItem) {
        guard let task, let other = sender.representedObject as? String else { return }
        let id = task.id
        model.perform { _ = try await $0.linkItems(id, other) }
    }

    @objc func turnIntoTodo() {
        guard let task else { return }
        let id = task.id
        model.perform { try await $0.setKind(id, .todo) }
    }

    @objc func turnIntoPage() {
        guard let task else { return }
        let id = task.id
        model.perform { try await $0.setKind(id, .page) }
    }

    @objc func openLink() {
        guard let url = task?.previewAddress.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func quickLookFiles() {
        guard let task else { return }
        QuickLooker.shared.show((try? model.store.files(forTask: task.id)) ?? [], model: model)
    }

    @objc func downloadFiles() {
        guard let task else { return }
        Downloads.save(FileDownloads.ready((try? model.store.files(forTask: task.id)) ?? []), model: model)
    }

    @objc func showInFinder() {
        guard let task, let file = try? model.store.files(forTask: task.id).first else { return }
        let engine = model.engine
        Task { @MainActor in
            if let url = try? await FileCache.shared.file(file, engine: engine) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    @objc func showPlusMenu(_ sender: NSButton) {
        let menu = NSMenu()
        // The item's own first (Attach files, Link an item); then a subtask or a link on the page,
        // where the cursor is (or at the end).
        menu.addItem(withTitle: String(localized: "Attach Files…"), action: #selector(attachFile), keyEquivalent: "").target = self
        // Link another item (WxCore's Store.linkCandidates, as the iPhone's sheet): in a
        // list that's yours alone, every list's (this one's first, each with its list);
        // in a shared one, this list's, then "Other lists" with what the others will see.
        if let task {
            let here = (try? model.store.linkCandidates(for: task.id)) ?? LinkCandidates(items: [], isPrivate: false, everywhere: false)
            let everywhere = here.everywhere ? here : ((try? model.store.linkCandidates(for: task.id, otherLists: true)) ?? here)
            if !everywhere.items.isEmpty {
                let item = NSMenuItem(title: String(localized: "Link an Item"), action: nil, keyEquivalent: "")
                let sub = NSMenu()
                func add(_ pair: (item: TaskRecord, list: ListRecord?), to menu: NSMenu) {
                    let title = pair.list.map { "\(pair.item.title) — \($0.displayName)" } ?? pair.item.title
                    let i = menu.addItem(withTitle: title, action: #selector(linkItem(_:)), keyEquivalent: "")
                    i.target = self
                    i.representedObject = pair.item.id
                }
                for pair in here.items.prefix(40) { add(pair, to: sub) }
                if !here.isPrivate {
                    let others = everywhere.items.filter { $0.list != nil }
                    if !others.isEmpty {
                        if !here.items.isEmpty { sub.addItem(.separator()) }
                        let more = NSMenuItem(title: String(localized: "Other lists"), action: nil, keyEquivalent: "")
                        let otherMenu = NSMenu()
                        otherMenu.addItem(Self.menuNote(String(localized: "People in this list who can't see the other list will see that there's a link, not what it's to.")))
                        otherMenu.addItem(.separator())
                        for pair in others.prefix(40) { add(pair, to: otherMenu) }
                        more.submenu = otherMenu
                        sub.addItem(more)
                    }
                }
                item.submenu = sub
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Subtask"), action: #selector(startSubtask), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Link…"), action: #selector(addLinkPrompt), keyEquivalent: "").target = self
        // While a comment is being written + and ⋯ step aside: the menu opens from the comment box.
        let anchor: NSView = sender.isHidden ? commentWell : sender
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }

    /// A menu line that only says something (greyed, does nothing).
    static func menuNote(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc func showOptionsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        // Who made it, and who ticked it (as the web's ⋯ shows): notes, not actions.
        if let task {
            var said = false
            if let creator = task.createdByID {
                menu.addItem(Self.menuNote(String(localized: "Created by \(model.userName(creator))")))
                said = true
            }
            if task.completed, let finisher = task.completedByID {
                menu.addItem(Self.menuNote(String(localized: "Completed by \(model.userName(finisher))")))
                said = true
            }
            if said { menu.addItem(.separator()) }
        }
        // The design's order: Quick Look, Open, Show in Finder (and Download), Turn into to-do, then History and Delete.
        let files = task.flatMap { try? model.store.files(forTask: $0.id) } ?? []
        if !files.isEmpty {
            let q = menu.addItem(withTitle: String(localized: "Quick Look"), action: #selector(quickLookFiles), keyEquivalent: " ")
            q.keyEquivalentModifierMask = []
            q.target = self
            menu.addItem(withTitle: String(localized: "Open"), action: #selector(openFirstFile), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Show in Finder"), action: #selector(showInFinder), keyEquivalent: "").target = self
            if let title = FileDownloads.menuTitle(files) {
                menu.addItem(withTitle: title, action: #selector(downloadFiles), keyEquivalent: "").target = self
            }
        } else if task?.previewAddress != nil {
            menu.addItem(withTitle: String(localized: "Open"), action: #selector(openLink), keyEquivalent: "").target = self
        }
        if let task, task.kind != .todo {
            menu.addItem(withTitle: String(localized: "Turn Into To-Do"), action: #selector(turnIntoTodo), keyEquivalent: "").target = self
        } else if let task, TaskRowState(task: task, pending: model.pendingCompletions).canTurnIntoPage {
            menu.addItem(withTitle: String(localized: "Turn Into Page"), action: #selector(turnIntoPage), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: String(localized: "Copy Link"), action: #selector(copyLink(_:)), keyEquivalent: "").target = self
        if let task, (try? model.store.pageMarkdown(taskID: task.id))?.isEmpty == false {
            menu.addItem(withTitle: String(localized: "Copy Page as Markdown"), action: #selector(copyPageAsMarkdown(_:)), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: String(localized: "History…"), action: #selector(showHistory(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Delete"), action: Selector(("deleteTasks:")), keyEquivalent: "").drawnAsDanger(model.palette))
        // While a comment is being written + and ⋯ step aside: the menu opens from the comment box.
        let anchor: NSView = sender.isHidden ? commentWell : sender
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(pagesChanged), name: .pagesDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .pendingCompletionsDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .taskSelectionDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(editTitle), name: .editTaskTitle, object: model)
        selectionChanged()
    }

    /// The preview under the title: a link's picture (the preview known for its address: the same
    /// address draws the same preview; fetched once when unknown, then the detail redraws), or a
    /// file item's own file (a photo itself, a document's first page). Nothing for the other kinds.
    func drawPreview(_ task: TaskRecord, own: FileRecord?) {
        let palette = model.palette
        let id = task.id
        // A link's, kept when it's turned into a to-do or a page.
        if let address = task.previewAddress {
            itemPreview.isHidden = false
            itemPreview.opensLink = true
            itemPreview.onClick = { [weak self] in self?.openLink() }
            itemPreview.toolTip = address
            let host = KindIcon.host(address) ?? address
            Task { @MainActor [weak self] in
                let known = await LinkPreviews.shared.cached(address)
                guard let self, self.task?.id == id else { return }
                let image = known?.image.flatMap { NSImage(contentsOf: $0) }
                image?.accessibilityDescription = "Preview: \(known?.preview.title ?? address)"
                let meta = [host, known?.preview.description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                self.itemPreview.draw(picture: image, document: nil, mark: image == nil ? host : nil, meta: meta, palette: palette)
                if known == nil {
                    _ = await LinkPreviews.shared.preview(address)
                    if self.task?.id == id, let task = self.model.task(id) { self.drawPreview(task, own: nil) }
                }
            }
            return
        }
        guard let own else {
            itemPreview.stop()
            itemPreview.isHidden = true
            itemPreview.onClick = nil
            return
        }
        itemPreview.isHidden = false
        itemPreview.opensLink = false
        let isVideo = Videos.isVideo(own)
        let still = isVideo ? videoStills[own.id] : nil
        // A video's frame plays it there; anything else shows in Quick Look.
        itemPreview.onClick = still?.picture != nil ? { [weak self] in self?.playOwnVideo(own) } : { [weak self] in self?.quickLookOwnFile() }
        itemPreview.toolTip = own.name
        let meta = own.name + " · " + ByteCountFormatter.string(fromByteCount: Int64(own.byteSize), countStyle: .file)
        let local = FileCache.shared.cachedFile(own)
        let picture = own.contentType.hasPrefix("image/") ? local.flatMap { NSImage(contentsOf: $0) } : still?.picture
        picture?.accessibilityDescription = "Preview: \(own.name)"
        let document = picture == nil ? documentPages[own.id] : nil
        itemPreview.draw(picture: picture, document: document, mark: nil, meta: meta, palette: palette,
                         video: isVideo ? (own.id, still?.length) : nil)
        // Not here yet, or a document's page not drawn yet: fetched once, then drawn again.
        if picture == nil, document == nil, own.state == "ready", !fetchingPreview.contains(own.id) {
            fetchingPreview.insert(own.id)
            let engine = model.engine
            Task { @MainActor [weak self] in
                guard let url = try? await FileCache.shared.file(own, engine: engine) else { return }
                if isVideo {
                    let still = await VideoStill.load(url)
                    if still.picture == nil {
                        // A video AVFoundation can't read: Quick Look's picture of it, as for documents.
                        ItemPreview.documentImage(url) { image in
                            self?.documentPages[own.id] = image
                            if self?.task?.id == id { self?.reload() }
                        }
                        return
                    }
                    self?.videoStills[own.id] = still
                    if self?.task?.id == id { self?.reload() }
                } else if own.contentType.hasPrefix("image/") {
                    if self?.task?.id == id { self?.reload() }
                } else {
                    ItemPreview.documentImage(url) { image in
                        self?.documentPages[own.id] = image
                        if self?.task?.id == id { self?.reload() }
                    }
                }
            }
        }
    }

    /// Documents' first pages, by file id (drawn once per file).
    var documentPages: [String: NSImage] = [:]
    /// Videos' frames and lengths, by file id (read once per file).
    var videoStills: [String: VideoStill] = [:]

    /// Plays a file item's own video in its preview.
    func playOwnVideo(_ file: FileRecord) {
        let engine = model.engine
        let id = task?.id
        Task { @MainActor [weak self] in
            guard let url = try? await FileCache.shared.file(file, engine: engine), let self, self.task?.id == id else { return }
            self.itemPreview.play(url, id: file.id)
        }
    }
    var fetchingPreview = Set<String>()

    @objc func selectionChanged() {
        if model.selectedTaskIDs.first != task?.id {
            // Finish a title edit first: it's written to the to-do it was made on.
            if titleField.currentEditor() != nil { view.window?.makeFirstResponder(nil) }
            if !model.showsDetail { willEmpty?() }
            closePage()
            itemPreview.stop()
            shownComments = []
            task = nil
            reload()
            // Another to-do starts at its top (not where the last one was scrolled to).
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        }
        reload()
    }

    @objc func reload() {
        drawChat()
        guard model.selectedTaskIDs.count == 1, let task = model.task(model.selectedTaskIDs[0]) else { return }
        self.task = task
        let palette = model.palette
        // The same state as the row (a tick shows here too during the pause).
        let state = TaskRowState(task: task, pending: model.pendingCompletions)
        check.state = state.checked ? .on : .off
        check.animate(from: state.completing ? model.actionStarts.start(.check(task.id)) : nil)
        check.toolTip = state.actionTitle
        sendComment.isEnabled = !commentField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        drawTheme(palette)
        // Per kind: only to-dos have a checkbox; a page's, link's or file's title and pills take its room.
        // (Before the title is drawn: its height is measured at the width this leaves it.)
        check.isHidden = task.kind != .todo
        titleLeft.constant = DetailLayout.cardPadding + DetailDesign.titleInset(for: task.kind)
        if titleField.currentEditor() == nil { drawTitle(task.title) }
        // The star: a ribbon hanging from the card's top edge, or a plain star level with the title.
        star.image = task.starred
            ? StarImage.detailRibbon(palette.ribbon, star: palette.onRibbon)
            : StarImage.detailPlain(palette.fillBase)
        star.toolTip = task.starred ? String(localized: "Unstar") : String(localized: "Star")
        star.animate(from: task.starred ? model.starStart(task.id) : nil) { frame in
            StarImage.detailRibbon(palette.ribbon, star: palette.onRibbon, motion: frame)
        }

        let reminder = (try? model.store.reminder(forTask: task.id)) ?? nil
        let remindAt = reminder.flatMap { ReminderRule.effectiveDate($0, due: task.dueDate) }
        let summary = DueLabel.summary(due: task.dueDate, reminder: remindAt, repeats: task.recurrenceType != nil, today: Store.localDate())

        relatedView.reload(taskID: task.id, palette: palette)
        // A file item: its file above the page (the page doesn't draw it again), as on the iPhone and the web.
        let own = (try? model.store.ownFile(of: task)) ?? nil
        drawPreview(task, own: own)
        pageHiding = own.map { [$0.id.lowercased()] } ?? []
        // When and Who. (No row of #tags: they're links in the title, where they are.)
        whenChip.set(summary ?? String(localized: "When"), isSet: summary != nil,
                     warning: task.dueDate.map { $0 < Store.localDate() && !task.completed } ?? false, palette: palette)
        whoChip.set(task.assigneeID.map { $0 == model.me ? String(localized: "Me") : model.userName($0) } ?? String(localized: "Who"),
                    isSet: task.assigneeID != nil, warning: false, palette: palette, avatar: task.assigneeID.map { (model, $0) },
                    member: task.assigneeID.flatMap { $0 == model.me ? nil : model.member($0) })
        drawListChip(task, palette: palette)
        reloadPage(task)
        reloadComments(task)
    }

    private func drawListChip(_ task: TaskRecord, palette: Palette) {
        let under: String? = if case .list(let id)? = model.selection { id } else { nil }
        let list = ListPill.shows(itemList: task.listID, under: under, open: model.selection != nil) ? model.list(task.listID) : nil
        listChip.isHidden = list == nil
        if let list {
            listChip.set(list.displayName, isSet: false, warning: false, palette: palette)
            let what = String(localized: "Open the list \(list.displayName)")
            listChip.setAccessibilityTitle(what)
            listChip.toolTip = what
        }
        fitListChip()
    }

    /// Beside When and Who, cut short if it has to be, or under them when there's hardly room. They never move for it.
    private func fitListChip() {
        let L = DetailLayout.self
        let room = cardWidth - titleLeft.constant - L.cardPadding
        guard room > 0 else { return }
        let pills = min(room, whenChip.intrinsicContentSize.width + L.pillsGap + whoChip.intrinsicContentSize.width)
        let at = ListPill.place(pills: pills, natural: listChip.intrinsicContentSize.width, width: room, gap: L.pillsGap, least: ListPill.leastOnMac)
        let down = ChipButton.height + L.pillsGap
        func set(_ c: NSLayoutConstraint, _ to: CGFloat) { if c.constant != to { c.constant = to } }
        set(listChipWidth, at.width)
        set(listChipLeft, at.below ? 0 : pills + L.pillsGap)
        set(listChipTop, at.below ? down : 0)
        set(headerBottom, L.pillsBottom + (at.below && !listChip.isHidden ? down : 0))
    }

    /// Goes to the item's list, the item still open.
    @objc func openItsList(_ sender: Any?) {
        guard let task else { return }
        model.go(to: .list(task.listID)).open(task.id, in: task.listID)
    }

    /// Only pages' writing changed: nothing else here shows it.
    @objc func pagesChanged() { pageEditor?.pagesChanged() }

    /// The page for this to-do: kept while it's open (it holds what's being typed), drawn from the store.
    func reloadPage(_ task: TaskRecord) {
        if pageEditor?.taskID != task.id {
            closePage()
            let editor = PageEditor(model: model, taskID: task.id)
            pageEditor = editor
            pageHost.setViews([editor], in: .top)
            editor.widthAnchor.constraint(equalTo: pageHost.widthAnchor).isActive = true
        }
        pageEditor?.hiding = pageHiding
        pageEditor?.refresh()
    }

    /// What the page leaves out (a file item's own file, shown above it).
    private var pageHiding: Set<String> = []

    /// A file item's own file in Quick Look.
    @objc func quickLookOwnFile() {
        guard let task, let file = (try? model.store.ownFile(of: task)) ?? nil else { return }
        QuickLooker.shared.show([file], model: model)
    }

    func closePage() {
        guard let editor = pageEditor else { return }
        editor.close()
        pageEditor = nil
        pageHost.setViews([], in: .top)
    }

    /// + ▸ Subtask on the page: a subtask line to type its title into.
    @objc func startSubtask() { pageEditor?.startSubtask() }

    /// A click on the card below where the page starts, on nothing that takes
    /// it (past the writing, beside it): writing starts at the page's end.
    override func mouseDown(with event: NSEvent) {
        guard !showsChat, let page = pageEditor, page.window != nil else { return super.mouseDown(with: event) }
        let top = page.convert(page.bounds, to: nil).maxY
        let inScroll = scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
        guard inScroll, event.locationInWindow.y <= top + 4 else { return super.mouseDown(with: event) }
        page.focusEnd()
    }

    /// + ▸ Add Link…: an address (the clipboard's, when it holds one), then the page fills it in.
    @objc func addLinkPrompt() {
        let clip = TaskLinks.pasteboard.string(forType: .string).flatMap { LinkRecord.isAddress($0) ? $0 : nil } ?? ""
        guard let text = Prompt.text(String(localized: "Add Link"), message: String(localized: "A web page, an email (drag it from Mail) or any address."),
                                     placeholder: "https://…", initial: clip) else { return }
        addLink(text)
    }

    /// Adds a link to the open to-do (a bare "example.com" gets https://).
    func addLink(_ text: String, title: String? = nil) {
        guard let task else { return }
        if let pageEditor, pageEditor.taskID == task.id { pageEditor.embedLink(text, title: title) }
    }

    /// Each comment as it's drawn: who (a name that arrives later redraws it)
    /// and when ("just now", never in the future; it changes once a minute).
    func commentContents(_ task: TaskRecord, now: Date = Date()) -> [CommentContent] {
        ((try? model.store.comments(forTask: task.id)) ?? []).map { c in
            CommentContent(comment: c, author: model.member(c.authorID).name, authorOwner: model.member(c.authorID).owner, isMine: c.authorID == model.me,
                           time: UUIDv7.date(of: c.id).map { RelativeTime.text($0, now: now) } ?? "", text: model.store.titled(c.text))
        }
    }

    func reloadComments(_ task: TaskRecord) {
        let contents = commentContents(task)
        let palette = model.palette
        defer { drawLatestComment() }
        guard contents != shownComments || palette.signature != shownCommentsTheme || (commentsStack.views.isEmpty && !contents.isEmpty) else {
            commentsBox.isHidden = contents.isEmpty
            return
        }
        shownComments = contents
        shownCommentsTheme = palette.signature
        commentsStack.setViews(contents.map { content in
            let c = content.comment
            // The comment, then "who · when" ("You" for your own).
            let row = CommentView(model: model)
            row.avatar.userID = c.authorID
            row.text.attributedStringValue = CommentView.text(content.text, palette: palette)
            row.report = ReportPrompt.comment(c, store: model.store, me: model.me)
            let who = (content.isMine ? String(localized: "You") : content.author)
            let owner = content.isMine ? nil : content.authorOwner
            row.meta.attributedStringValue = CommentView.meta(who, owner: owner, [content.time, c.editedAt != nil ? String(localized: "edited") : ""], palette: palette)
            // Right-click (CommentView.contextMenu): Copy Text; your own: Edit and Delete.
            if c.authorID == model.me {
                let id = c.id
                row.edit = { [weak self] in self?.editComment(id) }
                row.delete = { [weak self] in self?.deleteComment(id) }
            }
            return row
        }, in: .top)
        for v in commentsStack.views { v.widthAnchor.constraint(equalTo: commentsStack.widthAnchor).isActive = true }
        commentsBox.isHidden = contents.isEmpty
        scrollToSentComment()
        // Opening a to-do marks everything about it seen (markRead writes only when there's something new).
        let id = task.id
        if let latest = try? model.store.latestActivity(onTask: id), latest > markedThrough[id, default: .distantPast] {
            markedThrough[id] = Date()
            model.perform { try await $0.markRead(task: id) }
        }
    }

    var shownCommentsTheme: String?

    /// Room above the comments so they start just below what the scroll shows (the design's
    /// fold): only the newest one's bubble shows until you scroll down to them.
    func fitCommentsFold() {
        guard !commentsBox.isHidden else {
            if commentsFoldHeight.constant != 0 { commentsFoldHeight.constant = 0 }
            return
        }
        let above = commentsFold.frame.minY
        let wanted = max(0, (scroll.contentView.bounds.height - above).rounded())
        if abs(commentsFoldHeight.constant - wanted) > 0.5 { commentsFoldHeight.constant = wanted }
    }

    /// Whether the comments are out of view (below what the scroll shows).
    var commentsOutOfView: Bool {
        guard !commentsBox.isHidden, let first = commentsStack.views.first else { return false }
        let top = first.convert(first.bounds, to: scroll.contentView).minY
        return top >= scroll.contentView.bounds.maxY - 4
    }

    /// The newest comment's bubble over the controls, while the comments are out of view.
    func drawLatestComment() {
        guard !showsChat, let latest = shownComments.last, commentsOutOfView else {
            latestBubble.isHidden = true
            latestBubble.fade.isHidden = true
            return
        }
        latestBubble.draw(latest, more: shownComments.count - 1, palette: model.palette)
        latestBubble.isHidden = false
        latestBubble.fade.isHidden = false
    }

    /// The bubble's click: the comments, scrolled into view under the title and pills.
    func scrollToComments() {
        view.layoutSubtreeIfNeeded()
        let target = max(0, commentsBox.frame.minY - header.frame.height + DetailLayout.commentsTop)
        let limit = max(0, content.frame.height - scroll.contentView.bounds.height)
        let point = NSPoint(x: 0, y: min(target, limit))
        if Motion.reduced || Checks.running {
            scroll.contentView.scroll(to: point)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.standard
                scroll.contentView.animator().setBoundsOrigin(point)
            }
        }
        scroll.reflectScrolledClipView(scroll.contentView)
        drawLatestComment()
    }

    /// What this pane has already asked to mark read (redraws don't ask again).
    var markedThrough: [String: Date] = [:]

    static func format(reminder iso: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return iso }
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    // MARK: Edits


    @objc func editTitle() { view.window?.makeFirstResponder(titleField) }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === titleField, let task else { return }
        // What was shown before the first key (the field already holds that key by now).
        titleBase = (task.id, drawnTitle ?? task.title)
        // (Edited at the line height and baseline it's shown at from the click on: TitleFieldCell.)
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === commentField {
            commentField.typed()
            sendComment.isEnabled = !commentField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
            drawSend()
            fitCommentBox()
            drawMentions()
        }
        // The title grows (or shrinks) a line at a time as you type, in the same frame as the key
        // (laid out later, the editor would scroll for a frame to show a line it has no room for).
        // What's typed takes the shown attributes too: the editor is plain text and keeps only the font in
        // its typing attributes, so each typed letter would sit 1 lower (without the baseline offset) until Return.
        if (obj.object as? NSTextField) === titleField {
            if let editor = titleField.currentEditor() { titleCell.setLineAttributes(editor) }
            fitTitle(now: true)
        }
    }

    /// Writes the title only if it was changed from what editing began with,
    /// to the to-do it was edited on, and shows it. Otherwise shows the stored
    /// title, so a blank or unchanged field never hides the real one (or
    /// reverts a remote rename). Not the stored title after a write: the write lands later, and
    /// drawing the old one would leave it showing (Return keeps the field editing, so the store's
    /// change doesn't redraw it).
    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === titleField else { return }
        let base = titleBase
        titleBase = nil
        // A line break at either end is trimmed like a space (shown, it would be an empty line).
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base, !title.isEmpty, title != base.title.trimmingCharacters(in: .whitespacesAndNewlines) else {
            if let task = model.task(task?.id ?? "") { drawTitle(task.title) }
            return
        }
        let id = base.taskID
        if task?.id == id { drawTitle(title) }
        model.perform { try await $0.updateTask(id) { $0.title = title } }
    }

    /// ⋯ ▸ Copy Link: this to-do's wx://task/<id> (TaskLinks).
    @objc func copyLink(_ sender: Any?) {
        guard let task else { return }
        TaskLinks.copy([task], model: model)
    }

    /// ⋯ ▸ Copy Page as Markdown: the page's writing, subtasks and links (PageText.markdown).
    /// Pasted on a page, it becomes the same blocks again.
    @objc func copyPageAsMarkdown(_ sender: Any?) {
        guard let task, let text = try? model.store.pageMarkdown(taskID: task.id), !text.isEmpty else { return }
        TaskLinks.pasteboard.clearContents()
        TaskLinks.pasteboard.setString(text, forType: .string)
    }

    @objc func showHistory(_ sender: Any?) {
        guard let task else { return }
        HistoryWindowController.show(model: model, .task(task.id), title: task.title)
    }

    /// The same as the row's checkbox: tick (written after the pause), untick, or reopen.
    @objc func toggleCompleted(_ sender: Any?) {
        guard let task = task.flatMap({ model.task($0.id) }) else { return }
        if model.tapComplete(task, pause: Motion.completionPause, undo: view.window?.undoManager) == .complete { Sounds.play(.complete) }
        reload()
    }

    @objc func toggleStarred(_ sender: Any?) {
        guard let task else { return }
        let (id, value) = (task.id, !task.starred)
        model.changeStars([id], to: value, undo: view.window?.undoManager)
    }

    func setDue(_ due: String?) {
        guard let id = task?.id else { return }
        model.perform { try await $0.updateTask(id) { $0.dueDate = due } }
    }

    @objc func showDuePlan(_ sender: NSButton) {
        guard let task else { return }
        DueDatePopover.show(relativeTo: sender, model: model, taskID: task.id)
    }


    /// Who a to-do in this list can be assigned to: you, then the list's people
    /// (`Store.people(inList:)`). `name` on one line ("Claude (Ann)", for a menu); `member` as drawn
    /// (an agent's with whose it is after it, dimmer: MemberName).
    static func assignable(inList listID: String, model: AppModel) -> [(id: String, name: String, member: MemberName)] {
        let choices = (try? model.store.people(inList: listID)) ?? []
        let people = [model.me] + choices.filter { $0 != model.me }
        return people.map { id in
            if id == model.me { let me = MemberName(name: String(localized: "Me"), isAgent: false, ownerName: nil); return (id, me.plain, me) }
            // One of mine not synced yet: mine, so I'm its owner.
            let member = model.store.memberName(id) ?? Agents.shared?.agents?.first { $0.id == id }.map {
                MemberName(name: $0.name, isAgent: true, ownerName: model.store.memberName(model.me)?.name)
            } ?? model.member(id)
            return (id, member.plain, member)
        }
    }

    /// You, the list's people and its agents; with only you, a pointer to sharing.
    @objc func showAssignMenu(_ sender: NSButton) {
        guard let task else { return }
        AssignPopover.show(relativeTo: sender, model: model, taskID: task.id)
    }
    @objc func openFirstFile() {
        guard let task, let file = try? model.store.files(forTask: task.id).first else { return }
        let engine = model.engine
        Task { @MainActor in if let url = try? await FileCache.shared.file(file, engine: engine) { NSWorkspace.shared.open(url) } }
    }



    func editComment(_ id: String) {
        guard let c = shownComments.first(where: { $0.id == id })?.comment,
            let text = Prompt.text(String(localized: "Edit Comment"), message: "", initial: c.text), text != c.text
        else { return }
        model.perform { try await $0.editComment(id, text: text) }
    }

    func deleteComment(_ id: String) {
        guard Prompt.confirm(String(localized: "Delete this comment?"), message: "", button: String(localized: "Delete")) else { return }
        model.perform { try await $0.deleteComment(id) }
    }

    /// The people the comment's "@…" at the caret could be, as a list above the box.
    func drawMentions() {
        let typing = task.flatMap { _ in Mention.typing(commentField.stringValue, caret: commentField.caret) }
        let all = (task.flatMap { try? model.store.mentionNames(inList: $0.listID, me: model.me) }) ?? []
        let names = typing.map { t in Mention.offers(t.query, names: all).prefix(6).map { all[$0] } } ?? []
        // In a list with no agents: one of mine, or making one.
        let offers = typing.flatMap { t in task.flatMap { Agents.offers(inList: $0.listID, model: model) }?.typed(t.query) } ?? []
        let tasks = typing.flatMap { t in task.flatMap { try? model.store.taskOffers(t.query, inList: $0.listID, names: all, except: $0.id) } } ?? []
        mentionTyping = names.isEmpty && offers.isEmpty && tasks.isEmpty ? nil : typing
        let members = (task.flatMap { try? model.store.mentionMembers(inList: $0.listID, me: model.me) }) ?? [:]
        mentionList.show(names.map { MentionList.Name(name: $0, owner: members[$0]?.owner, spoken: members[$0]?.spoken) }
            + offers.map { MentionList.Name(name: $0.title, offer: $0) }
            + tasks.map { MentionList.Name(name: $0.title, task: $0.id) }, palette: model.palette)
    }

    func pickMention(_ name: MentionList.Name) {
        guard let typing = mentionTyping else { return }
        if let offer = name.offer, let task {
            mentionTyping = nil
            mentionList.hide()
            Agents.pick(offer, inList: task.listID, then: .mention(typing), model: model) { [weak self] agent in
                if self?.task?.id == task.id { self?.writeMention(agent, at: typing) }
            }
            return
        }
        if let id = name.task {
            commentField.put(id, title: name.name, at: typing)
            wroteMention()
            return
        }
        writeMention(name.name, at: typing)
    }

    func writeMention(_ name: String, at typing: Mention.Typing) {
        commentField.write(name, at: typing)
        wroteMention()
    }

    private func wroteMention() {
        if commentField.currentEditor() == nil { view.window?.makeFirstResponder(commentField) }
        mentionTyping = nil
        mentionList.hide()
        sendComment.isEnabled = true
        drawSend()
        fitCommentBox()
    }

    @objc func addComment() {
        mentionTyping = nil
        mentionList.hide()
        let text = commentField.markdown.trimmingCharacters(in: .whitespaces)
        guard let id = task?.id, !text.isEmpty else { return }
        commentField.markdown = ""
        sendComment.isEnabled = false
        drawSend()
        // When it's drawn (the store tells the detail), the whole new comment scrolls into view.
        sentComment = (id, text)
        model.perform { _ = try await $0.addComment(to: id, text: text) }
        fitCommentBox()
    }

    /// A comment just sent from here (its to-do and text): scrolled into view once it's drawn.
    var sentComment: (taskID: String, text: String)?

    /// The sent comment, once it's drawn: scrolled so all of it shows above the controls
    /// (its top below the title and pills when it's taller than the room), as the iPhone does.
    func scrollToSentComment() {
        guard let sent = sentComment, sent.taskID == task?.id,
              let i = shownComments.lastIndex(where: { $0.isMine && $0.comment.text == sent.text }),
              i < commentsStack.views.count else { return }
        sentComment = nil
        fitCommentsFold()
        view.layoutSubtreeIfNeeded()
        let row = commentsStack.views[i]
        let r = row.convert(row.bounds, to: content)
        let room = scroll.contentView.bounds.height
        let limit = max(0, content.frame.height - room)
        let bottom = r.maxY + DetailLayout.commentsTop - room
        let top = r.minY - header.frame.height - DetailLayout.commentsTop
        // Its bottom at the bottom of the room; taller than the room, its top under the title.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, min(top, bottom)), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
        drawLatestComment()
    }

    @objc func attachFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.attach(panel.urls) }
        }
    }

    func attach(_ urls: [URL]) {
        guard let id = task?.id else { return }
        if let pageEditor, pageEditor.taskID == id { pageEditor.embedFiles(urls) }
    }

}

/// A stack view whose content starts at the top when it's a scroll view's document.
final class FlippedStackView: NSStackView {
    nonisolated override var isFlipped: Bool { true }
    /// Told after each layout (the detail places its comments below the fold from it).
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Accepts files (and promised ones), links and Mail messages dropped anywhere on the detail pane.
final class DropView: NSView {
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Told as each layout starts, at the size it's for: what depends on the width is set here, so it's
    /// laid out with everything else.
    var beforeLayout: (() -> Void)?

    override func layout() {
        beforeLayout?()
        super.layout()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(PageDrop.types)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        PageDrop.operation(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop?(sender.draggingPasteboard) ?? false
    }
}

extension TaskDetailViewController {
    /// Where each icon-column mark's centre falls, in the card's coordinates
    /// (mac-check: they all line up, as if a vertical line ran through them).
    func iconAxis() -> [String: Double] {
        view.layoutSubtreeIfNeeded()
        func x(_ v: NSView) -> Double? {
            guard !v.isHiddenOrHasHiddenAncestor, v.window != nil else { return nil }
            return Double(v.convert(NSPoint(x: v.bounds.midX, y: 0), to: card).x).rounded()
        }
        var out: [String: Double] = [:]
        out["checkbox"] = x(check)
        // The page's subtask boxes (drawn centred on the icon column).
        if let page = pageEditor, page.window != nil {
            for p in page.paragraphs() where p.info?.kind == .subtask {
                let r = page.rect(of: p)
                out["page subtask \(page.title(of: p))"] = Double(page.textView.convert(NSPoint(x: page.textView.textContainerOrigin.x + PageEmbedDrawing.markCentre, y: r.midY), to: card).x).rounded()
            }
        }
        return out.compactMapValues { $0 }
    }

    /// How wide the detail draws now (after the layout the next frame would do): the card, the
    /// scroll's visible width and its document's, and the right edge of the widest thing in it
    /// (the page, its text, everything in the content) in the card. Nothing is wider than the card.
    func widths() -> [String: Double] {
        view.layoutSubtreeIfNeeded()
        var views: [NSView] = content.arrangedSubviews.filter { !$0.isHidden }
        if let page = pageEditor { views += [page, page.textView] }
        let right = views.map { $0.convert($0.bounds, to: card).maxX }.max() ?? 0
        return ["card": Double(card.bounds.width).rounded(), "visible": Double(scroll.contentView.bounds.width).rounded(),
                "document": Double(scroll.documentView?.frame.width ?? 0).rounded(), "right": Double(right).rounded()]
    }

    /// Where the measured pieces are, in the card (y down from its top edge), rounded to
    /// a tenth: what check_detail_matches_latest holds against the design.
    func latestLayout() -> [String: Any] {
        view.layoutSubtreeIfNeeded()
        func frame(_ v: NSView) -> [Double] {
            var r = v.convert(v.bounds, to: card)
            if !card.isFlipped { r.origin.y = card.bounds.height - r.maxY }
            return [r.minX, r.minY, r.width, r.height].map { Double(($0 * 10).rounded() / 10) }
        }
        func shown(_ v: NSView) -> Bool { !v.isHiddenOrHasHiddenAncestor }
        let palette = model.palette
        var out: [String: Any] = [
            "card": frame(card), "card_radius": Double(card.radius), "card_shadow": card.shadowed,
            "card_border": card.border.alphaComponent > 0,
            "pane_inset": [Double(card.frame.minX), Double(view.bounds.maxX - card.frame.maxX), Double(view.bounds.maxY - card.frame.maxY), Double(card.frame.minY)],
            "title": frame(titleField),
            "title_font": [Double((titleField.font ?? .systemFont(ofSize: 0)).pointSize), Double(titleCell.lineAttributes[.paragraphStyle].flatMap { ($0 as? NSParagraphStyle)?.minimumLineHeight } ?? 0)],
            "title_bold": (titleField.font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false),
            "checkbox": shown(check) ? [Double(check.side)] + frame(check) : [],
            "checkbox_radius": Double(check.side * 7 / 24),
            "star": frame(star),
            "star_starred": task?.starred ?? false,
            "pills": frame(chipsRow), "pills_gap": Double(chipsRow.spacing), "pill_count": chipsRow.views.count,
            // The title's #tags: links where they are (in the theme's colour, a place to click each).
            "title_tag_targets": titleField.tagRects.count,
            "title_tags_in_theme": Hashtags.ranges(in: titleField.stringValue).allSatisfy { r in
                (titleField.attributedStringValue.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor) == palette.link
            },
            "pill_when": frame(whenChip), "pill_who": frame(whoChip), "pill_list": shown(listChip) ? frame(listChip) : [], "pill_list_text": shown(listChip) ? listChip.text : "",
            "header": frame(header),
            "scroll": frame(scroll),
            "controls": frame(commentRow), "plus": frame(plusButton), "field": frame(commentWell), "options": frame(optionsButton),
            "mentions": mentionList.isHidden ? [] : mentionList.names.map(\.words),
            "mention_chosen": mentionList.isHidden ? -1 : mentionList.chosen,
            "mention_list": frame(mentionList),
            "comment_text": commentField.stringValue,
            "controls_radius": [Double(plusButton.cornerRadius ?? -1), Double(commentWell.radius), Double(optionsButton.cornerRadius ?? -1)],
            "placeholder_is_action": commentField.placeholderAttributedString?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == palette.detailActions,
            "preview": shown(itemPreview) ? frame(itemPreview.box) : [],
            "preview_meta": shown(itemPreview) && !itemPreview.meta.isHidden ? itemPreview.meta.stringValue : "",
            "related": relatedView.views.filter(shown).map(frame),
            "page": pageEditor.map(frame) ?? [],
            "comments": commentsStack.views.filter(shown).map(frame),
            "comment_meta": commentsStack.views.compactMap { ($0 as? CommentView)?.meta.stringValue },
            // Each comment as drawn, and its links: text, address, and whether it's the theme's link colour.
            "comment_texts": commentsStack.views.compactMap { ($0 as? CommentView)?.text.stringValue },
            "comment_links": commentsStack.views.compactMap { $0 as? CommentView }.flatMap { view -> [[String: Any]] in
                let text = view.text.attributedStringValue
                var out: [[String: Any]] = []
                text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    guard let url = value as? URL else { return }
                    out.append(["text": (text.string as NSString).substring(with: range), "url": url.absoluteString,
                                "themed": text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor == palette.link])
                }
                return out
            },
            "comments_rule": shown(commentsBox) ? frame(commentsRule) : [],
            "comments_out_of_view": commentsOutOfView,
            // The newest comment's frame in the scroll's visible room (y down from its top), and the room.
            "newest_comment_in_view": commentsStack.views.last.map { v -> [Double] in
                let r = v.convert(v.bounds, to: scroll.contentView)
                let room = scroll.contentView.bounds
                return [Double(r.minY - room.minY), Double(r.maxY - room.minY), Double(room.height), Double(header.frame.height)]
            } ?? [],
            "bubble": shown(latestBubble) ? frame(latestBubble) : [],
            "bubble_text": shown(latestBubble) ? latestBubble.text.stringValue : "",
            "bubble_fade": shown(latestBubble.fade) ? frame(latestBubble.fade) : [],
            "bubble_count": shown(latestBubble) && !latestBubble.countBox.isHidden ? frame(latestBubble.countBox) : [],
            // The scroller's top and the header's bottom (it starts below the header).
            "scroller_top": scroll.verticalScroller.map { frame($0)[1] } ?? -1, "header_bottom": frame(header)[1] + frame(header)[3],
        ]
        // Related rows' marks and titles (each row: mark, title, …).
        let relatedRows = relatedView.views.filter(shown).compactMap { $0 as? NSStackView }
        out["related_marks"] = relatedRows.compactMap { $0.views.first }.map(frame)
        // Where each title's words start (inside its button).
        out["related_titles"] = relatedRows.compactMap { $0.views.dropFirst().first }.map { v in
            var f = frame(v)
            f[0] = Double(((f[0] + Double(RelatedView.wordsInset(v))) * 10).rounded() / 10)
            return f
        }
        out["related_title_size"] = relatedRows.compactMap { ($0.views.dropFirst().first as? NSButton)?.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }.map { Double($0.pointSize) }
        if let page = pageEditor, page.window != nil {
            let origin = page.textView.textContainerOrigin
            func inCard(_ box: NSRect) -> [Double] {
                var r = page.textView.convert(box.offsetBy(dx: origin.x, dy: origin.y), to: card)
                if !card.isFlipped { r.origin.y = card.bounds.height - r.maxY }
                return [r.minX, r.minY, r.width, r.height].map { Double(($0 * 10).rounded() / 10) }
            }
            var subtasks: [[Double]] = []
            for p in page.paragraphs() where p.info?.kind == .subtask {
                if let box = (page.textView.layoutManager as? PageLayoutManager)?.subtaskRowBox(range: p.range, enclosing: p.enclosing) {
                    subtasks.append(inCard(box))
                }
            }
            out["page_subtasks"] = subtasks
            // Links and files on the page: their rows (the attachments' cells, inset 1 above and below as drawn).
            var blocks: [[Double]] = []
            if let storage = page.textView.textStorage, let layout = page.textView.layoutManager, let container = page.textView.textContainer {
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                    guard let a = value as? PageAttachment, a.kind == .link || a.kind == .file else { return }
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    blocks.append(inCard(layout.boundingRect(forGlyphRange: glyphs, in: container)))
                }
            }
            out["page_blocks"] = blocks
            // Where a row's mark centres and its words start, and the writing's start (the card's x).
            out["page_mark_centre"] = inCard(NSRect(x: PageEmbedDrawing.markCentre, y: 0, width: 0, height: 0))[0]
            out["page_row_text"] = inCard(NSRect(x: PageEmbedDrawing.textStart, y: 0, width: 0, height: 0))[0]
            out["page_writing"] = inCard(NSRect(x: PageEmbedDrawing.writingStart, y: 0, width: 0, height: 0))[0]
            // What of the text view shows (its clip): a row outside it would be cut off.
            var shownRect = page.textView.convert(page.textView.visibleRect, to: card)
            if !card.isFlipped { shownRect.origin.y = card.bounds.height - shownRect.maxY }
            out["page_view"] = [shownRect.minX, shownRect.minY, shownRect.width, shownRect.height].map { Double(($0 * 10).rounded() / 10) }
        }
        return out
    }

    func writingAxis() -> [String: Double] {
        view.layoutSubtreeIfNeeded()
        var out: [String: Double] = [:]
        if !check.isHiddenOrHasHiddenAncestor {
            out["checkbox left"] = Double(check.convert(NSPoint(x: check.bounds.midX - check.side / 2, y: 0), to: card).x).rounded()
        }
        if let page = pageEditor, page.window != nil {
            out["page writing"] = Double(page.textView.convert(NSPoint(x: page.textView.textContainerOrigin.x + PageEmbedDrawing.writingStart, y: 0), to: card).x).rounded()
        }
        return out
    }

}


extension TaskDetailViewController {
    /// Watches where the keys go, so the comment bar can make room while you write.
    override func viewDidAppear() {
        super.viewDidAppear()
        focusWatch = view.window?.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.drawCommentFocus() }
        }
        if clickWatch == nil {
            clickWatch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.leaveCommentBox(for: event)
                return event
            }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let clickWatch { NSEvent.removeMonitor(clickWatch) }
        clickWatch = nil
    }

    /// A click anywhere outside the comment box while writing leaves it (what's typed
    /// stays); a click on something that takes the keys still gets them.
    func leaveCommentBox(for event: NSEvent) {
        optionsClickCloses = false
        guard isWritingComment, let window = view.window, event.window === window else { return }
        let point = commentWell.convert(event.locationInWindow, from: nil)
        guard !commentWell.bounds.contains(point) else { return }
        // The × leaves the box itself (and must not open the ⋯ menu as the bar comes back).
        if optionsButton.bounds.contains(optionsButton.convert(event.locationInWindow, from: nil)) {
            optionsClickCloses = true
        }
        window.makeFirstResponder(nil)
    }

    /// ⋯ opens the to-do's options; while a comment is being written it's an × that
    /// leaves the comment box (what's typed stays), like Esc.
    @objc func optionsOrClose(_ sender: NSButton) {
        if optionsClickCloses || isWritingComment {
            optionsClickCloses = false
            leaveToList()
            return
        }
        showOptionsMenu(sender)
    }

    /// ⋯ as itself, or as × while a comment is being written.
    func drawOptionsButton(writing: Bool) {
        let label = writing ? String(localized: "Stop writing") : String(localized: "To-do options")
        optionsButton.image = NSImage.icon(writing ? "xmark" : "ellipsis", label)
        optionsButton.toolTip = label
    }

    /// Writing a comment: the keys are in the comment box (its field editor).
    var isWritingComment: Bool {
        guard let editor = view.window?.firstResponder as? NSTextView else { return false }
        return editor.delegate === commentField
    }

    /// While a comment is being written, + shrinks and fades where it stands while
    /// the box widens into its room, and ⋯ turns into an × that leaves the box (a
    /// clear way out); both come back when the keys go elsewhere: one movement,
    /// eased; at once with Reduce Motion.
    func drawCommentFocus() {
        let writing = isWritingComment
        drawMic()
        guard writing != commentBarWriting else { return }
        commentBarWriting = writing
        let width: CGFloat = writing ? 0 : Self.commentBarHeight
        let gap: CGFloat = writing ? 0 : Self.commentBarGap
        let alpha: CGFloat = writing ? 0 : 1
        let buttons = [plusButton]
        drawOptionsButton(writing: writing)
        // Shown before it grows back; hidden once gone (no clicks, no VoiceOver stop).
        if !writing { buttons.forEach { $0.isHidden = false } }
        let animate = view.window?.isKeyWindow == true && !Motion.reduced && !Checks.running
        guard animate else {
            plusWidth.constant = width
            plusGap.constant = gap
            buttons.forEach { $0.alphaValue = alpha; $0.isHidden = writing }
            commentRow.layoutSubtreeIfNeeded()
            fitCommentBox()
            return
        }
        commentRow.layoutSubtreeIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            plusWidth.animator().constant = width
            plusGap.animator().constant = gap
            buttons.forEach { $0.animator().alphaValue = alpha }
            commentRow.layoutSubtreeIfNeeded()
        } completionHandler: { [weak self] in
            guard let self, self.commentBarWriting == writing else { return }
            if writing { buttons.forEach { $0.isHidden = true } }
            self.fitCommentBox()
        }
    }

    /// The box's height depends on its width: fit again whenever the pane lays out.
    override func viewDidLayout() {
        super.viewDidLayout()
        if !fillsWindow, !inPages, let window = view.window {
            let inset = DetailLayout.paneInset
            let top = window.styleMask.contains(.fullScreen) ? max(inset, view.safeAreaInsets.top) : inset
            if cardTop.constant != top { cardTop.constant = top }
        }
        // The scroller runs below the header (the page scrolls under it, and would hide the scroller there).
        let top = header.frame.height
        if scroll.scrollerInsets.top != top { scroll.scrollerInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0) }
        fitCommentBox()
        fitCommentsFold()
        drawLatestComment()
    }

    /// The card's width in a pane this wide.
    private var cardWidth: CGFloat { view.bounds.width - (fillsWindow || inPages ? 0 : DetailLayout.paneInset) }

    /// The title field's width in a pane this wide: from the title's left edge (`titleLeft`) to
    /// `titleRight` before the card's padding. Known before the pane lays out.
    var titleWidth: CGFloat {
        let L = DetailLayout.self
        let width = cardWidth - titleLeft.constant - (L.cardPadding + L.titleRight)
        // The constraints place the field's alignment rect; the field itself is a little wider.
        return width > 0 ? titleField.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: L.titleLine)).width : 0
    }

    /// The title takes as many lines as it needs (a text field doesn't work out its own height from
    /// its width), at least one line. Measured from the pane's width as a layout starts, not from the
    /// field after it: a height set after the layout shows for a frame at the old one.
    /// `now`: laid out at once (as a key is typed: not during a layout).
    func fitTitle(now: Bool = false) {
        let width = titleWidth
        guard width > 0 else { return }
        let text = titleField.currentEditor()?.string ?? titleField.stringValue
        let height = Self.titleHeight(text, width: width, attributes: titleCell.lineAttributes)
        guard titleHeight.constant != height else { return }
        titleHeight.constant = height
        if now { view.layoutSubtreeIfNeeded() }
    }

    /// How tall the title is at a field's width: its lines (as TextKit wraps them inside the
    /// cell's 2 either side) at the line height, with the empty line after a line break at its
    /// end (the editor shows it: without its room the editor scrolled, every letter a line higher).
    static func titleHeight(_ text: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        let storage = NSTextStorage(string: text.isEmpty ? "X" : text, attributes: attributes)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        var lines = 0
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, _, _ in lines += 1 }
        if !layout.extraLineFragmentRect.isEmpty { lines += 1 }
        let line = (attributes[.paragraphStyle] as? NSParagraphStyle)?.minimumLineHeight ?? DetailLayout.titleLine
        return CGFloat(max(1, lines)) * max(line, 1)
    }

    /// The comment box grows with what's typed, up to `maxCommentHeight` (then the text scrolls).
    func fitCommentBox() {
        guard let cell = commentField.cell?.copy() as? NSCell else { return }
        let width = max(commentField.bounds.width, 40)
        let text = commentField.currentEditor()?.string ?? commentField.stringValue
        // Measured as the field draws it (its cell), so the padding is the same at any height.
        func height(_ string: String) -> CGFloat {
            cell.stringValue = string
            return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        }
        let line = height("X")
        let pad = max(0, (Self.commentBarHeight - line) / 2)
        if commentFieldTop.constant != pad { commentFieldTop.constant = pad; commentFieldBottom.constant = -pad }
        let wanted = min(max(Self.commentBarHeight, height(text.isEmpty ? "X" : text) + 2 * pad), Self.maxCommentHeight)
        if commentWellHeight.constant != wanted { commentWellHeight.constant = wanted }
    }

    /// Leaving a field (Esc, Return in the title, the comment box's ×) gives the keys back to
    /// the to-dos, so the next Esc closes the detail as it does from the list (nothing focused).
    func leaveToList() {
        guard let window = view.window else { return }
        window.makeFirstResponder((window.windowController as? MainWindowController)?.activeTasks.table)
    }

    /// Return sends; Shift-Return adds a line (as on the web), and so do Option- and Control-Return,
    /// which AppKit sends as their own commands. Shift-Return arrives as a plain Return.
    static func returnAddsLine(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.shift)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === titleField {
            // Return or Esc leaves the title (what's typed is kept, as in the comment box).
            if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.insertNewline(_:)) {
                leaveToList()
                return true
            }
            return false
        }
        guard control === commentField else { return false }
        // Choosing a mention, as on the web: Up and Down move the choice, Tab or Return takes it
        // (the first, until moved), Esc puts the choices away.
        if !mentionList.isHidden {
            if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertNewline(_:)),
               let name = mentionList.chosenName {
                pickMention(name)
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
                mentionList.move(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                mentionTyping = nil
                mentionList.hide()
                return true
            }
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            // Esc leaves the comment box (what's typed stays), as in Add subtask.
            leaveToList()
            return true
        }
        if selector == #selector(NSResponder.insertLineBreak(_:)) || selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || (selector == #selector(NSResponder.insertNewline(_:)) && Self.returnAddsLine(NSApp.currentEvent?.modifierFlags ?? [])) {
            textView.insertNewlineIgnoringFieldEditor(nil)
            fitCommentBox()
            return true
        }
        return false
    }
}
