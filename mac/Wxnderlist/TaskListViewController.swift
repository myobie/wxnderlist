import AppKit
import WxCore

extension AppModel {
    /// Adds what's typed (MixedAdd): a to-do, a page item or a link ("/todo" keeps it a to-do).
    /// Smart lists add what they show: Starred stars it, Today makes it due today (Tomorrow
    /// tomorrow), Assigned assigns you. `dates`: the add field's are only the date clicked
    /// (Siri's are read from the words). `starred` and `assigneeID`: the add field's Star and Assign chips.
    func addTask(_ text: String, dates: QuickAdd.Dates, starred tapped: Bool = false, assigneeID chosen: String? = nil) {
        guard let listID = listForNewTasks else { return }
        let smart: Store.SmartList? = if case .smart(let kind)? = selection { kind } else { nil }
        // A tag pill picked: the new item gets the tag, so it stays in view.
        let filter = filterItems().map { ItemFilter.applied(itemFilter, for: $0, smart: smart, store: store) }
        perform { engine in
            let item = try await engine.addItem(text, toList: listID, dates: dates, starred: tapped, assigneeID: chosen, smart: smart, filter: filter)
            // A bare address takes its page's title once it's read.
            Task { await engine.titleLinkItemFromPage(item.id) }
        }
    }
}

/// The middle pane: the quick-add field and the selected list's to-dos, with
/// completed ones behind a "Completed" heading with a chevron.
final class TaskListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// Each row carries everything it draws, so comparing rows is comparing
    /// what's on screen: a row redraws exactly when its value changes.
    enum Row: Equatable {
        case task(TaskRowContent)
        case completedToggle(count: Int, shown: Bool)
        case empty(String)
        /// A section's heading; `owner`: by person or agent, whose agent it is (after the name, dimmer);
        /// `fold`: a group's, which folds (search results' list headings don't).
        case header(String, owner: String? = nil, fold: Fold? = nil)
        /// A list you're invited to and haven't answered: who asked, Accept and Decline.
        case invitation(Invitation)
    }

    /// A group's heading folds as Completed does (SectionFolds): its section, and whether it's folded.
    struct Fold: Equatable {
        let section: String
        let folded: Bool
    }

    struct Invitation: Equatable {
        let membershipID: String
        let from: String
        let role: String
        /// A shared folder (its folder membership), not a list.
        var isFolder = false
    }

    /// The invitation for the selected list, if you haven't answered it.
    var pendingInvitation: Invitation? {
        if case .folderInvitation(let id)? = model.selection {
            guard let m = ((try? model.store.myFolderMemberships()) ?? []).first(where: { $0.id == id && !$0.isAccepted }) else { return nil }
            return Invitation(membershipID: m.id, from: model.userName(m.invitedByID), role: m.role, isFolder: true)
        }
        guard case .list(let id)? = model.selection,
              let m = ((try? model.store.myMemberships()) ?? []).first(where: { $0.listID == id && !$0.isAccepted }) else { return nil }
        return Invitation(membershipID: m.id, from: model.userName(m.invitedByID), role: m.role)
    }

    let model: AppModel
    let table = TaskTableView()
    let titleLabel = ListTitleField(labelWithString: "")
    /// The list whose name the title is editing, taken when it was clicked into (session state):
    /// what's typed renames that list and no other, whatever is shown when editing ends.
    var titleEdit: NameEdit?
    let addField = FocusField()
    /// The add field's end: a mic (starts dictation). Files are in the + menu.
    let micButton = NSButton()
    /// The add field's chips, as Reminders' quick bar (AddChoices): a date (the one typed, or
    /// Today and Tomorrow), Star, Assign. Clicked (Tab for a typed date), each is set (filled)
    /// until the to-do is added or it's clicked again.
    let chipBar = NSStackView()
    /// What's been clicked: what the add uses (typing "tomorrow" alone sets nothing).
    var addChoices = AddChoices()
    /// The chips drawn, in order (a click finds its chip by the button's tag).
    private(set) var drawnChips: [AddChoices.Chip] = []
    lazy var fieldToMic = addField.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -8)
    /// Only while Send shows: it would push the mic aside.
    lazy var fieldToSend = addField.trailingAnchor.constraint(lessThanOrEqualTo: sendButton.leadingAnchor, constant: -8)
    lazy var fieldToChip = addField.trailingAnchor.constraint(equalTo: chipBar.leadingAnchor, constant: -6)
    let addWell = FieldWell()
    /// In a search, where the add field is elsewhere.
    let queryField = QueryField()
    lazy var wellHeight = addWell.heightAnchor.constraint(equalToConstant: 44)
    /// A search's: keeps it in the sidebar, or keeps what's changed. And ×: empties it, or puts it back.
    let saveSearchButton = PillButton()
    let clearSearchButton = RoundPillButton()
    let defaultSearchButton = PillButton()
    /// The add field's +: in a mixed list, a menu (To-do, Page, Files…).
    let addIcon = NSButton()
    let shareButton = GlassButton()
    /// The list's ⋯: its menu (Group By, Sort By, History, Share, the list as text, Delete or Leave).
    let menuButton = GlassButton()
    /// The list's people: a click opens its chat (Share on a server without chats).
    let people = PeopleStack(TaskListViewController.headerStack)
    /// Round them while the chat is open: a capsule in the add field's colour. They're smaller then.
    let peopleRim = NSView()
    private lazy var peopleTrailing = people.trailingAnchor.constraint(equalTo: menuButton.leadingAnchor, constant: -10)
    /// The list whose people were last drawn, and whether its chat was open: only a change of that is animated.
    private var peopleDrawn: (list: String?, open: Bool) = (nil, false)
    /// What's new in the list's chat, beside them (ChatGlancePill.swift). Session state: when its words
    /// came, whether the pointer is on it, and what was just sent from the add field.
    lazy var glancePill = ChatGlancePill(model: model)
    var chatArrivals = ChatArrivals()
    var glanceList: String?
    var glancePointed = false
    var sentLine: ChatGlance.Line?
    var glanceTimer: Timer?
    var glanceRoom: CGFloat = 0
    lazy var titleBeforeGlance = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: glancePill.leadingAnchor, constant: -12)
    /// The add field writes to the list's chat ("@Claude …", or + ▸ Chat): who could be meant, and Send in the mic's place.
    var addMode = ListChat.AddMode.auto
    let nameList = MentionList()
    var nameTyping: Mention.Typing?
    let sendButton = NSButton(title: "", target: nil, action: nil)
    let filterBar = PillRow()
    /// The pills scroll sideways when there are more than fit.
    let filterScroll = SidewaysScrollView()
    /// Group by: a round button pinned at the right end of the pills' row (WxCore GroupPill), there
    /// only with the row. Its menu is the ⋯'s Group By.
    let groupPill = RoundPillButton()
    /// The view the button was last drawn for.
    var groupPillView: GroupedView?
    /// A pill was clicked: the row moves to what it shows next (`drawFilters`).
    var pillsMove = false
    /// The filter pills run under the Group by button when it's there, to the field's end otherwise.
    lazy var filterToGroup = filterScroll.trailingAnchor.constraint(equalTo: groupPill.leadingAnchor, constant: -8)
    lazy var filterToWell = filterScroll.trailingAnchor.constraint(equalTo: addWell.trailingAnchor)
    /// The filter bar's height: the pills' when there's something to filter, 0 otherwise (always in the layout).
    lazy var filterHeight = filterScroll.heightAnchor.constraint(equalToConstant: 0)
    /// A link typed or pasted in the add field: its page as a card under the field, before it's added.
    let linkCard = AddLinkCardView()
    lazy var linkCardTop = linkCard.topAnchor.constraint(equalTo: addWell.bottomAnchor, constant: 0)
    lazy var linkCardHeight = linkCard.heightAnchor.constraint(equalToConstant: 0)
    lazy var filterTop = filterScroll.topAnchor.constraint(equalTo: linkCard.bottomAnchor, constant: 0)
    let background = ListBackgroundView()
    /// The rows the table shows. nil means nothing is drawn yet (a list was just picked);
    /// [] means a list with nothing in it. Keeping the two apart is what makes picking an
    /// empty list redraw: [] compared with [] would change nothing and leave the old rows.
    private var drawn: [Row]?
    var rows: [Row] { drawn ?? [] }
    /// The list shown, and whether it's being switched to another right now.
    private var shownSelection: Selection?
    private var switchingLists = false
    /// The to-dos being dragged, by id: each one's picture and frame, taken as the drag started (TaskActions).
    var dragPictures: [String: (frame: NSRect, image: NSImage)] = [:]
    /// The section each dragged to-do's row was in, when the list is grouped.
    var dragSections: [String: String] = [:]
    /// A drag from the list is under way (TaskActions): the table keeps the rows it showed as the
    /// drag began until it ends, then draws the store as it is then. NSTableView can't take rows
    /// inserted, removed or moved while its dragged rows are hidden and its gap is open.
    var draggingFromList = false
    /// A drag from the list has just ended (TaskActions.draggingEnded): its rows are drawn at once,
    /// where they are now. The gap was already there; sliding them in would show each title twice.
    var drawsAtOnce = false
    /// Where the pointer was as the drag began, in the table's coordinates (TaskActions).
    var dragStart: NSPoint?
    /// When the drag began: its rows catch up with the pointer from there (DragLook.lifted),
    /// each in a layer of its own until then, by to-do.
    var dragBeganAt: CFTimeInterval = 0
    var liftLayers: [String: CALayer] = [:]
    var systemPlacesPictures = DragLook.systemPlacesPictures
    /// The drag's own pictures have taken over from those layers.
    var lifted = false
    /// How far the pointer had moved at the last tick of the drag.
    var lastMoved = CGVector.zero
    /// Dropped to-dos on their way to their rows (TaskActions.beginLanding).
    var landing: Landing?
    /// The lists' pictures over them, from a drop until their rows are drawn in their new order (TaskActions.holdPicture).
    var heldPictures: [HeldPicture] = []
    /// To-dos are dragged from another list open beside this one: this one holds its rows still too.
    var heldForDrag = false
    /// The look the dragged to-dos are heading for (DragLook.nextPlace), and how far the morph
    /// there has come (0: rows, 1: cards).
    var dragPlace: DragLook.Place = .list
    var dragProgress: CGFloat = 0
    /// Each dragged to-do's row and card in one frame (DragLook.Morph), by id.
    var dragMorphs: [String: DragLook.Morph] = [:]
    var dragSession: NSDraggingSession?
    var morphTimer: Timer?
    var lastMorphTick: CFTimeInterval = 0
    var showCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: "showCompleted") }
        set { UserDefaults.standard.set(newValue, forKey: "showCompleted") }
    }
    /// Whether the Completed heading is open here: as it was left, or for the item gone to (`AppModel.revealed`).
    var completedOpen: Bool { showCompleted || model.revealed.flatMap(model.task)?.completed == true }
    var applyingSelection = false
    /// The theme the rows were drawn with.
    var drawnAppearance: WxCore.Appearance?
    /// Dark or light as last drawn: for System the setting stays the same when the Mac switches.
    var drawnDark: Bool?
    /// Who was here when the rows were drawn (the pills).
    var drawnPresence: [ListPresence.Person] = []
    var drawnHere = PresenceTimeline()
    /// What the row menu's commands act on (RowMenuTarget): set when it opens, kept until it
    /// opens again (NSMenu sends the chosen action after menuDidClose). nil: the selection.
    var menuTargetIDs: [String]?
    /// The row right-clicked with nothing selected, while its menu is open: ringed, not selected.
    var menuRingID: String? {
        didSet { if menuRingID != oldValue { ringMenuTarget() } }
    }

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The list's header is in the window's top row (beside the traffic lights' row, the toolbar's
    /// list side being empty), or under it when the sidebar is hidden (its toggle, the bell and
    /// the arrows are on the list's side then).
    var titleTop: NSLayoutConstraint!
    /// The window's middle, which this list fills or is a card in.
    weak var listPages: ListPagesViewController?
    /// How much of a card this is: 1 beside other lists, 0 filling the window's middle.
    private(set) var card: CGFloat = 0
    private lazy var titleLeading = titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22)
    private lazy var menuTrailing = menuButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
    private lazy var wellLeading = addWell.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20)
    private lazy var wellTrailing = addWell.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
    /// In a card the header is nearer its top.
    static let titleInCard: CGFloat = 8

    /// Its header and margins, on the way between filling the window's middle and a card (`tight`: one of three).
    func place(card: CGFloat, tight: Bool, fullTop: CGFloat) {
        self.card = card
        drawPlaceholder()
        // It's back as the list fills the window again.
        shareButton.alphaValue = 1 - card
        func mix(_ full: CGFloat, _ inCard: CGFloat) -> CGFloat { full + (inCard - full) * card }
        let side: CGFloat = tight ? 12 : 16
        let scale = view.window?.backingScaleFactor ?? 2
        let top = mix(fullTop, Self.titleInCard).onPixel(scale), left = mix(20, side).onPixel(scale), right = mix(24, side).onPixel(scale)
        for (constraint, constant) in [(titleTop!, top), (titleLeading, left + 2), (menuTrailing, -right), (wellLeading, left), (wellTrailing, -right)]
        where constraint.constant != constant { constraint.constant = constant }
        guard let scroll = table.enclosingScrollView, scroll.contentInsets.left != left || scroll.contentInsets.right != right else { return }
        let y = scroll.contentView.bounds.minY
        scroll.contentInsets = NSEdgeInsets(top: 0, left: left, bottom: scroll.contentInsets.bottom, right: right)
        scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: -right)
        scroll.contentView.scroll(to: NSPoint(x: -left, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// What the add field says when it's empty: everything it takes, where there's room to say it.
    func drawPlaceholder() {
        let all = model.currentMixedList != nil && (card == 0 || view.bounds.width >= 360)
        let words = writesMessage ? String(localized: "Message \(model.title)…") : all ? String(localized: "Add a to-do, page, link, or file") : String(localized: "Add a to-do…")
        // Always in the theme's colour: a plain placeholder would drop it.
        let palette = model.palette
        let styled = NSAttributedString(string: words, attributes: [.foregroundColor: palette.fgSecondary, .font: palette.font(15)])
        if addField.placeholderAttributedString != styled { addField.placeholderAttributedString = styled }
    }
    private lazy var titleBeforeShare = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shareButton.leadingAnchor, constant: -12)

    /// The first list closed and `page`, open beside it, goes on in this view: scrolled as it was, with what was being typed.
    func takeOver(_ page: TaskListViewController) {
        let window = view.window, responder = window?.firstResponder
        let typing = page.addField.currentEditor() != nil, selected = page.addField.currentEditor()?.selectedRange
        addChoices = page.addChoices
        addMode = page.addMode
        addField.markdown = page.addField.markdown
        drawChrome()
        view.layoutSubtreeIfNeeded()
        if let from = page.table.enclosingScrollView?.contentView, let scroll = table.enclosingScrollView {
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: from.bounds.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if typing {
            window?.makeFirstResponder(addField)
            if let selected { addField.currentEditor()?.selectedRange = selected }
        } else if responder === page.table {
            window?.makeFirstResponder(table)
        }
    }
    /// The header's row (title, people, ⋯) centres on the detail pane's checkbox beside it: 18 from
    /// the top, the 44 title's centre at 40.
    static let titleInRow: CGFloat = DetailLayout.paneInset + DetailLayout.cardPadding + DetailLayout.checkInset
        + DetailLayout.checkSide / 2 - titleHeight / 2
    static let titleHeight: CGFloat = 44
    /// The add field: 10 under the title.
    static let addBelowTitle: CGFloat = 10
    /// The header's stacked pictures (WxCore's AvatarStack.header, as on the iPhone).
    static let headerStack = AvatarStack.header
    static let headerAvatar = CGFloat(headerStack.size)

    /// The sidebar's narrowest: shown, it's never narrower, so the list starts at least this far in.
    static let sidebarMinimum: CGFloat = 248

    /// Where the header's top goes, from how far the list starts from the window's left edge.
    /// With the sidebar shown (the list at least `sidebarMinimum` in) it's in the window's top row;
    /// with it hidden (the list at the edge) it's under the toolbar. While the sidebar slides, it
    /// goes between the two with the list's edge, so it moves with the sidebar's own animation
    /// instead of jumping at its end. In full screen macOS draws the toolbar in a strip of its own,
    /// over the window's whole top row, so the header is under it there with the sidebar shown too.
    static func titleTop(listX: CGFloat, belowToolbar: CGFloat, fullScreen: Bool = false) -> CGFloat {
        if fullScreen { return belowToolbar }
        let hidden = min(1, max(0, 1 - listX / sidebarMinimum))
        // On whole pixels (2x), so the title stays sharp while it moves.
        return ((titleInRow + (belowToolbar - titleInRow) * hidden) * 2).rounded() / 2
    }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("task"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.rowHeight = 46
        table.selectionHighlightStyle = .regular
        table.usesAutomaticRowHeights = false
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.model = model
        table.registerForDraggedTypes([.wxTasks, .string, .URL])
        // In the window a row moves (in the list, to another list) or links (dropped on a page).
        table.setDraggingSourceOperationMask([.move, .link], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.draggingDestinationFeedbackStyle = .gap
        table.menu = buildContextMenu()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        // The scroll view runs to the window's edges, so its scroller sits at the right edge;
        // the rows keep their margins as content insets (the scroller moved back out of them).
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 24)
        scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: -24)

        titleLabel.font = .systemFont(ofSize: 30, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        // Click the list's name to edit it in place (drawChrome turns this on for lists you can rename).
        titleLabel.delegate = self
        titleLabel.onFocus = { [weak self] in self?.beginTitleEdit() }
        titleLabel.focusRingType = .none
        titleLabel.cell?.isScrollable = true
        // (Scrolling as you type sets it to cut at the edge.)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setAccessibilityIdentifier("listTitle")
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addField.placeholderString = String(localized: "Add a to-do…")
        addField.delegate = self
        addWell.field = addField
        // Rounded as the rows' cards.
        addWell.radius = LinkRowMark.cardRadius
        addField.onFocus = { [weak self] in
            self?.drawAddFieldFocus()
            self?.model.activate()
        }
        addField.font = .systemFont(ofSize: 15)
        addField.isBordered = false
        addField.drawsBackground = false
        addField.focusRingType = .none
        addField.target = self
        addField.action = #selector(addTask)
        addField.cell?.usesSingleLineMode = true
        addField.cell?.isScrollable = true
        addIcon.image = NSImage.icon("plus", String(localized: "Add"))
        addIcon.isBordered = false
        addIcon.imagePosition = .imageOnly
        addIcon.target = self
        addIcon.action = #selector(showAddMenu(_:))
        addIcon.toolTip = String(localized: "Add a page, photo, scan or file")

        shareButton.title = String(localized: "Share")
        shareButton.image = NSImage.icon("person.badge.plus", pointSize: 14)
        shareButton.imagePosition = .imageLeading
        shareButton.imageHugsTitle = true
        // Share and ⋯ are one height, like a Mac toolbar's buttons; the icon and words balance (14 points, regular).
        shareButton.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        menuButton.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        // All 32 high, as the avatars are: Share a capsule, ⋯ a circle (a symbol's own insets made them 33 and 26).
        shareButton.exactFrame = true
        menuButton.isCircle = true
        shareButton.target = self
        shareButton.action = #selector(shareCurrentList)
        shareButton.toolTip = String(localized: "Share this list")
        menuButton.image = NSImage.icon("ellipsis", String(localized: "List options"), pointSize: 14)
        menuButton.imagePosition = .imageOnly
        menuButton.target = self
        menuButton.action = #selector(showListMenu(_:))
        menuButton.toolTip = String(localized: "List options")
        menuButton.setAccessibilityLabel(String(localized: "List options"))
        menuButton.setAccessibilityIdentifier("list-menu")
        people.onClick = { [weak self] in self?.peopleClicked() }
        people.onDoubleClick = { [weak self] in self?.openChatInNewWindow() }
        glancePill.onClick = { [weak self] in self?.model.chatOpen = true }
        glancePill.onPoint = { [weak self] in self?.pointAtGlance($0) }
        addField.linkTitle = { [model] in model.store.linkTitle($0) }
        nameList.onPick = { [weak self] in self?.pickName($0) }
        sendButton.isBordered = false
        sendButton.isHidden = true
        sendButton.target = self
        sendButton.action = #selector(addTask)
        peopleRim.wantsLayer = true
        peopleRim.layer?.cornerRadius = AvatarStack.openCapsule / 2
        peopleRim.isHidden = true
        peopleRim.addGestureRecognizer(NSClickGestureRecognizer(target: people, action: #selector(PeopleStack.clicked)))
        people.wantsLayer = true

        filterBar.spacing = PillButton.gap
        filterBar.isHidden = true
        for (button, symbol, label, action) in [(micButton, "mic", String(localized: "Dictate"), #selector(dictateIntoAddField))] {
            button.image = NSImage.icon(symbol, label)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.toolTip = label
            button.target = self
            button.action = action
        }
        chipBar.orientation = .horizontal
        chipBar.spacing = 6
        chipBar.setAccessibilityIdentifier("add-chips")
        chipBar.isHidden = true
        groupPill.isHidden = true
        // A toggle, like the filter pills: on (to VoiceOver too) while the view is grouped.
        groupPill.setButtonType(.toggle)
        groupPill.target = self
        groupPill.action = #selector(showGroupMenu(_:))
        groupPill.setAccessibilityIdentifier("group-by")
        for v in [background, titleLabel, addWell, addIcon, addField, micButton, chipBar, scroll, shareButton, menuButton, peopleRim, people, glancePill, sendButton, filterBar, filterScroll, groupPill, queryField] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        let root = NSView()
        root.addSubview(background)
        root.addSubview(titleLabel)
        root.addSubview(peopleRim)
        root.addSubview(people)
        root.addSubview(glancePill)
        root.addSubview(shareButton)
        root.addSubview(menuButton)
        root.addSubview(addWell)
        root.addSubview(addIcon)
        root.addSubview(addField)
        root.addSubview(micButton)
        root.addSubview(sendButton)
        root.addSubview(chipBar)
        root.addSubview(queryField)
        setUpSearch()
        root.addSubview(scroll)
        filterScroll.documentView = filterBar
        root.addSubview(filterScroll)
        root.addSubview(groupPill)
        linkCard.translatesAutoresizingMaskIntoConstraints = false
        linkCard.isHidden = true
        root.addSubview(linkCard)
        root.addSubview(nameList)
        // A click on the pane's own empty space (beside or below the to-dos) leaves nothing selected.
        let marginClick = NSClickGestureRecognizer(target: self, action: #selector(clickedMargin(_:)))
        marginClick.delaysPrimaryMouseButtonEvents = false
        root.addGestureRecognizer(marginClick)
        titleTop = titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.titleInRow)
        view = root
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            titleTop,
            titleLeading,
            titleLabel.heightAnchor.constraint(equalToConstant: Self.titleHeight),
            menuTrailing,
            menuButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 32),
            menuButton.heightAnchor.constraint(equalToConstant: 32),
            shareButton.trailingAnchor.constraint(equalTo: menuButton.leadingAnchor, constant: -8),
            shareButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            shareButton.heightAnchor.constraint(equalToConstant: 32),
            peopleTrailing,
            people.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            glancePill.trailingAnchor.constraint(equalTo: people.leadingAnchor, constant: -10),
            glancePill.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            sendButton.trailingAnchor.constraint(equalTo: addWell.trailingAnchor, constant: -14),
            sendButton.centerYAnchor.constraint(equalTo: addWell.centerYAnchor),
            nameList.leadingAnchor.constraint(equalTo: addField.leadingAnchor, constant: -4),
            nameList.trailingAnchor.constraint(lessThanOrEqualTo: addWell.trailingAnchor),
            nameList.topAnchor.constraint(equalTo: addWell.bottomAnchor, constant: 4),
            peopleRim.centerYAnchor.constraint(equalTo: people.centerYAnchor), peopleRim.heightAnchor.constraint(equalToConstant: AvatarStack.openCapsule),
            peopleRim.leadingAnchor.constraint(equalTo: people.leadingAnchor, constant: -AvatarStack.openRoom),
            peopleRim.trailingAnchor.constraint(equalTo: menuButton.leadingAnchor, constant: -10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: people.leadingAnchor, constant: -12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: menuButton.leadingAnchor, constant: -12),
            addWell.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Self.addBelowTitle),
            wellLeading,
            wellTrailing,
            wellHeight,
            queryField.topAnchor.constraint(equalTo: addWell.topAnchor),
            queryField.leadingAnchor.constraint(equalTo: addWell.leadingAnchor),
            queryField.trailingAnchor.constraint(equalTo: addWell.trailingAnchor),
            queryField.heightAnchor.constraint(equalTo: addWell.heightAnchor),
            // The + centres on the rows' checkbox column and the text starts where their titles do
            // (the well and the rows share a left edge; TaskCell: a 44 column, then 4).
            addIcon.centerXAnchor.constraint(equalTo: addWell.leadingAnchor, constant: 22),
            addIcon.centerYAnchor.constraint(equalTo: addWell.centerYAnchor),
            addField.leadingAnchor.constraint(equalTo: addWell.leadingAnchor, constant: 48),
            fieldToMic,
            chipBar.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -6),
            chipBar.centerYAnchor.constraint(equalTo: addWell.centerYAnchor),
            chipBar.heightAnchor.constraint(equalToConstant: 24),
            micButton.centerYAnchor.constraint(equalTo: addWell.centerYAnchor),
            micButton.trailingAnchor.constraint(equalTo: addWell.trailingAnchor, constant: -14),
            addField.centerYAnchor.constraint(equalTo: addWell.centerYAnchor),
            linkCardTop, linkCardHeight,
            linkCard.leadingAnchor.constraint(equalTo: addWell.leadingAnchor),
            linkCard.trailingAnchor.constraint(equalTo: addWell.trailingAnchor),
            filterTop,
            filterScroll.leadingAnchor.constraint(equalTo: addWell.leadingAnchor),
            filterToWell,
            filterHeight,
            groupPill.trailingAnchor.constraint(equalTo: addWell.trailingAnchor),
            groupPill.centerYAnchor.constraint(equalTo: filterScroll.centerYAnchor),
            filterBar.leadingAnchor.constraint(equalTo: filterScroll.contentView.leadingAnchor),
            filterBar.topAnchor.constraint(equalTo: filterScroll.contentView.topAnchor),
            filterBar.heightAnchor.constraint(equalTo: filterScroll.contentView.heightAnchor),
            scroll.topAnchor.constraint(equalTo: filterScroll.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    /// The add field while you type in it: the row colour, a ring in the primary colour and a primary +.
    func drawAddFieldFocus() {
        let palette = model.palette
        let focused = addField.currentEditor() != nil
        addWell.fill = focused ? palette.bgRaised : palette.bgSunken
        addWell.ring = focused ? palette.borderSelected : nil
        addIcon.contentTintColor = writesMessage ? palette.link : focused ? palette.buttons : palette.fgSecondary
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(pendingCompletionsChanged), name: .pendingCompletionsDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .selectionDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(typeSearch), name: .typeSearch, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(applyModelTaskSelection), name: .taskSelectionDidChange, object: model)
        selectionChanged()
    }

    @objc func selectionChanged() {
        // Another place is shown: the name being typed in the title is finished first, for the list
        // it was typed for (it never stays in the field to rename whatever list is shown next).
        if titleLabel.currentEditor() != nil, titleEdit?.belongs(to: renamableList?.id) != true {
            view.window?.makeFirstResponder(table)
        }
        background.listID = { if case .list(let id) = model.selection { id } else { nil } }()
        // Link items still titled by their address's host take their pages' titles.
        if case .list(let id) = model.selection, model.currentMixedList != nil {
            let engine = model.engine
            Task { await engine.titleLinkItemsFromPages(inList: id) }
        }
        // Another list: the whole of it fades in over the last one, quickly. Rows both have don't slide.
        // (One that was open beside the first, and is the first now, is only moving over.)
        let switched = shownSelection != model.selection && model.takingOver == nil
        shownSelection = model.selection
        if switched, view.window != nil { Motion.crossfade(view, duration: Motion.listSwitch) }
        drawn = nil
        if switched {
            addMode = .auto
            hideNames()
        }
        switchingLists = switched
        reload()
        switchingLists = false
        table.scrollRowToVisible(0)
    }

    /// The title, the add field and the background, from state (a rename or a
    /// new theme shows at once, not at the next selection change).
    func drawChrome() {
        // While it's being edited, the field keeps what's typed.
        if titleLabel.currentEditor() == nil { titleLabel.stringValue = model.title }
        titleLabel.isEditable = renamableList != nil
        titleLabel.isSelectable = renamableList != nil
        // The list's name is in the header already: the field doesn't repeat it.
        drawPlaceholder()
        drawFilters()
        // The pill row only when there's something to filter (ItemFilter.bar has pills in a list or Today, or the Agents switcher).
        let pillRow = !filterBar.isHidden
        filterScroll.isHidden = filterBar.isHidden
        filterHeight.constant = pillRow ? PillButton.height : 0
        filterTop.constant = pillRow ? 10 : 0
        // With the row, Group by pinned at its end; the pills scroll under it, fading out before it.
        drawGroupPill(pillRow: pillRow)
        filterToWell.isActive = false
        filterToGroup.isActive = !groupPill.isHidden
        filterToWell.isActive = groupPill.isHidden
        addField.isHidden = model.query != nil || pendingInvitation != nil
        drawSearch()
        background.theme = model.palette.appearance.theme
        background.dark = model.palette.dark
        let palette = model.palette
        titleLabel.font = palette.font(30, .bold)
        titleLabel.textColor = palette.title
        titleLabel.shadow = nil
        table.ruleColor = palette.emptyRule
        addField.draw(palette, size: 15)
        micButton.contentTintColor = palette.fgSecondary
        drawAddFieldFocus()
        addWell.isHidden = addField.isHidden
        addIcon.isHidden = addField.isHidden
        drawMessageMode()
        for b in [shareButton, menuButton] {
            // Flat, in the to-dos' own colour.
            b.glass = palette.bgRaised
            b.border = .clear
            b.ink = palette.fgPrimary
        }
        shareButton.attributedTitle = NSAttributedString(string: " " + String(localized: "Share"), attributes: [.foregroundColor: palette.fgPrimary, .font: palette.font(14)])
        // A list of your own (not the Inbox): Share, or who it's shared with; ⋯ for its history.
        let list: ListRecord? = { if case .list(let id) = model.selection, let l = model.list(id), !l.isInbox { l } else { nil } }()
        // Its people: a shared folder's members for a list in one (as on the iPhone), else its own.
        let members = list.map { l in (try? model.store.people(inList: l.id)) ?? [] } ?? []
        let others = members.filter { $0 != model.me }
        // ⋯: every list (the Inbox too) and every smart list with something to group by; none while invited.
        menuButton.isHidden = pendingInvitation != nil || listMenuSections().isEmpty
        // Beside other lists there's no room for Share: it's in the ⋯.
        shareButton.isHidden = list == nil || !others.isEmpty || pendingInvitation != nil || model.pages.count > 1
        titleBeforeShare.isActive = !shareButton.isHidden
        people.isHidden = list == nil || others.isEmpty
        // The list's people: here and active first (a green ring), then here but idle (yellow), then the rest.
        let here = Dictionary(model.present.map { ($0.userID, $0.idle) }, uniquingKeysWith: { a, b in a && b })
        func rank(_ id: String) -> Int { here[id].map { $0 ? 1 : 0 } ?? 2 }
        let shown = Array(others.sorted { (rank($0), $0) < (rank($1), $1) }.prefix(3))
        people.show(shown, here: here, model: model)
        people.label = model.chatList == nil ? String(localized: "Members")
            : String(localized: "Chat with \(others.map { model.member($0).plain }.formatted(.list(type: .and)))")
        drawPeopleRim()
        drawGlance()
    }

    /// While the list's chat is open its people are smaller, in a capsule that ends where they did.
    func drawPeopleRim() {
        let palette = model.palette, open = !people.isHidden && model.openChat != nil
        peopleRim.layer?.backgroundColor = palette.bgSunken.cgColor
        people.setAccessibilityValue(open ? String(localized: "Open") : nil)
        // What's new shows only while the chat is closed.
        defer { if open != glancePill.isHidden { drawGlance() } }
        let was = peopleDrawn
        peopleDrawn = (model.chatList, open)
        guard was != peopleDrawn else { return }
        let before = people.frame
        people.resize(open ? .headerOpen : Self.headerStack, model: model)
        peopleTrailing.constant = -10 - (open ? AvatarStack.openRoom : 0)
        people.layer?.removeAnimation(forKey: "size")
        // Another list's people are drawn as they are; only opening and closing moves.
        guard was.list == peopleDrawn.list, !Motion.reduced, Motion.animates(in: view.window) else {
            // (Through the animator, so one still running ends.)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                peopleRim.animator().alphaValue = 1
            }
            peopleRim.alphaValue = 1
            peopleRim.isHidden = !open
            return
        }
        view.layoutSubtreeIfNeeded()
        scalePeople(from: before)
        if open, peopleRim.isHidden { peopleRim.alphaValue = 0; peopleRim.isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            peopleRim.animator().alphaValue = open ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.peopleDrawn.open else { return }
                self.peopleRim.isHidden = true
            }
        })
    }

    /// The people are at their new size and place already: they're drawn from where they were to there.
    private func scalePeople(from before: NSRect) {
        guard let layer = people.layer, before.height > 0, people.frame.height > 0 else { return }
        let now = people.frame, scale = before.height / now.height
        // Round their middle, wherever the layer's own anchor is.
        let anchor = layer.anchorPoint, bounds = layer.bounds
        let x = bounds.width * (0.5 - anchor.x), y = bounds.height * (0.5 - anchor.y)
        var from = CATransform3DMakeTranslation(before.midX - now.midX + x, before.midY - now.midY + y, 0)
        from = CATransform3DScale(from, scale, scale, 1)
        from = CATransform3DTranslate(from, -x, -y, 0)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = from
        animation.toValue = CATransform3DIdentity
        animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "size")
    }

    /// Opens the list's chat, or closes it; Share where there's none.
    @objc func peopleClicked() {
        guard model.chatList != nil else { return shareCurrentList() }
        model.chatOpen.toggle()
        if !model.chatOpen { view.window?.makeFirstResponder(table) }
    }

    /// A mask for a stacked picture's box: everything (its presence ring too, a few points
    /// outside) less the next picture's shape, `gap` wider all round: its disc, or an
    /// agent's hexagon grown by the same gap (stroked, so the gap is even all round).
    static func cutout(_ stack: AvatarStack, next shape: AvatarStack.Shape = .circle) -> CALayer {
        let mask = CAShapeLayer()
        let outside: CGFloat = 6, size = CGFloat(stack.size), c = stack.cut
        mask.frame = CGRect(x: -outside, y: -outside, width: size + 2 * outside, height: size + 2 * outside)
        let all = CGPath(rect: mask.bounds, transform: nil)
        let cut: CGPath
        switch shape {
        case .circle:
            cut = CGPath(ellipseIn: CGRect(x: outside + c.x, y: outside + c.y, width: c.side, height: c.side), transform: nil)
        case .hexagon:
            let hexagon = AgentFaceDrawing.path(stack.nextOutline(.hexagon), dx: outside, dy: outside)
            cut = hexagon.union(hexagon.copy(strokingWithWidth: 2 * stack.gap, lineCap: .round, lineJoin: .round, miterLimit: 1))
        }
        mask.path = all.subtracting(cut)
        return mask
    }

    @objc func shareCurrentList() {
        guard let list = openList, !list.isInbox else { return }
        SharingWindowController.show(model: model.windowModel, target: .list(list))
    }

    /// Close, in the ⋯ menu of a list open beside others.
    @objc func closeOpenPage() {
        if let selection = model.selection { model.closePage(selection) }
    }

    /// Also a double-click on the people.
    @objc func openChatInNewWindow() {
        if let id = model.chatList { (NSApp.delegate as? AppDelegate)?.openChatWindow(listID: id) }
    }

    @objc func openCurrentListInNewWindow() {
        guard let list = openList else { return }
        (NSApp.delegate as? AppDelegate)?.openWindow(showing: .list(list.id))
    }

    /// Rename…: in place, in the list's title.
    @objc func renameCurrentList() { view.window?.makeFirstResponder(titleLabel) }

    @objc func duplicateCurrentList() {
        if let list = openList { sidebar?.duplicate(list) }
    }

    /// Show History: the list's history, drawn as the activity is, in a popover from the ⋯ that
    /// opens at once and fills in as the server answers (`HistoryPanel.popover`).
    @objc func showCurrentListHistory() {
        guard case .list(let id) = model.selection, model.list(id) != nil else { return }
        HistoryPanel.popover(model: model, list: id, from: menuButton)
    }

    /// The filter pills above a list or Today (ItemFilter.bar): its tags, then its kinds (To-dos,
    /// Pages, Links, PDF…). None when there's nothing to filter. A picked one stands alone after a ×,
    /// with what narrows it once more beside it.
    func drawFilters() {
        if case .smart(.agents)? = model.selection {
            // Narrowed to one agent, or everyone's already: there's nothing to switch.
            if !model.editingSmart, model.keptQuery?.pills.contains(.assigned(.myAgents)) == true { drawAgentsScope() } else { filterBar.isHidden = true }
            return
        }
        let palette = model.palette
        let bar = model.filterItems().map { ItemFilter.bar(for: $0, chosen: model.itemFilter, smart: model.groupingSmart, store: model.store) } ?? .none
        guard !bar.pills.isEmpty else {
            filterBar.isHidden = true
            return
        }
        let signature = bar.pills.map { "\($0.filter.id)=\($0.count)" }.joined(separator: ",") + "|" + bar.selected.id + "|" + palette.signature
        if filterBar.identifier?.rawValue != signature {
            filterBar.identifier = .init(signature)
            let picked = pillsMove
            pillsMove = false
            let pills = Dictionary(uniqueKeysWithValues: bar.pills.enumerated().map { ($1.filter.id, (place: $0, pill: $1)) })
            filterBar.show((bar.clears ? ["clear"] : []) + bar.pills.map(\.filter.id), moves: picked && Motion.animates(in: view.window), inPlace: Motion.reduced) { id in
                let button = id == "clear" ? RoundPillButton() : PillButton()
                button.setButtonType(id == "clear" ? .momentaryChange : .toggle)
                button.target = self
                button.action = #selector(pickFilter(_:))
                return button
            } update: { button, id in
                guard let (place, pill) = pills[id] else {
                    button.fill = palette.bgSunken
                    (button as? RoundPillButton)?.show("xmark", side: 17, ink: palette.fgSecondary)
                    button.pick = .all
                    button.setAccessibilityLabel(String(localized: "Show everything"))
                    button.toolTip = String(localized: "Show everything")
                    return
                }
                button.cut = !bar.joined ? .none : place == 0 ? .right : .left
                button.fill = pill.on ? palette.filterOn : palette.bgSunken
                button.say(pill.label, font: palette.font(PillButton.fontSize, .semibold), ink: pill.on ? palette.onFilterOn : palette.fgSecondary)
                button.pick = pill.pick
                button.state = pill.on ? .on : .off
                button.setAccessibilityLabel("\(pill.label), \(pill.count)")
            } placed: {
                guard picked else { return }
                // A pill picked further along the row: the row it leaves is seen from its start.
                filterScroll.layoutSubtreeIfNeeded()
                filterScroll.contentView.scroll(to: .zero)
                filterScroll.reflectScrolledClipView(filterScroll.contentView)
            }
        }
        filterBar.isHidden = false
    }

    /// The Agents smart list's switcher, where the filter pills are: My agents, Everyone's.
    func drawAgentsScope() {
        let palette = model.palette, scope = model.agentsScope
        let signature = "scope|\(scope.rawValue)|\(palette.signature)"
        if filterBar.identifier?.rawValue != signature {
            filterBar.identifier = .init(signature)
            filterBar.show(AgentsList.Scope.allCases.map { "scope:" + $0.rawValue }, moves: false) { _ in
                let button = PillButton()
                button.setButtonType(.toggle)
                button.target = self
                button.action = #selector(pickAgentsScope(_:))
                return button
            } update: { button, id in
                guard let s = AgentsList.Scope.allCases.first(where: { "scope:" + $0.rawValue == id }) else { return }
                let on = s == scope
                button.fill = on ? palette.filterOn : palette.bgSunken
                button.say(s.label, font: palette.font(PillButton.fontSize, .semibold), ink: on ? palette.onFilterOn : palette.fgSecondary)
                button.state = on ? .on : .off
            }
        }
        filterBar.isHidden = false
    }

    @objc func pickAgentsScope(_ sender: NSButton) {
        let raw = String(sender.identifier?.rawValue.dropFirst(6) ?? "mine")
        model.agentsScope = AgentsList.Scope(rawValue: raw) ?? .mine
        // The click toggled it; on is the scope, redrawn from state.
        filterBar.identifier = nil
        drawChrome()
    }

    @objc func pickFilter(_ sender: NSButton) {
        guard let pill = sender as? PillButton else { return }
        pillsMove = true
        model.itemFilter = pill.pick
    }

    /// What the open view's ⋯ menu is about (WxCore ListMenu): a list, or a smart list; nil for a search.
    var listMenuSubject: ListMenu.Subject? {
        switch model.selection {
        case .list(let id)?:
            guard let list = model.list(id) else { return nil }
            return sidebar?.menuSubject(list)
        case .smart(let kind)?: return .smart(kind)
        default: return nil
        }
    }

    var sidebar: SidebarViewController? { (view.window?.windowController as? MainWindowController)?.sidebar }

    /// The open list, as its ⋯ acts on it.
    var openList: ListRecord? {
        if case .list(let id)? = model.selection { model.list(id) } else { nil }
    }

    /// The ⋯ menu's items, a group per section (WxCore ListMenu: a right-click on the list in the sidebar has the same). Built
    /// from state each time it opens, so it's what a fresh launch would show.
    func listMenuSections() -> [[NSMenuItem]] {
        guard let subject = listMenuSubject else { return [] }
        let list = openList
        return ListMenu.macSections(subject, chat: model.chatList != nil, toFolder: list.map { sidebar?.canMoveToFolder($0) == true } ?? false,
                                    toSharedFolder: list.map { sidebar?.canMoveToSharedFolder($0) == true } ?? false).map { section in section.map(menuItem) }
    }

    func menuItem(_ item: ListMenu.Item) -> NSMenuItem {
        let action: Selector? = switch item {
        case .groupBy, .sortBy, .moveToFolder, .moveToSharedFolder: nil
        case .openInNewWindow: #selector(openCurrentListInNewWindow)
        case .openChatInNewWindow: #selector(openChatInNewWindow)
        case .rename: #selector(renameCurrentList)
        case .duplicate: #selector(duplicateCurrentList)
        case .showHistory: #selector(showCurrentListHistory)
        case .share: #selector(shareCurrentList)
        case .copyLink: #selector(copyListLink(_:))
        case .copyAsText: #selector(copyListAsText(_:))
        case .shareAsText: #selector(shareListAsText(_:))
        case .leave: #selector(deleteOrLeaveList(_:))
        // The phones' (the Mac has them beside the field and in the sidebar).
        case .editQuery, .useDefault, .saveSearch, .deleteSearch: nil
        }
        let menuItem = NSMenuItem(title: String(localized: String.LocalizationValue(item.title)), action: action, keyEquivalent: "")
        menuItem.target = self
        menuItem.image = NSImage.icon(item.symbol, side: 16)
        func pick(_ title: String, _ action: Selector, _ value: String, on: Bool) -> NSMenuItem {
            let pick = NSMenuItem(title: title, action: action, keyEquivalent: "")
            pick.target = self
            pick.representedObject = value
            pick.state = on ? .on : .off
            return pick
        }
        switch item {
        case .groupBy:
            menuItem.submenu = groupingMenu(title: menuItem.title)
        case .sortBy:
            let sub = NSMenu(title: menuItem.title)
            let checked = ListMenu.checkedSort(currentSort, inbox: isInbox)
            for choice in ListMenu.sortChoices(inbox: isInbox) {
                sub.addItem(pick(String(localized: String.LocalizationValue(choice.title)), #selector(setSort(_:)), choice.value, on: choice.value == checked))
            }
            menuItem.submenu = sub
        case .moveToFolder, .moveToSharedFolder:
            menuItem.submenu = openList.flatMap { sidebar?.moveMenu(item, list: $0) }
        default:
            break
        }
        return menuItem
    }

    /// The ⋯ menu: its sections with a separator between each two.
    func listMenu() -> NSMenu {
        let menu = NSMenu()
        for (i, section) in listMenuSections().enumerated() {
            if i > 0 { menu.addItem(.separator()) }
            section.forEach(menu.addItem)
        }
        if model.pages.count > 1 {
            menu.addItem(.separator())
            let close = menu.addItem(withTitle: String(localized: "Close"), action: #selector(closeOpenPage), keyEquivalent: "")
            close.target = self
            close.image = NSImage.icon("xmark", side: 16)
        }
        return menu
    }

    /// The ⋯, clicked: its menu, under the button.
    @objc func showListMenu(_ sender: NSButton) {
        let menu = openingListMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// The ⋯ menu as it opens: what hangs off the ⋯ (the list's History popover) closes first, so
    /// one thing is open there at a time. A History dragged off into a window of its own stays.
    func openingListMenu() -> NSMenu {
        // At once, not animated: the menu's tracking would hold an animated close until it ends.
        if let history = HistoryPanel.shown, history.isShown, !history.isDetached {
            history.animates = false
            history.close()
        }
        return listMenu()
    }

    /// The Group by button (WxCore GroupPill): grey like the pills, or its icon in the filter colour
    /// on a light tint of it while the view is grouped. Only with the pill row.
    func drawGroupPill(pillRow: Bool) {
        guard model.groupedView != nil, pendingInvitation == nil,
              let pill = GroupPill.make(pillRow: pillRow, smart: model.groupingSmart, chosen: model.chosenGrouping, overdue: model.groupingOverdue) else {
            groupPill.isHidden = true
            return
        }
        let palette = model.palette
        let signature = "\(pill.applied.rawValue)|\(palette.signature)"
        if groupPill.identifier?.rawValue != signature {
            // Turned on or off in the open view: its colours change over the time a pick takes.
            let changes = !groupPill.isHidden && groupPillView == model.groupedView && Motion.animates(in: view.window), seen = groupPill.seen
            groupPill.identifier = .init(signature)
            groupPill.fill = pill.on ? palette.groupFill : palette.bgSunken
            groupPill.show(GroupPill.symbol, side: 16, ink: pill.on ? palette.groupText : palette.fgSecondary)
            groupPill.drawLayers()
            if changes { groupPill.move(.travels, from: seen, x: seen.x, inPlace: true) }
            let words = String(localized: String.LocalizationValue(pill.accessibilityLabel))
            groupPill.setAccessibilityLabel(words)
            groupPill.toolTip = words
        }
        groupPillView = model.groupedView
        groupPill.state = pill.on ? .on : .off
        groupPill.isHidden = false
    }

    /// Group By's choices, the one applied checked: the ⋯'s submenu and the pill's menu are this.
    func groupingMenu(title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        for choice in model.groupingChoices {
            let item = NSMenuItem(title: String(localized: String.LocalizationValue(choice.label)), action: #selector(pickGrouping(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == model.grouping ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The Group by button, clicked: Group By's choices under it, titled, ending where it ends.
    @objc func showGroupMenu(_ sender: NSButton) {
        // The click toggled it: on is whether it groups, not the click.
        sender.state = model.grouping != .ungrouped ? .on : .off
        let menu = groupingMenu(title: String(localized: "Group By"))
        menu.insertItem(.sectionHeader(title: menu.title), at: 0)
        menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.width - menu.size.width, y: sender.bounds.height + 4), in: sender)
    }

    /// What the Group by button says ("" with none), and where it is (its right edge against the add field's).
    var groupReport: [String: Any] {
        guard !groupPill.isHidden else { return ["pill": "", "choices": [String]()] }
        return ["pill": groupPill.accessibilityLabel() ?? "",
                "on": groupPill.state == .on && groupPill.fill == model.palette.groupFill,
                "choices": groupingMenu(title: "").items.map { $0.title + ($0.state == .on ? " ✓" : "") },
                "right_gap": Double(addWell.frame.maxX - groupPill.frame.maxX),
                "mid_y_gap": Double(abs(groupPill.frame.midY - filterScroll.frame.midY)),
                "pills_end_gap": Double(groupPill.frame.minX - filterScroll.frame.maxX),
                "fades": filterScroll.fadesNow,
                "height": Double(groupPill.frame.height), "width": Double(groupPill.frame.width)]
    }

    @objc func pickGrouping(_ sender: NSMenuItem) {
        guard let view = model.groupedView, let raw = sender.representedObject as? String, let choice = Grouping(rawValue: raw) else { return }
        model.perform { try await $0.setGrouping(view, choice) }
    }

    /// Share as Text…: the list as plain text (`Store.listAsText`), to the share menu, from the ⋯.
    @objc func shareListAsText(_ sender: Any?) {
        guard case .list(let id) = model.selection, let text = try? model.store.listAsText(id) else { return }
        NSSharingServicePicker(items: [text]).show(relativeTo: menuButton.bounds, of: menuButton, preferredEdge: .minY)
    }

    /// Delete List… or Leave List… (Leave Folder…): asked first, as the sidebar asks (`deleteOrLeave`).
    @objc func deleteOrLeaveList(_ sender: Any?) {
        guard case .list(let id) = model.selection, let list = model.list(id) else { return }
        (view.window?.windowController as? MainWindowController)?.sidebar.deleteOrLeave(list)
    }

    /// Whether the list's History popover is open on the ⋯ (for the checks' report).
    var listHistoryShown: Bool { HistoryPanel.shown?.isShown == true }

    /// The ⋯ menu as it would open now: its items' titles ("Group By>Tag ✓" for a submenu's), "-" a separator.
    var listMenuReport: [String] {
        guard !menuButton.isHidden else { return [] }
        var out: [String] = []
        for item in listMenu().items {
            if item.isSeparatorItem { out.append("-"); continue }
            out.append(item.title)
            for sub in item.submenu?.items ?? [] { out.append(item.title + ">" + sub.title + (sub.state == .on ? " ✓" : "")) }
        }
        return out
    }

    /// The open rows (in Completed, its completed ones) in order as words: "# Today" for a section's heading, a to-do's title.
    var rowLines: [String] {
        rows.compactMap { row in
            switch row {
            case .header(let title, let owner, let fold): "# " + title + (owner.map { " " + $0 } ?? "") + (fold?.folded == true ? " (folded)" : "")
            case .task(let t): t.task.completed && model.selection != .smart(.completed) ? nil : t.task.title
            default: nil
            }
        }
    }

    /// The selected rows as "heading › title" (the heading above each; "" when not grouped), for checks:
    /// which of a to-do's two rows is the selected one.
    var selectedRowLines: [String] {
        table.selectedRowIndexes.compactMap { i in
            guard i < rows.count, case .task(let t) = rows[i] else { return nil }
            let heading = rows[..<i].last { if case .header = $0 { true } else { false } }
            if case .header(let title, _, _)? = heading { return title + " › " + t.task.title }
            return t.task.title
        }
    }

    /// What the filter bar shows: each pill's words ("×" first while something's picked), and the picked ones'.
    var filterReport: [String: Any] {
        // The row's height: 0 when there's nothing to filter (the row takes no space).
        guard !filterBar.isHidden else { return ["pills": [String](), "on": "", "row_height": Double(filterHeight.constant)] }
        let buttons = filterBar.views.compactMap { $0 as? PillButton }, words = { (b: PillButton) in b is RoundPillButton ? "×" : b.title }
        return ["pills": buttons.map(words), "on": buttons.filter { $0.state == .on }.map(words).joined(separator: ", "),
                "scrolled": Double(filterScroll.contentView.bounds.minX),
                "height": Double(buttons.first?.frame.height ?? 0),
                "font": Double((buttons.last?.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0),
                // The strip's width (the add field's), and the pills' (wider when they scroll sideways).
                "strip": Double(filterScroll.frame.width), "pills_width": Double(filterBar.fittingSize.width),
                "well": Double(addWell.frame.width), "row_height": Double(filterHeight.constant)]
    }

    /// Rows show the list's name everywhere but in the list itself.
    var showsListNames: Bool { if case .list = model.selection { false } else { true } }
    /// Today and Tomorrow leave out their own day (WxCore's listDay): the list's name says where it's from.
    var smartKind: Store.SmartList? { if case .smart(let kind) = model.selection { kind } else { nil } }

    func row(_ task: TaskRecord) -> Row {
        .task(TaskRowContent.make(task, store: model.store, pending: model.pendingCompletions, showList: showsListNames, smart: smartKind))
    }

    /// The selected to-dos, each once (grouped by tag one can be in two rows).
    var visibleSelectionIDs: [String] {
        var seen = Set<String>()
        return table.selectedRowIndexes.compactMap { i in
            if i < rows.count, case .task(let t) = rows[i] { t.id } else { nil }
        }.filter { seen.insert($0).inserted }
    }

    /// The rows that show a selection of to-dos (Grouping.selectedRows): the rows picked, or each one's first.
    func selectionIndexes(_ ids: [String]) -> IndexSet {
        let keyed = rows.map { row -> (id: String, key: String)? in if case .task(let t) = row { (t.id, t.rowKey) } else { nil } }
        return IndexSet(Grouping.selectedRows(ids, rows: keyed, picked: pickedRowKeys))
    }

    /// Redraw when a tick begins or ends, and again once it could expire.
    @objc func pendingCompletionsChanged() {
        reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + PendingCompletions.lifetime + 0.05) { [weak self] in
            self?.reload()
        }
    }

    private var heldStarStart: Date?
    /// The rows last picked (TaskRowContent.rowKey): which of a to-do's two rows is the selected one.
    var pickedRowKeys: Set<String> = []

    /// Keep the updated content in its original slot briefly. The write and sync
    /// proceed immediately, and the next reload always reads the current store.
    private func holdStarredRow(_ new: inout [Row]) {
        guard let id = model.singleStarID,
              !Motion.reduced, Motion.animates(in: table.window),
              let updated = new.first(where: { if case .task(let t) = $0 { t.id == id && t.task.starred } else { false } }),
              let move = Motion.starMove(from: rows.map(\.key), to: new.map(\.key), key: updated.key),
              table.rows(in: table.visibleRect).contains(move.source),
              case .task(let original) = rows[move.source], let start = model.starStart(id) else { return }
        let remaining = Motion.starHold - Date().timeIntervalSince(start)
        guard remaining > 0 else { return }
        if heldStarStart != start {
            guard !original.task.starred else { return }
            heldStarStart = start
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                guard let self, heldStarStart == start else { return }
                heldStarStart = nil
                reload()
            }
        }
        let starred = new.remove(at: move.destination)
        new.insert(starred, at: move.source)
    }

    @objc func reload() {
        drawChrome()
        // Drawn again as the drag ends (draggingEnded).
        if draggingFromList || heldForDrag { return }
        let (open, completed) = model.visibleTasks()
        // Completed groups its completed ones; everywhere else they're under their own heading.
        let completedView = model.selection == .smart(.completed)
        var new: [Row] = groupedRows(completedView ? completed : open)
        if !completedView, model.query?.pills.contains(.completed) == true {
            // A search for what's completed shows it, as Completed does.
            new = completed.map(row)
        } else if !completedView, !completed.isEmpty {
            new.append(.completedToggle(count: completed.count, shown: completedOpen))
            if completedOpen { new += completed.map(row) }
        }
        table.ruleGap = completedOpen && !completed.isEmpty ? 24 : 0
        // The empty state is the ruled lines; a search says it found nothing, and the
        // Inbox and smart lists say what shows up there (EmptyState, the same words
        // on every client). An ordinary list is the ruled lines alone.
        if let invitation = pendingInvitation {
            new = [.invitation(invitation)]
        }
        if new.isEmpty, model.isSearch || model.changedQuery != nil, let query = model.query {
            new = [.empty(query.isEmpty ? String(localized: "Look for words, or for what's due, starred, tagged or someone's.") : String(localized: "Nothing found."))]
        }
        if new.isEmpty, let text = emptyText { new = [.empty(text)] }
        holdStarredRow(&new)
        let appearance = model.palette.appearance, dark = model.palette.dark
        if appearance != drawnAppearance || dark != drawnDark || model.present != drawnPresence || model.here != drawnHere {
            drawnAppearance = appearance
            drawnDark = dark
            drawnPresence = model.present
            drawnHere = model.here
            if new == drawn { table.reloadData(); reselect() }
        }
        // After a drag, drawn anew even when nothing changed: a table whose gap closes over the row
        // it opened for (let go where it was, or outside the list) leaves out the row after it.
        if new != drawn || drawsAtOnce {
            let selected = model.selectedTaskIDs
            let old = rows
            drawn = new
            applyingSelection = true
            apply(from: old, to: new)
            table.selectRowIndexes(selectionIndexes(selected), byExtendingSelection: false)
            applyingSelection = false
        }
        // No drag under way: every row shows (a row left hidden would hide the to-do now in its place).
        if !table.hiddenRowIndexes.isEmpty { table.unhideRows(at: table.hiddenRowIndexes, withAnimation: []) }
        drawLanding()
        let bottom = Self.bottomSpace(after: new)
        if let scroll = table.enclosingScrollView, scroll.contentInsets.bottom != bottom { scroll.contentInsets.bottom = bottom }
        keepScrolledWithinRows()
        // The selection is what's selected and still on screen, whatever changed
        // (not only when rows changed): a to-do that isn't shown isn't selected.
        let stillHere = visibleSelectionIDs
        if stillHere != model.selectedTaskIDs { model.selectedTaskIDs = stillHere }
    }

    /// The list scrolled no further than its rows go (ScrollClamp), told at once. Removing rows with
    /// the table's animation while it's scrolled to its end would leave it scrolled past its new end,
    /// the rows that should come down into view undrawn. The rows' places are already where they end up
    /// (`rect(ofRow:)`); the table's own height follows only once its animation ends.
    func keepScrolledWithinRows() {
        guard let scroll = table.enclosingScrollView else { return }
        let clip = scroll.contentView
        let height = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        guard let top = ScrollClamp.top(clip.bounds.origin.y, contentHeight: height, viewHeight: clip.bounds.height,
                                        insetTop: clip.contentInsets.top, insetBottom: clip.contentInsets.bottom) else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
        scroll.reflectScrolledClipView(clip)
    }

    /// Room under the last row, so a scrolled list never ends flush on the window's edge. A list
    /// with completed to-dos ends on its
    /// "Completed" heading; every other list (a smart list, a list showing its completed ones)
    /// ends with the same space empty.
    static func bottomSpace(after rows: [Row]) -> CGFloat {
        if case .completedToggle? = rows.last { 0 } else { endRoom }
    }
    static let endRoom: CGFloat = 40
    /// A heading's row: 20 from the card above to its capitals, 16 from its baseline to the card below.
    static let headingHeight: CGFloat = 44
    static let headingBaseline: CGFloat = 15.5
    /// The first row's is shorter: the table starts 8 under the add field (or the filter row), so it's 20 from there too.
    /// So is one right under a folded heading: 24 from that one's baseline to its capitals.
    static func headingHeight(at row: Int, in rows: [Row]) -> CGFloat {
        if row == 0 { return headingHeight - 8 }
        if case .header(_, _, let fold?) = rows[row - 1], fold.folded { return headingHeight - 11 }
        return headingHeight
    }

    func reselect() {
        applyingSelection = true
        table.selectRowIndexes(selectionIndexes(model.selectedTaskIDs), byExtendingSelection: false)
        applyingSelection = false
    }

    /// Animates the table from the old rows to the new: rows that went away
    /// slide up and fade, new ones slide down, changed ones redraw in place.
    /// A switch to another list draws its rows at once (the whole list cross-fades: selectionChanged).
    func apply(from old: [Row], to new: [Row]) {
        let oldKeys = old.map(\.key), newKeys = new.map(\.key)
        let shared = Set(oldKeys).intersection(newKeys)
        // Animate only where someone's looking: row animations in a window that
        // isn't key (a change from another device arriving in the background)
        // could leave a row drawn out of place (mac-check, mixed-off scenario).
        guard Motion.animates(in: table.window), !switchingLists, !drawsAtOnce, landing == nil else {
            table.reloadData()
            return
        }
        guard table.window != nil, !old.isEmpty, !shared.isEmpty, old.count + new.count < 800 else {
            if !old.isEmpty { Motion.crossfade(table) }
            table.reloadData()
            return
        }
        let diff = newKeys.difference(from: oldKeys)
        var removals = IndexSet(), insertions = IndexSet()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, _, _): insertions.insert(offset)
            }
        }
        let oldByKey = Dictionary(old.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = IndexSet(new.indices.filter { !insertions.contains($0) && oldByKey[new[$0].key] != new[$0] })
        // A change above the rows in view happens at once (RowMotion): sliding, the row it brings
        // into view from above is never drawn.
        let slides = RowMotion.slides(removals: Array(removals), insertions: Array(insertions), firstInView: table.rows(in: table.visibleRect).location)
        table.beginUpdates()
        if !removals.isEmpty { table.removeRows(at: removals, withAnimation: slides ? Motion.removeRows : []) }
        if !insertions.isEmpty { table.insertRows(at: insertions, withAnimation: slides ? Motion.insertRows : []) }
        // A heading that became the first row, or whose heading above folded (or no longer is, or opened), has another height.
        let oldPlaces = Dictionary(oldKeys.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let moved = IndexSet(new.indices.filter { row in
            guard !insertions.contains(row), let place = oldPlaces[newKeys[row]] else { return false }
            return Self.headingHeight(at: row, in: new) != Self.headingHeight(at: place, in: old)
        })
        if !moved.isEmpty { table.noteHeightOfRows(withIndexesChanged: moved) }
        table.endUpdates()
        // Completed and a group's heading stay the views they are, so their arrows turn.
        for row in changed {
            guard let heading = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? CompletedHeading else { continue }
            switch (new[row], oldByKey[new[row].key]) {
            case (.completedToggle(_, let shown), _): heading.show(shown, animated: true)
            case (.header(let t, let o, let fold?), .header(let t0, let o0, _)?) where t == t0 && o == o0: heading.show(!fold.folded, animated: true)
            default: continue
            }
            changed.remove(row)
        }
        if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: [0]) }
    }

    /// Search results group by list; everywhere else, as Group by says (Grouping: Starred,
    /// All and Assigned by list until something else is picked).
    func groupedRows(_ open: [TaskRecord]) -> [Row] {
        if model.isSearch {
            let groups = (try? model.store.groupedByList(open)) ?? []
            return groups.flatMap { group in
                [Row.header(group.list.isInbox ? "Inbox" : group.list.title)] + group.tasks.map(row)
            }
        }
        guard let sections = (try? model.store.sections(open, by: model.grouping)) ?? nil else { return open.map(row) }
        // Each row knows its section: by tag one to-do can be in two (rows are its section and it).
        let view = model.groupedView, grouping = model.grouping
        return sections.flatMap { section in
            let folded = (view.map { sectionFolds.folded($0, grouping, section: section.id) } ?? false) && !section.tasks.contains { $0.id == model.revealed }
            let heading = Row.header(section.title, owner: Grouping.member(ofSection: section.id).flatMap(model.store.agentOwner),
                                     fold: view == nil ? nil : Fold(section: section.id, folded: folded))
            return [heading] + (folded ? [] : section.tasks.map { task in
                guard case .task(let content) = row(task) else { return row(task) }
                return .task(content.inSection(section.id))
            })
        }
    }

    @objc func applyModelTaskSelection() {
        drawPeopleRim()
        guard visibleSelectionIDs != model.selectedTaskIDs else { return }
        // Gone to under a folded heading: drawn first.
        if let id = model.revealed, model.selectedTaskIDs == [id], !rows.contains(where: { if case .task(let t) = $0 { t.id == id } else { false } }) { return reload() }
        applyingSelection = true
        table.selectRowIndexes(selectionIndexes(model.selectedTaskIDs), byExtendingSelection: false)
        applyingSelection = false
    }

    @objc func addTask() {
        if writesMessage { return sendFromAddField() }
        let text = addField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        hideNames()
        addMode = .auto
        let choices = addChoices
        addChoices = AddChoices()
        addField.stringValue = ""
        // The date tapped, or the one in the words unless it was turned off (AddChoices.submit).
        let (title, dates) = choices.submit(text, smartDates: (try? model.store.setting("smart_dates")) != "false", languages: model.store.dateLanguages())
        model.addTask(title, dates: .tapped(dates), starred: choices.starred, assigneeID: choices.assigneeID)
        drawAddChips()
        Sounds.play(.add)
    }

    /// The list a new to-do's Assign chooses from (a list, not a smart list).
    var assignListID: String? { if case .list(let id) = model.selection { id } else { nil } }

    /// The chips for what's typed (only those that apply): none for a page or link, none with nothing typed.
    var addChips: [AddChoices.Chip] {
        if writesMessage { return [] }
        let text = addField.stringValue
        if MixedAdd.parse(text, dates: .tapped(nil)).kind != .todo { return [] }
        return addChoices.chips(for: text, smartDates: (try? model.store.setting("smart_dates")) != "false", canAssign: assignListID != nil, languages: model.store.dateLanguages())
    }

    /// The … menu's choices: all of them (dates, star, who it's for).
    var addMenu: [AddChoices.Chip] {
        if writesMessage { return [] }
        let text = addField.stringValue
        if MixedAdd.parse(text, dates: .tapped(nil)).kind != .todo { return [] }
        return addChoices.menu(for: text, smartDates: (try? model.store.setting("smart_dates")) != "false", canAssign: assignListID != nil, languages: model.store.dateLanguages())
    }

    /// What a … menu choice says.
    func menuTitle(_ chip: AddChoices.Chip) -> String {
        switch chip {
        case .date(let s, let set): set ? String(localized: "Remove Date (\(s.label))") : s.label
        case .star(let on): on ? String(localized: "Unstar") : String(localized: "Star")
        case .assign: String(localized: "Assign To")
        }
    }

    /// The … menu: every choice; Assign To has the list's people.
    func addMenuItems() -> NSMenu {
        let menu = NSMenu()
        for (i, chip) in addMenu.enumerated() {
            let item = NSMenuItem(title: menuTitle(chip), action: #selector(menuChip(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            switch chip {
            case .date(_, let set): item.image = NSImage.icon(set ? "xmark.circle" : "calendar", side: 16)
            case .star(let on): item.image = NSImage.icon(on ? "star.slash" : "star", side: 16)
            case .assign:
                item.image = NSImage.icon("person.crop.circle", side: 16)
                item.action = nil
                item.submenu = assignMenu()
            }
            if case .star = chip { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        return menu
    }

    /// The people a new to-do can be for (No One once someone's chosen).
    func assignMenu() -> NSMenu {
        let menu = NSMenu()
        guard let listID = assignListID else { return menu }
        for person in TaskDetailViewController.assignable(inList: listID, model: model) {
            let item = menu.addItem(withTitle: person.name, action: #selector(assignNew(_:)), keyEquivalent: "")
            item.attributedTitle = person.member.owner == nil ? nil : person.member.attributed(font: .menuFont(ofSize: 0), color: .labelColor, ownerColor: .secondaryLabelColor)
            item.representedObject = person.id
            item.target = self
            item.state = addChoices.assigneeID == person.id ? .on : .off
        }
        if addChoices.assigneeID != nil {
            menu.addItem(.separator())
            menu.addItem(withTitle: String(localized: "No One"), action: #selector(assignNew(_:)), keyEquivalent: "").target = self
        }
        return menu
    }

    @objc func menuChip(_ sender: NSMenuItem) {
        let menu = addMenu
        guard menu.indices.contains(sender.tag) else { return }
        click(menu[sender.tag])
    }

    @objc func showChoicesMenu(_ sender: NSButton) {
        addMenuItems().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// What each chip says.
    func chipLabel(_ chip: AddChoices.Chip) -> (title: String, symbol: String, set: Bool, tip: String) {
        switch chip {
        case .date(let s, let set):
            return (s.label, set ? "checkmark" : "plus", set,
                    set ? (addChoices.date == nil ? String(localized: "Don't use this date") : String(localized: "Remove the date")) : String(localized: "Set this date"))
        case .star(let on):
            return (on ? String(localized: "Starred") : String(localized: "Star"), on ? "star.fill" : "plus", on, on ? String(localized: "Don't star it") : String(localized: "Star it"))
        case .assign(let who):
            let name = who.flatMap { id in TaskDetailViewController.assignable(inList: assignListID ?? "", model: model).first { $0.id == id }?.name }
            return (name ?? String(localized: "Assign"), who != nil ? "person.crop.circle.fill" : "plus", who != nil, String(localized: "Assign it to…"))
        }
    }

    /// The chips, from what's typed and what's been clicked, then the … menu.
    func drawAddChips() {
        drawLinkCard()
        let chips = addField.isHidden ? [] : addChips
        let more = !addField.isHidden && !addMenu.isEmpty
        chipBar.isHidden = chips.isEmpty && !more
        // (Off before on: both at once contradict each other.)
        (chipBar.isHidden ? fieldToChip : fieldToMic).isActive = false
        (chipBar.isHidden ? fieldToMic : fieldToChip).isActive = true
        drawnChips = chips
        chipBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let palette = model.palette
        for (i, chip) in chips.enumerated() {
            let look = chipLabel(chip)
            // Chosen (it will happen): filled with the theme's color, in its own ink (onPrimary: white
            // on it can't be read in dark mode, where the color is light), with a ✓. Offered (it
            // won't, unless clicked): no fill, a dashed outline, dimmer, with a +.
            let ink = look.set ? palette.onButtons : palette.fgSecondary
            let button = AddChipButton()
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 12
            button.layer?.backgroundColor = (look.set ? palette.buttons : .clear).cgColor
            button.dashed = look.set ? nil : palette.fgTertiary
            button.attributedTitle = NSAttributedString(string: " \(look.title) ", attributes: [.foregroundColor: ink, .font: NSFont.systemFont(ofSize: 12, weight: .medium)])
            button.image = NSImage.icon(look.symbol)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.contentTintColor = ink
            button.refusesFirstResponder = true
            button.toolTip = look.tip
            button.setAccessibilityLabel(look.tip + " " + look.title)
            button.tag = i
            button.target = self
            button.action = #selector(clickChip(_:))
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            chipBar.addArrangedSubview(button)
        }
        if more {
            let button = NSButton(image: NSImage.icon("ellipsis.circle", String(localized: "More choices"))!,
                                  target: self, action: #selector(showChoicesMenu(_:)))
            button.isBordered = false
            button.contentTintColor = palette.fgSecondary
            button.refusesFirstResponder = true
            button.toolTip = String(localized: "A date, star or who it's for")
            button.setAccessibilityIdentifier("add-more")
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            chipBar.addArrangedSubview(button)
        }
    }

    /// A chip clicked: a date or the star toggles (a typed date's words leave the field); Assign opens its people.
    @objc func clickChip(_ sender: NSButton) {
        guard drawnChips.indices.contains(sender.tag) else { return }
        click(drawnChips[sender.tag], from: sender)
    }

    func click(_ chip: AddChoices.Chip, from button: NSView? = nil) {
        if case .assign = chip {
            guard assignListID != nil else { return }
            let menu = assignMenu()
            let anchor = button ?? chipBar
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
            return
        }
        let text = addChoices.tap(chip, text: addField.stringValue)
        if text != addField.stringValue {
            addField.stringValue = text
            addField.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        drawAddChips()
    }

    /// The Assign chip's menu: who the new to-do is for (No One: nobody).
    @objc func assignNew(_ sender: NSMenuItem) {
        addChoices.assigneeID = sender.representedObject as? String
        drawAddChips()
    }

    @objc func newTask(_ sender: Any?) { if model.query != nil { typeSearch() } else { view.window?.makeFirstResponder(addField) } }

    @objc func doubleClicked() {
        guard table.clickedRow >= 0, table.clickedRow < rows.count else { return }
        if case .completedToggle = rows[table.clickedRow] { return toggleShowCompleted(nil) }
        // Double-click: the item's detail as a window of its own (Return renames).
        guard model.selectedTaskIDs.count == 1 else { return }
        (NSApp.delegate as? AppDelegate)?.openDetailWindow(taskID: model.selectedTaskIDs[0])
    }

    @objc func toggleShowCompleted(_ sender: Any?) {
        let open = completedOpen
        model.revealed = nil
        showCompleted = !open
        reload()
    }

    /// Groups folded shut on this Mac (SectionFolds), as Completed is.
    var sectionFolds: SectionFolds {
        get { SectionFolds(keys: Set(UserDefaults.standard.stringArray(forKey: "foldedSections") ?? [])) }
        set { UserDefaults.standard.set(newValue.keys.sorted(), forKey: "foldedSections") }
    }

    /// A click on a group's heading or its arrow: its rows hide, or show again.
    @objc func toggleSection(_ sender: NSView) {
        var view: NSView? = sender
        while let v = view, !(v is CompletedHeading) { view = v.superview }
        guard let section = (view as? CompletedHeading)?.section else { return }
        foldSection(section)
    }

    func foldSection(_ section: String) {
        guard let view = model.groupedView else { return }
        // Open only for the item gone to: it's folded again.
        if sectionFolds.folded(view, model.grouping, section: section), rows.contains(where: { if case .header(_, _, let fold?) = $0 { fold.section == section && !fold.folded } else { false } }) {
            model.revealed = nil
        } else {
            sectionFolds.toggle(view, model.grouping, section: section)
        }
        reload()
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .task(let content):
            let cell = tableView.makeView(withIdentifier: .init("TaskCell"), owner: self) as? TaskCell ?? TaskCell(model: model)
            cell.configure(content)
            return cell
        case .completedToggle(_, let shown):
            return CompletedHeading(shown: shown, palette: model.palette, baseline: Self.headingBaseline, target: self, action: #selector(toggleShowCompleted))
        case .header(let title, let owner, let fold?):
            let palette = model.palette
            let text = NSMutableAttributedString(string: title, attributes: [.font: palette.font(13, .semibold), .foregroundColor: palette.buttons])
            if let owner { text.append(NSAttributedString(string: " " + owner, attributes: [.font: palette.font(13), .foregroundColor: palette.buttons.withAlphaComponent(0.7)])) }
            let heading = CompletedHeading(title: text, label: owner.map { "\(title), \($0)'s agent" } ?? title, identifier: "section-toggle",
                                           shown: !fold.folded, palette: palette, baseline: Self.headingBaseline, target: self, action: #selector(toggleSection(_:)))
            heading.section = fold.section
            return heading
        case .header(let title, let owner, nil):
            let palette = model.palette
            let label = NSTextField(labelWithString: title)
            // As "Completed" looks.
            label.textColor = palette.buttons
            label.font = palette.font(13, .semibold)
            // An agent's section: whose it is after its name, dimmer.
            if let owner {
                let text = NSMutableAttributedString(string: title, attributes: [.font: palette.font(13, .semibold), .foregroundColor: palette.buttons])
                text.append(NSAttributedString(string: " " + owner, attributes: [.font: palette.font(13), .foregroundColor: palette.buttons.withAlphaComponent(0.7)]))
                label.attributedStringValue = text
                label.setAccessibilityLabel("\(title), \(owner)'s agent")
            }
            let container = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
                label.firstBaselineAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.headingBaseline),
            ])
            return container
        case .invitation(let invitation):
            let palette = model.palette
            let ask = NSTextField(wrappingLabelWithString: invitation.isFolder
                ? String(localized: "\(invitation.from) invited you to this shared folder.")
                : String(localized: "\(invitation.from) invited you to this list."))
            ask.font = palette.font(17, .semibold)
            ask.textColor = palette.fgPrimary
            ask.alignment = .center
            let role = NSTextField(labelWithString: invitation.isFolder
                ? String(localized: "You'd see every list in it, as \(invitation.role).")
                : String(localized: "You'd join as \(invitation.role)."))
            role.font = palette.font(13, .medium)
            role.textColor = palette.fgSecondary
            let accept = NSButton(title: String(localized: "Accept"), target: self, action: #selector(acceptInvitation))
            accept.bezelStyle = .push
            accept.keyEquivalent = "\r"
            let decline = NSButton(title: String(localized: "Decline"), target: self, action: #selector(declineInvitation))
            decline.bezelStyle = .push
            let buttons = NSStackView(views: [decline, accept])
            buttons.spacing = 10
            // Report or Block… the person who sent it (docs/features.md, Report and block).
            let report = NSButton(title: String(localized: "Report or Block…"), target: self, action: #selector(reportInvitation))
            report.isBordered = false
            report.font = palette.font(12, .medium)
            report.contentTintColor = palette.fgSecondary
            report.setAccessibilityIdentifier("report-invitation")
            let stack = NSStackView(views: [ask, role, buttons, report])
            stack.orientation = .vertical
            stack.spacing = 10
            stack.setCustomSpacing(18, after: role)
            let container = NSView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                stack.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -40),
            ])
            return container
        case .empty(let message):
            let palette = model.palette
            let label = NSTextField(wrappingLabelWithString: message)
            label.textColor = palette.fgSecondary
            label.alignment = .center
            label.font = palette.font(14, .medium)
            label.identifier = NSUserInterfaceItemIdentifier("empty-state")
            let container = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -40),
            ])
            return container
        }
    }

    /// The line an empty Inbox or smart list shows (EmptyState); nil elsewhere.
    var emptyText: String? {
        switch model.selection {
        case .smart(let kind)?: EmptyState.text(for: kind)
        case .list(let id)?: EmptyState.text(isInbox: model.list(id)?.isInbox == true)
        default: nil
        }
    }

    @objc func acceptInvitation() {
        guard let invitation = pendingInvitation else { return }
        let id = invitation.membershipID
        guard invitation.isFolder else {
            model.perform { try await $0.acceptInvite(membershipID: id) }
            return
        }
        // A folder isn't something to show: once its lists arrive, open the first (else the Inbox).
        let model = model
        Task {
            do {
                try await model.engine.acceptFolderInvite(membershipID: id)
                try await model.engine.sync()
                let folder = ((try? model.store.myFolderMemberships()) ?? []).first { $0.id == id }?.sharedFolderID
                let first = ((try? model.store.sidebar()) ?? []).lazy.compactMap { item -> String? in
                    if case .sharedFolder(let f, _, let lists) = item, f.id == folder { lists.first?.id } else { nil }
                }.first
                if let first { _ = model.go(to: .list(first)) } else { model.leaveOpenList() }
                await model.coordinator.nudge()
            } catch {
                model.present(error)
            }
        }
    }

    /// Report or Block… on the open invitation; after blocking, it's declined, so the Inbox opens.
    @objc func reportInvitation() {
        guard let invitation = pendingInvitation, let prompt = Self.invitationPrompt(invitation.membershipID, model: model) else { return }
        let model = model, id = invitation.membershipID
        ReportDialog.run(prompt, model: model) { model.leaveInvitation(id) }
    }

    /// The Report or Block prompt for an unanswered invitation (a list's or a folder's membership).
    static func invitationPrompt(_ membershipID: String, model: AppModel) -> ReportPrompt? {
        if let m = ((try? model.store.myMemberships()) ?? []).first(where: { $0.id == membershipID }) {
            return ReportPrompt.listInvitation(m, store: model.store, me: model.me)
        }
        if let m = ((try? model.store.myFolderMemberships()) ?? []).first(where: { $0.id == membershipID }) {
            return ReportPrompt.folderInvitation(m, store: model.store, me: model.me)
        }
        return nil
    }

    /// The list or folder goes from the sidebar; the Inbox opens instead.
    @objc func declineInvitation() {
        guard let invitation = pendingInvitation else { return }
        let id = invitation.membershipID
        model.leaveOpenList()
        if invitation.isFolder { model.perform { try await $0.removeFolderMembership(id) } } else { model.perform { try await $0.removeMembership(id) } }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard case .task(let t) = rows[row] else { return ClearRowView() }
        let view = TaskRowView(completed: t.completed, palette: model.palette)
        view.menuTarget = t.id == menuRingID
        return view
    }

    /// The table makes a row's view anew whenever it draws it again: one still landing stays unseen.
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        // They may come from another list beside this one, or be on their way to one.
        let from = (listPages?.pages ?? [self]).first { $0.landing?.page === self }
        if let from, from.landingRows().values.contains(row) { rowView.alphaValue = 0 }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if rows.indices.contains(row), case .task = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .task: 46
        case .completedToggle: Self.headingHeight(at: row, in: rows)
        case .empty: 80
        case .header: Self.headingHeight(at: row, in: rows)
        case .invitation: 200
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection else { return }
        // The rows picked, so a to-do in two sections stays selected in the one you're on.
        pickedRowKeys = Set(table.selectedRowIndexes.compactMap { i in
            if i < rows.count, case .task(let t) = rows[i] { t.rowKey } else { nil }
        })
        model.selectedTaskIDs = visibleSelectionIDs
    }
}

extension Notification.Name {
    static let editTaskTitle = Notification.Name("WxEditTaskTitle")
}

extension TaskListViewController.Row {
    /// Identity for animating changes: a to-do is the same row until it's
    /// completed or reopened (then it moves to the other section).
    var key: String {
        switch self {
        case .task(let t): "t:\(t.rowKey):\(t.completed)"
        case .completedToggle: "completed-toggle"
        case .empty: "empty"
        case .header(let title, let owner, let fold): "h:\(fold?.section ?? title)|\(owner ?? "")"
        case .invitation(let i): "invite:\(i.membershipID)"
        }
    }
}

/// The table, with keyboard handling for the selected to-dos.
final class TaskTableView: NSTableView {
    weak var model: AppModel?
    var list: TaskListViewController? { delegate as? TaskListViewController }

    /// The keys are this list's now: it's the one in use.
    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { model?.activate() }
        return took
    }

    /// No system outline around the right-clicked row: the row the menu acts on draws its own ring.
    @objc(drawContextMenuHighlightForRow:) func drawContextMenuHighlight(forRow row: Int) {}

    /// Rows hide only while they're dragged from here (the gap). Rows are hidden by index: one hidden
    /// after the drag ended (AppKit finishing its drag late, after the drop moved a row away) hides
    /// whichever row slid into that place, and the list shows one to-do fewer until drawn anew. So a
    /// hide with no drag under way a moment later is undone. (On macOS 27.2 a drag hides its row just
    /// before it begins: that one stays.)
    override func hideRows(at indexes: IndexSet, withAnimation rowAnimation: NSTableView.AnimationOptions = []) {
        super.hideRows(at: indexes, withAnimation: rowAnimation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, list?.draggingFromList != true, !hiddenRowIndexes.isEmpty else { return }
            unhideRows(at: hiddenRowIndexes, withAnimation: [])
        }
    }

    /// The drag from here moved: its to-dos take the look of the place under the pointer (DragLook).
    override func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        // NSTableView declares it but may not implement it: calling one that isn't there raises,
        // and AppKit's drag loop swallows that and stops the drag.
        if NSTableView.instancesRespond(to: #selector(NSDraggingSource.draggingSession(_:movedTo:))) {
            super.draggingSession(session, movedTo: screenPoint)
        }
        list?.draggingMoved(session, to: screenPoint)
    }
    /// The to-do a click just closed. A second click right after makes it a double-click, which opens its window;
    /// the rows under the pointer may have moved by then (`ListPagesViewController.Canvas`).
    private(set) static var closed: (id: String, at: TimeInterval)?

    /// The to-do a mouse-down is the second click on, if the first one closed it.
    static func closedByFirstClick(_ event: NSEvent?) -> String? {
        guard let closed, let event, event.type == .leftMouseDown, event.clickCount == 2,
              event.timestamp - closed.at < NSEvent.doubleClickInterval else { return nil }
        return closed.id
    }

    /// To have nothing selected: click the selected to-do
    /// again, or the empty space below the rows. (Esc does it too.)
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        var clicked = row(at: point)
        // The margins beside a row's card (the space either side of the to-dos) are empty space too.
        if clicked >= 0, let card = (rowView(atRow: clicked, makeIfNecessary: false) as? TaskRowView)?.cardFrame(in: self), !card.contains(point) { clicked = -1 }
        let plain = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        let wasOnlySelection = plain && event.clickCount == 1 && clicked >= 0 && selectedRowIndexes == IndexSet(integer: clicked)
        if clicked < 0, plain { return click(row: -1) }
        // A #tag in the title is a link. The table gets the clicks on its rows' text, not the row. Held and moved, it's a drag.
        if plain, event.clickCount == 1, clicked >= 0, let cell = view(atColumn: 0, row: clicked, makeIfNecessary: false) as? TaskCell,
           let tag = cell.tag(at: cell.convert(event.locationInWindow, from: nil)) {
            while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
                if next.type == .leftMouseUp { return cell.search(tag) }
                guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) >= 4 else { continue }
                NSApp.postEvent(next, atStart: true)
                break
            }
        }
        super.mouseDown(with: event)
        // After a click (not a drag) on the only selected row.
        guard wasOnlySelection, let up = window?.currentEvent, up.type == .leftMouseUp,
              hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) < 4 else { return }
        click(row: clicked, afterSelecting: true)
    }

    /// What a plain click does (the mouse, and mac-check): empty space deselects (and closes the chat);
    /// the only selected row deselects at once (`closed`: a second click opens its window);
    /// another row is selected.
    func click(row clicked: Int, afterSelecting: Bool = false) {
        if clicked < 0 {
            window?.makeFirstResponder(self)
            deselectAll(nil)
            // Nor in a list beside this one.
            for page in model?.pages ?? [] where page !== model { page.selectedTaskIDs = [] }
            // An open chat closes, as a to-do's details do.
            for page in model?.pages ?? [] { page.chatOpen = false }
            return
        }
        guard afterSelecting || selectedRowIndexes == IndexSet(integer: clicked) else {
            selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            return
        }
        guard selectedRowIndexes == IndexSet(integer: clicked) else { return }
        Self.closed = model?.selectedTaskIDs.first.map { ($0, ProcessInfo.processInfo.systemUptime) }
        deselectAll(nil)
    }
    /// The ruled lines below the last row (the design's empty state); nil hides them.
    var ruleColor: NSColor? { didSet { if ruleColor != oldValue { ruledLines.color = ruleColor } } }
    /// Extra room above the first line (after completed to-dos, which sit close otherwise).
    var ruleGap: CGFloat = 0 { didSet { if ruleGap != oldValue { ruledLines.gap = ruleGap } } }

    /// The lines are a view of their own, not the table's background: once the list was scrolled,
    /// AppKit keeps strips of the background beside the visible part and shows them again later,
    /// drawn for another width, so pieces of old lines came up beside the rows.
    private let ruledLines = RuledLinesView()

    /// From the last row down to the end of what shows, as wide as the rows.
    private func placeRuledLines() {
        if ruledLines.superview !== self { addSubview(ruledLines, positioned: .below, relativeTo: nil) }
        let last = numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0
        let place = NSRect(x: 0, y: last, width: bounds.width, height: max(0, max(bounds.maxY, visibleRect.maxY) - last))
        if ruledLines.frame != place { ruledLines.frame = place }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeRuledLines()
    }

    /// Rows came, went or moved: the table draws again, and the lines start under its last row.
    override func viewWillDraw() {
        placeRuledLines()
        super.viewWillDraw()
    }

    /// How thick a ruled line is: 1.5, with round ends.
    static let ruleThickness: CGFloat = 1.5

    /// One ruled line centred on `y`, 8 in from either side, its ends round.
    static func rule(at y: CGFloat, width: CGFloat) -> NSBezierPath {
        let t = ruleThickness
        return NSBezierPath(roundedRect: NSRect(x: 8, y: y - t / 2, width: width - 16, height: t), xRadius: t / 2, yRadius: t / 2)
    }
}

/// The ruled lines below a list's last row: one per empty row slot, on the slot's bottom edge
/// (where a card's gap would be), so they keep the rows' rhythm.
final class RuledLinesView: NSView {
    var color: NSColor? { didSet { needsDisplay = true } }
    var gap: CGFloat = 0 { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }
    /// Clicks are the table's (empty space).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        let pitch: CGFloat = 46
        color.setFill()
        var y = pitch + gap
        while y < bounds.maxY + pitch {
            TaskTableView.rule(at: y, width: bounds.width).fill()
            y += pitch
        }
    }
}

/// A to-do row: a flat 44-point card in the theme's row colour, 2 points
/// apart; selected rows take the primary tint (the design's "option A").
final class TaskRowView: NSTableRowView {
    let completed: Bool
    let palette: Palette
    var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }
    override var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else { return }
            for case let cell as TaskCell in subviews { cell.drawEmptyControls() }
        }
    }
    /// Right-clicked with nothing selected: its menu is open, and it acts on this row alone.
    var menuTarget = false {
        didSet { if menuTarget != oldValue { needsDisplay = true } }
    }

    init(completed: Bool, palette: Palette) {
        self.completed = completed
        self.palette = palette
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The card: the row less a point above and below.
    var card: NSRect { bounds.insetBy(dx: 0, dy: 1) }

    /// The card in the table's coordinates (clicks outside it are empty space).
    func cardFrame(in table: NSView) -> NSRect { convert(card, to: table) }

    /// The cell is always as tall as its row. Resized by the difference (AppKit's own way), a cell
    /// put in while its row grows out of a closing gap (a drop) would end up a row too tall, its
    /// title half under the next row.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        for case let cell as NSTableCellView in subviews where cell.frame.minY != 0 || cell.frame.height != bounds.height {
            cell.frame = NSRect(x: cell.frame.minX, y: 0, width: cell.frame.width, height: bounds.height)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func drawBackground(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: card, xRadius: LinkRowMark.cardRadius, yRadius: LinkRowMark.cardRadius)
        // No hover highlight: only the selection changes a row's colour.
        (completed ? palette.rowDone : palette.bgRaised).setFill()
        path.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: card, xRadius: LinkRowMark.cardRadius, yRadius: LinkRowMark.cardRadius)
        palette.bgSelected.setFill()
        path.fill()
    }

    /// The right-clicked row's ring, as the add field's while you type in it (FieldWell):
    /// 2 points of the selected border colour inside the card's edge.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard menuTarget else { return }
        let path = NSBezierPath(roundedRect: card.insetBy(dx: 1, dy: 1), xRadius: LinkRowMark.cardRadius - 1, yRadius: LinkRowMark.cardRadius - 1)
        path.lineWidth = 2
        palette.borderSelected.setStroke()
        path.stroke()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class ClearRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
}

/// Sweep across the displayed width, including truncated and multi-scalar titles.
/// Avoid changing the attributed string or relaying out the row on each frame.
final class TaskTitleLabel: NSTextField {
    private var playback: Task<Void, Never>?
    private var strike: CGFloat?

    func setTitle(_ title: NSAttributedString, start: Date?) {
        playback?.cancel()
        strike = nil
        guard let start, !Motion.reduced else {
            attributedStringValue = title
            return
        }
        let plain = NSMutableAttributedString(attributedString: title)
        plain.removeAttribute(.strikethroughStyle, range: NSRange(location: 0, length: plain.length))
        attributedStringValue = plain
        playback = Motion.playback(from: start) { [weak self] frame in
            guard let self else { return }
            strike = frame.strike
            needsDisplay = true
            if frame.strike >= 1 {
                attributedStringValue = title
                strike = nil
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let strike, strike > 0, attributedStringValue.length > 0 else { return }
        let color = attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        (color ?? .secondaryLabelColor).setFill()
        let width = min(attributedStringValue.size().width, bounds.width)
        NSRect(x: 0, y: bounds.midY - 0.5, width: width * strike, height: 1).fill()
    }
}

/// Checkbox, title, details (list, due date, checklist, comments), star.
final class TaskCell: NSTableCellView, ThemeDrawn {
    let model: AppModel
    var drawnTheme: String?
    let check = ThemeCheckbox()
    /// What a non-to-do is: the design's tinted tile (a PDF badge, an image, the page glyph, ↗).
    let kindTile: KindTile = { let t = KindTile(); t.showsLinkPreview = true; return t }()
    let title = TaskTitleLabel(labelWithString: "")
    /// The second text: the list (in smart lists), a link's host, a file's type and size, a page item's text.
    let meta = NSTextField(labelWithString: "")
    let date = NSTextField(labelWithString: "")
    /// The subtask count ("1/4").
    let chip = CountChip()
    /// The comment count: a bubble and a number, centred like the subtask chip (no fill).
    let comments = CountChip()
    /// Links on the to-do (web pages, emails).
    let links = CountChip()
    /// Whoever it's assigned to: a person round, an agent a hexagon whose eyes show its
    /// status (queued glances, working swaps); whose agent and its status in the tooltip.
    let assignee: AvatarView
    /// Someone else has it open: their avatars beside a pair of eyes (PresenceCapsule).
    lazy var hereCapsule = PresenceCapsuleView(model: model)
    /// The row's right side before the star, in WxCore's order (RowIndicator: presence and
    /// the counts, then the date, the assignee next to the star); hidden ones take no room.
    lazy var indicators = NSStackView(views: RowIndicator.allCases.map { indicatorView($0) })

    private func indicatorView(_ indicator: RowIndicator) -> NSView {
        switch indicator {
        case .assignee: assignee
        case .date: date
        case .here: hereCapsule
        case .subtasks: chip
        case .links: links
        case .comments: comments
        }
    }
    let star = StarButton()
    /// The tile's place: 22, centred in the box's column; a web link's preview is 28, 8 in
    /// from the card's edges (the card is 44: 8 above and below), corners nested in the card's 12.
    private lazy var tileCentred = kindTile.centerXAnchor.constraint(equalTo: check.centerXAnchor)
    private lazy var tileInset = kindTile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LinkRowMark.padding)
    private lazy var tileWidth = kindTile.widthAnchor.constraint(equalToConstant: 22)
    private lazy var tileHeight = kindTile.heightAnchor.constraint(equalToConstant: 22)
    /// What the cell is drawn from (set only by `configure`).
    private(set) var content: TaskRowContent?
    var record: TaskRecord? { content?.task }

    init(model: AppModel) {
        self.model = model
        assignee = AvatarView(model: model, size: 20)
        super.init(frame: .zero)
        identifier = .init("TaskCell")
        indicators.spacing = CGFloat(RowMeta.gap)
        indicators.alignment = .centerY
        check.target = self
        check.action = #selector(toggleCompleted)
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: 14)
        title.setContentCompressionResistancePriority(.init(260), for: .horizontal)
        title.maximumNumberOfLines = 1
        // Its styled text breaks at words: "…" where that's cut.
        title.cell?.truncatesLastVisibleLine = true
        meta.lineBreakMode = .byTruncatingTail
        meta.maximumNumberOfLines = 1
        meta.cell?.usesSingleLineMode = true
        meta.cell?.truncatesLastVisibleLine = true
        // The title wins: the second text truncates first.
        meta.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        date.setContentHuggingPriority(.required, for: .horizontal)
        date.setContentCompressionResistancePriority(.required, for: .horizontal)
        star.isBordered = false
        star.setButtonType(.momentaryChange)
        star.imagePosition = .imageOnly
        star.imageScaling = .scaleNone
        star.target = self
        star.action = #selector(toggleStarred)
        textField = title
        for v in [check, kindTile, title, meta, indicators, star] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            // The box sits as far from the card's left edge as from its top and bottom: a 44-wide
            // column from the edge centres the 18-point box 13 in, like (44 - 18) / 2 above and below.
            check.leadingAnchor.constraint(equalTo: leadingAnchor),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 44),
            check.heightAnchor.constraint(equalToConstant: 44),
            kindTile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tileCentred, tileWidth, tileHeight,
            title.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 4),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            meta.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 10),
            meta.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            indicators.leadingAnchor.constraint(greaterThanOrEqualTo: meta.trailingAnchor, constant: 8),
            indicators.centerYAnchor.constraint(equalTo: centerYAnchor),

            // The star's column: 38 × 44 at the card's right edge and top (the card is the
            // row inset 1 top and bottom); its images place the star and ribbon within it.
            star.leadingAnchor.constraint(equalTo: indicators.trailingAnchor, constant: 4),
            star.trailingAnchor.constraint(equalTo: trailingAnchor),
            star.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            star.widthAnchor.constraint(equalToConstant: StarImage.rowColumn.width),
            star.heightAnchor.constraint(equalToConstant: StarImage.rowColumn.height),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: #tags: the pointing hand over them, and a click searches the tag (TaskTableView.mouseDown).

    var tagRects: [(tag: String, rect: NSRect)] {
        guard let content, !content.state.struck else { return [] }
        return Hashtags.rects(in: title)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for t in tagRects { addCursorRect(t.rect, cursor: .pointingHand) }
    }

    func tag(at point: NSPoint) -> String? { tagRects.first { $0.rect.contains(point) }?.tag }

    func search(_ tag: String) { NotificationCenter.default.post(name: .searchFor, object: model.windowModel, userInfo: ["query": tag]) }

    override func layout() {
        super.layout()
        fitMeta()
        window?.invalidateCursorRects(for: self)
    }

    /// What the meta can give way to (RowMeta.steps, each with how many of the presence capsule's
    /// avatars: PresenceCapsule.steps, set by `configure`), and the step drawn.
    private var metaSteps: [(forms: [RowIndicator: RowMeta.Form], avatars: Int)] = []
    private var metaForms: [RowIndicator: RowMeta.Form] = [:]

    /// The first of the content's steps that fits beside the title's share of the row
    /// (RowMeta.titleMinimum): drawn from the content and the row's width, nothing kept.
    private func fitMeta() {
        guard let first = metaSteps.first, star.frame.width > 0 else { return }
        let titleMin = CGFloat(RowMeta.titleMinimum(rowWidth: Double(bounds.width), titleWidth: Double(title.intrinsicContentSize.width)))
        let room = star.frame.minX - 4 - title.frame.minX - titleMin - 8
        let step = metaSteps.first { width(of: $0.forms, avatars: $0.avatars) <= room } ?? metaSteps.last ?? first
        apply(step.forms)
        hereCapsule.maxAvatars = step.avatars
    }

    /// The indicators' width drawn in these forms (measured, nothing changed).
    private func width(of forms: [RowIndicator: RowMeta.Form], avatars: Int) -> CGFloat {
        var widths: [CGFloat] = []
        if !date.isHidden { widths.append(date.intrinsicContentSize.width) }
        if !assignee.isHidden { widths.append(assignee.fittingSize.width) }
        for (indicator, form) in forms where form != .hidden {
            switch indicator {
            case .here: widths.append(CGFloat(PresenceCapsule.width(avatars: form == .icon ? 0 : avatars)))
            case .subtasks: widths.append(chip.width(showingText: form == .full))
            case .links: widths.append(links.width(showingText: form == .full))
            case .comments: widths.append(comments.width(showingText: form == .full))
            case .date, .assignee: break
            }
        }
        return widths.reduce(0, +) + indicators.spacing * CGFloat(max(0, widths.count - 1))
    }

    private func apply(_ forms: [RowIndicator: RowMeta.Form]) {
        guard forms != metaForms else { return }
        metaForms = forms
        for (indicator, form) in forms {
            switch indicator {
            case .here:
                hereCapsule.isHidden = form == .hidden
            case .subtasks: chip.isHidden = form == .hidden; chip.showsText = form == .full
            case .links: links.isHidden = form == .hidden; links.showsText = form == .full
            case .comments: comments.isHidden = form == .hidden; comments.showsText = form == .full
            case .date, .assignee: break
            }
        }
    }

    /// Draws the row from its content and nothing else.
    func configure(_ content: TaskRowContent) {
        self.content = content
        let palette = model.palette
        drawnTheme = palette.signature
        let task = content.task, state = content.state
        check.fill = palette.solidBase
        check.tick = palette.onSolid
        check.state = state.checked ? .on : .off
        let start = state.completing ? model.actionStarts.start(.check(task.id)) : nil
        check.animate(from: start)
        // Only to-dos have a checkbox; other items show what they are.
        let fileType = ItemFilter.fileType(task, store: model.store)
        check.isHidden = task.kind != .todo
        kindTile.isHidden = task.kind == .todo
        let preview = task.isWebLink
        let side = preview ? LinkRowMark.side : 22
        tileWidth.constant = side
        tileHeight.constant = side
        tileCentred.isActive = !preview
        tileInset.isActive = preview
        kindTile.radius = preview ? LinkRowMark.radius : 5
        kindTile.frame.size = NSSize(width: side, height: side)
        kindTile.draw(task: task, fileType: fileType, palette: palette, model: model, pageMark: content.pageMark) { [weak self] in
            // A thumbnail arrived: redraw if this cell still shows the same item.
            if let self, let content = self.content, content.id == task.id { self.configure(content) }
        }
        let font = palette.font(15)
        let attributes: [NSAttributedString.Key: Any] = state.struck
            ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: palette.fgTertiary, .font: font]
            : [.foregroundColor: state.completing ? palette.fgSecondary : palette.fgPrimary, .font: font]
        let titleText = NSMutableAttributedString(string: task.title, attributes: attributes)
        if !state.struck { Hashtags.highlight(titleText, color: palette.link) }
        title.setTitle(titleText, start: start)
        window?.invalidateCursorRects(for: self)

        var parts: [NSAttributedString] = []
        let small = palette.font(13)
        let plain: [NSAttributedString.Key: Any] = [.foregroundColor: palette.fgSecondary, .font: small]
        if let list = content.listName { parts.append(NSAttributedString(string: list, attributes: plain)) }
        if let detail = content.detail { parts.append(NSAttributedString(string: detail, attributes: plain)) }
        chip.isHidden = content.subtasksTotal == 0
        chip.text = "\(content.subtasksDone)/\(content.subtasksTotal)"
        chip.font = palette.font(12, .semibold)
        chip.ink = palette.fgSecondary
        chip.setAccessibilityLabel("\(content.subtasksDone) of \(content.subtasksTotal) subtasks done")
        chip.fill = .clear  // no pills on row indicators: icon and count only
        // Someone else has this item open (or has just left it): the presence capsule, drawn from the
        // model's timeline and the time; who, on hover and for VoiceOver.
        let capsule = model.here.capsules[task.id]
        let staying = capsule?.viewers.filter { $0.left == nil || $0.left == capsule?.vanished } ?? []
        let hereLabel = PresenceCapsule.label(names: staying.map { model.userName($0.user) })
        hereCapsule.isHidden = capsule == nil
        hereCapsule.fill = palette.fillBase
        hereCapsule.colors = PresenceCapsule.colors(palette.colors)
        hereCapsule.seed = PresenceCapsuleView.idleLooks ? PresenceCapsule.seed(task.id) : nil
        hereCapsule.capsule = capsule
        hereCapsule.toolTip = hereLabel
        hereCapsule.setAccessibilityLabel(hereLabel)
        links.isHidden = content.links == 0
        links.symbol = "link"
        links.text = "\(content.links)"
        links.font = palette.font(12, .semibold)
        links.ink = palette.fgSecondary
        links.fill = .clear
        links.setAccessibilityLabel(content.links == 1 ? "1 link" : "\(content.links) links")
        comments.isHidden = content.comments == 0
        // New comments: a filled bubble in the link colour (it stays, as an icon, when there's no room).
        comments.symbol = content.unreadComments > 0 ? "bubble.left.fill" : "bubble.left"
        comments.text = "\(content.comments)"
        comments.font = palette.font(12, content.unreadComments > 0 ? .bold : .semibold)
        comments.ink = content.unreadComments > 0 ? palette.link : palette.fgSecondary
        comments.textInk = content.unreadComments > 0 ? palette.unreadCount : nil
        comments.fill = .clear
        comments.setAccessibilityLabel(content.unreadComments > 0 ? "\(content.comments) comments, \(content.unreadComments) new" : "\(content.comments) comments")
        metaSteps = PresenceCapsule.steps(RowMeta.steps(content, here: capsule != nil), viewers: staying.count)
        metaForms = [:]
        needsLayout = true
        assignee.isHidden = task.assigneeID == nil
        assignee.userID = task.assigneeID
        assignee.agentStatus = content.agent?.status
        assignee.agentLiveUntil = content.agent?.liveUntil
        assignee.agentTaskID = task.id
        assignee.toolTip = content.agent?.label ?? task.assigneeID.map { "Assigned to \(model.userName($0))" }
        model.announceAgentStatus(task: task.id, face: content.agent)
        let joined = NSMutableAttributedString()
        for (i, p) in parts.enumerated() {
            if i > 0 { joined.append(NSAttributedString(string: "  ", attributes: plain)) }
            joined.append(p)
        }
        meta.attributedStringValue = joined
        meta.alphaValue = state.completing ? 0.4 : 1
        // The due date, right-aligned before the star (overdue in the theme's danger colour).
        // Then a bell when I have a reminder on it, and a repeat icon when it repeats, in the date's colour.
        if content.showsDate {
            let color: NSColor = state.completing ? palette.fgSecondary : (content.due?.tone == .overdue ? palette.fgDanger : palette.due)
            date.attributedStringValue = Self.dateText(content.dueText, marks: content.dateMarks, color: color, font: small)
            date.setAccessibilityLabel(content.dateDescription)
            date.isHidden = false
        } else {
            date.stringValue = ""
            date.isHidden = true
        }
        if task.starred {
            star.image = StarImage.ribbon(palette.ribbon, star: palette.onRibbon)
        }
        drawEmptyControls()
        star.animate(from: task.starred ? model.starStart(task.id) : nil) { frame in
            StarImage.ribbon(palette.ribbon, star: palette.onRibbon, motion: frame)
        }
        star.toolTip = task.starred ? String(localized: "Unstar (⌘S)") : String(localized: "Star (⌘S)")
        check.toolTip = String(localized: String.LocalizationValue(state.actionTitle)) + " (⌘D)"
        check.setAccessibilityLabel(String(localized: String.LocalizationValue(state.actionTitle)))
    }

    /// The empty checkbox and star, for the row they're on: a selected one is lighter (or darker), so
    /// they are too. Read from the row, which calls this when its selection changes.
    func drawEmptyControls() {
        guard let content else { return }
        let palette = model.palette, selected = (superview as? NSTableRowView)?.isSelected ?? false
        check.empty = selected ? palette.fillOnSelected : palette.fillBase
        guard !content.task.starred else { return }
        star.image = StarImage.plain(selected ? palette.fillOnSelected : palette.fillBase)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        drawEmptyControls()
    }

    /// The date's place: the due label (if any), then each mark's icon: `RowMeta.markGap` after the label, `RowMeta.markIconGap` between icons.
    static func dateText(_ label: String?, marks: [DateMark], color: NSColor, font: NSFont) -> NSAttributedString {
        let text = NSMutableAttributedString(string: label ?? "", attributes: [.foregroundColor: color, .font: font])
        for mark in marks {
            guard let image = NSImage.icon(mark.symbol, mark.rawValue, pointSize: 11, color: color) else { continue }
            if text.length > 0 {
                // The gap: an empty attachment markGap wide (kern on an attachment is ignored, which would
                // leave the bell and the repeat icon touching).
                let width = text.length == (label ?? "").utf16.count ? RowMeta.markGap : RowMeta.markIconGap
                let gap = NSTextAttachment()
                gap.image = NSImage(size: NSSize(width: width, height: 1))
                gap.bounds = NSRect(x: 0, y: 0, width: width, height: 1)
                text.append(NSAttributedString(attachment: gap))
            }
            let attachment = NSTextAttachment()
            attachment.image = image
            // Centred on the label's cap height (an attachment sits on the baseline).
            attachment.bounds = NSRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(attachment: attachment))
            text.addAttributes([.foregroundColor: color, .font: font], range: NSRange(location: text.length - 1, length: 1))
        }
        return text
    }

    /// The checkbox: the model decides (tick, untick, reopen) and the row
    /// redraws from the new state. The click's own toggle of the box is undone
    /// here at once, so the box only ever shows the state.
    @objc func toggleCompleted() {
        guard let content else { return }
        let task = model.task(content.id) ?? content.task
        if model.tapComplete(task, pause: Motion.completionPause, undo: window?.undoManager) == .complete { Sounds.play(.complete) }
        // The pending notification can synchronously reconfigure or reuse this cell.
        // Never reapply the content captured before the tap.
        check.state = self.content?.state.checked == true ? .on : .off
    }

    /// The star: written, then drawn from the store when the change arrives
    /// (never set here, so a failed write can't leave it showing).
    @objc func toggleStarred() {
        guard let content else { return }
        let (id, value) = (content.id, !content.task.starred)
        model.changeStars([id], to: value, undo: window?.undoManager)
    }
}

/// Due dates: Today, Tomorrow, Yesterday, a weekday this week, or a date.
enum DueDate {
    static let parser: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// For Week's day headings: Today, Tomorrow, then "Sunday, November 30" (DueLabel).
    static func long(_ due: String) -> String { DueLabel.long(due, today: Store.localDate()) }

    static func short(_ due: String) -> String { DueLabel.short(due, today: Store.localDate()) }
}


/// A web link row's preview: 8 in from the card's edges, so as
/// tall as the 44 card less 16 (the card is the 46 row less 1 above and below), and its
/// corners nested in the card's (12 − 8).
enum LinkRowMark {
    /// A row card's corners: 12, so a preview 8 in nests at 4.
    static let cardRadius: CGFloat = 12
    static let padding: CGFloat = 8
    static let side: CGFloat = 44 - 2 * padding
    static let radius: CGFloat = cardRadius - padding
}

/// The design's mark for an item that isn't a to-do: a small tinted tile with a
/// "PDF" badge, the image itself or ↗; a page is four lines in the checkbox's colour, no tile.
final class KindTile: NSView {
    private let label = NSTextField(labelWithString: "")
    private let image = NSImageView()
    /// Our icon in the tile's middle, where the item has no picture (a link's arrow).
    private let symbol = NSImageView()
    private var glyph: Glyph = .none
    private var ink: NSColor = .labelColor
    /// A page's lines: the checkbox's colour (the theme's "checkbox", else fill.base).
    private var lines: NSColor = .quaternaryLabelColor
    /// Over them, in the tertiary text colour: the title's line, then how much is on the page (`PagePreview`).
    private var preview: [PagePreview.Bar?] = []
    private var pageInk: NSColor = .tertiaryLabelColor
    enum Glyph { case none, page }
    /// Its corner radius (the detail's header icon is rounded as its checkbox, 5.83).
    var radius: CGFloat = 5 { didSet { layer?.cornerRadius = radius } }

    private func show(symbol name: String, palette: Palette) {
        symbol.image = NSImage.icon(name, color: palette.buttons, side: 20)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        label.alignment = .center
        image.imageScaling = .scaleProportionallyUpOrDown
        symbol.imageScaling = .scaleNone
        for v in [label, image, symbol] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbol.centerXAnchor.constraint(equalTo: centerXAnchor), symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.topAnchor.constraint(equalTo: topAnchor), image.bottomAnchor.constraint(equalTo: bottomAnchor),
            image.leadingAnchor.constraint(equalTo: leadingAnchor), image.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A web link shows its preview (list rows only; the detail and related items keep ↗).
    var showsLinkPreview = false
    /// A link's mark being loaded (cancelled when the tile is drawn for another address).
    private var loading: Task<Void, Never>?
    private var loadingAddress: String?

    /// A link's mark: the page's picture or the site's icon fills the tile.
    private func show(_ mark: LinkMarks.Mark, palette: Palette) {
        let side = max(bounds.width, 22)
        image.image = NSImage(cgImage: mark.image, size: NSSize(width: side, height: side))
        image.isHidden = false
        // No edge: a link's preview sits on its tile as it is.
        pictureEdge = false
    }
    private var pictureEdge = false

    /// Draws the tile for an item; `loaded` runs if an image's thumbnail had to be fetched.
    /// `pageMark`: a page's mark as its row worked it out (`TaskRowContent.pageMark`); without it, read from the store.
    func draw(task: TaskRecord, fileType: String?, palette: Palette, model: AppModel, pageMark: [PagePreview.Bar?]? = nil,
              loaded: @escaping @MainActor () -> Void) {
        layer?.backgroundColor = palette.bgSelected.cgColor
        ink = palette.buttons
        lines = palette.fillBase
        pageInk = palette.fgTertiary
        preview = []
        glyph = .none
        image.image = nil
        image.isHidden = true
        pictureEdge = false
        symbol.image = nil
        label.stringValue = ""
        if task.kind != .link || task.url != loadingAddress { loading?.cancel(); loading = nil; loadingAddress = nil }
        let name: String
        switch task.kind {
        case .todo:
            show(symbol: "square", palette: palette)
            name = String(localized: "To-do")
        case .page:
            glyph = .page
            preview = pageMark ?? PagePreview.lines(task, store: model.store)
            // No tile: the lines stand where a to-do's checkbox would.
            layer?.backgroundColor = nil
            name = String(localized: "Page")
        case .link:
            name = String(localized: "Link")
            // A web link shows its page's image, else its site's icon (LinkMarks); ↗ until
            // that's known, and for good when there's neither. Drawn from memory only: the
            // first time, the mark loads off the main thread and `loaded` redraws the row.
            if showsLinkPreview, task.isWebLink, let address = task.url {
                switch LinkMarks.shared.known(address) {
                case .mark(let mark):
                    show(mark, palette: palette)
                case .none:
                    break
                case .unknown:
                    if loadingAddress != address {
                        loading?.cancel()
                        loadingAddress = address
                        loading = Task { @MainActor [weak self] in
                            let state = await LinkMarks.shared.load(address)
                            guard let self, self.loadingAddress == address else { return }
                            self.loadingAddress = nil
                            if case .mark = state { loaded() }
                        }
                    }
                }
            }
            if image.isHidden {
                show(symbol: "arrow.up.right", palette: palette)
            }
        case .file:
            name = fileType.map { String(localized: "\($0) file") } ?? String(localized: "File")
            let file = (try? model.store.files(forTask: task.id))?.first
            if let file, file.contentType.hasPrefix("image/") {
                if let local = FileCache.shared.cachedFile(file) {
                    // Here already: the picture, or the type badge if it doesn't decode.
                    if let picture = Thumbnail.image(at: local, maxPixelSize: 66) {
                        image.image = NSImage(cgImage: picture, size: .zero)
                        image.isHidden = false
                    }
                } else {
                    let engine = model.engine
                    Task { @MainActor in if (try? await FileCache.shared.file(file, engine: engine)) != nil { loaded() } }
                }
            }
            if image.isHidden {
                label.attributedStringValue = NSAttributedString(string: (fileType ?? "FILE").prefix(4).uppercased(), attributes: [
                    .foregroundColor: palette.buttons, .font: NSFont.systemFont(ofSize: 6.5, weight: .heavy)])
            }
            pictureEdge = !image.isHidden
        }
        // A picture gets a faint inner edge (14% black), so a white one keeps its shape (a link's preview: none).
        layer?.borderWidth = pictureEdge ? 0.5 : 0
        layer?.borderColor = NSColor.black.withAlphaComponent(0.14).cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(name)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard glyph == .page else { return }
        PageLines.draw(in: bounds, color: lines, flipped: isFlipped)
        PageLines.draw(preview, in: bounds, ink: pageInk, flipped: isFlipped)
    }
}

/// A page item's mark (Figma "Text / Notes"): four lines in the checkbox's 18 box, 2 high and
/// rounded 1, 5 apart from its top, the last 13 of 18 long. Centred in whatever holds it.
enum PageLines {
    static let side: CGFloat = 18
    static func rects(in bounds: NSRect, flipped: Bool) -> [NSRect] {
        let box = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        return [side, side, side, 13].enumerated().map { i, width in
            let fromTop = CGFloat(i) * 5
            let y = flipped ? box.minY + fromTop : box.maxY - fromTop - 2
            return NSRect(x: box.minX, y: y, width: width, height: 2)
        }
    }
    static func draw(in bounds: NSRect, color: NSColor, flipped: Bool) {
        color.setFill()
        for r in rects(in: bounds, flipped: flipped) { NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill() }
    }

    /// The page's bars (`PagePreview`, in the box's units, which are points here), each on its line.
    static func rects(_ preview: [PagePreview.Bar?], in bounds: NSRect, flipped: Bool) -> [NSRect] {
        zip(rects(in: bounds, flipped: flipped), preview).compactMap { line, bar in
            bar.map { NSRect(x: line.minX + CGFloat($0.x), y: line.minY, width: CGFloat($0.width), height: 2) }
        }
    }

    static func draw(_ preview: [PagePreview.Bar?], in bounds: NSRect, ink: NSColor, flipped: Bool) {
        ink.setFill()
        for r in rects(preview, in: bounds, flipped: flipped) { NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill() }
    }
}

extension NSImage {
    /// A copy of a template image filled with one colour (for symbols inside text).
    func tinted(_ color: NSColor) -> NSImage {
        let image = copy() as! NSImage
        image.isTemplate = false
        image.lockFocus()
        color.set()
        NSRect(origin: .zero, size: image.size).fill(using: .sourceAtop)
        image.unlockFocus()
        return image
    }
}


extension TaskListViewController {
    /// The mic: system dictation into the add field.
    @objc func dictateIntoAddField() {
        view.window?.makeFirstResponder(addField)
        // Edit ▸ Start Dictation sends this to the first responder (the field editor).
        NSApp.sendAction(Selector(("startDictation:")), to: nil, from: self)
    }
}


extension TaskListViewController {
    /// The add field's +: what to add. In a to-do list, a to-do or files.
    @objc func showAddMenu(_ sender: NSButton) {
        plusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// What + offers: a message for the list's chat first, where there is one. Its entries have icons then.
    func plusMenu() -> NSMenu {
        let menu = NSMenu(), chats = messageList != nil
        func add(_ title: String, _ symbol: String, _ action: Selector?) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            if action != nil { item.target = self }
            if chats { item.image = NSImage.icon(symbol, side: 16) }
            return item
        }
        if chats {
            _ = add(String(localized: "Chat"), "bubble.left", #selector(writeToChat(_:)))
            menu.addItem(.separator())
        }
        _ = add(String(localized: "To-Do"), "square", #selector(focusAddField))
        if model.currentMixedList != nil { _ = add(String(localized: "Page"), "doc.plaintext", #selector(typePage(_:))) }
        _ = add(String(localized: "Choose File…"), "folder", #selector(pickFilesToAdd(_:)))
        // Continuity Camera: AppKit fills this with "Take Photo" and "Scan Documents"
        // from a nearby iPhone; what comes back arrives in readSelection(from:).
        add(String(localized: "Import from iPhone"), "iphone", nil).identifier = NSMenuItem.importFromDeviceIdentifier
        return menu
    }

    /// The list whose name edits in place: a list, not the Inbox, not locked, not an unanswered invitation.
    var renamableList: ListRecord? {
        guard case .list(let id)? = model.selection, let list = model.list(id),
              !list.isInbox, pendingInvitation == nil else { return nil }
        return list
    }

    /// The title clicked into: the list it names now is the one what's typed will rename.
    func beginTitleEdit() {
        titleEdit = renamableList.map { NameEdit(id: $0.id, original: $0.title) }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === titleLabel, titleEdit == nil { beginTitleEdit() }
    }

    /// Editing the name ended (Return, Tab or a click away): a changed, non-empty name renames
    /// the list the title was clicked into for (by id), never the one selected by now.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === titleLabel else { return }
        let edit = titleEdit
        titleEdit = nil
        if let edit, let name = edit.rename(to: titleLabel.stringValue) {
            model.perform { try await $0.renameList(edit.id, title: name) }
            // Shown elsewhere by now: the title draws the list shown, not what was typed for another.
            if !edit.belongs(to: renamableList?.id) { titleLabel.stringValue = model.title }
        } else {
            titleLabel.stringValue = model.title
        }
    }

    /// "/" as the first thing typed opens the + menu. A date typed is offered (emptied, a set one goes).
    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === titleLabel { titleLabel.invalidateIntrinsicContentSize(); return }
        guard (obj.object as? NSTextField) === addField else { return }
        if addField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { addChoices = AddChoices() }
        addMode = ListChat.mode(addMode, typed: addField.stringValue)
        // (A pasted to-do link is its title in a message; in a to-do it stays what was pasted.)
        if writesMessage { addField.typed() }
        drawMessageMode()
        drawNames()
        guard addField.stringValue == "/" else { return }
        addField.stringValue = ""
        showAddMenu(addIcon)
    }

    // Continuity Camera: a photo or scan from the iPhone becomes a file item.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let returnType, sendType == nil, [.png, .tiff, .pdf].contains(returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    @objc func focusAddField() { view.window?.makeFirstResponder(addField) }

    /// The add field's + ▸ Page (and "/" ▸ Page): "/page " goes first in the field, as on the iPhone, and
    /// nothing is made until Return adds what's typed (MixedAdd: a page item with that title).
    @objc func typePage(_ sender: Any?) {
        let rest = addField.stringValue.replacingOccurrences(of: #"^/page\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        addField.stringValue = "/page " + rest
        view.window?.makeFirstResponder(addField)
        addField.currentEditor()?.selectedRange = NSRange(location: (addField.stringValue as NSString).length, length: 0)
        drawAddChips()
    }

    /// File ▸ New Page: a page item from what's typed
    /// (or "Untitled page"), selected with its title ready to change. What's typed is
    /// its title, unless a ";" or a new line splits it: then what's after is its page.
    @objc func newPage(_ sender: Any?) {
        guard let listID = model.listForNewTasks else { return }
        let typed = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        addField.stringValue = ""
        let model = self.model
        model.perform { engine in
            let (title, page) = MixedAdd.split(typed, at: [";", "\n"])
            let item = try await engine.createTask(listID: listID, title: title.isEmpty ? String(localized: "Untitled page") : title)
            try await engine.setKind(item.id, .page)
            if let page { _ = try await engine.editPage(taskID: item.id, [.append([.text(page)])]) }
            await MainActor.run {
                model.selectedTaskIDs = [item.id]
                NotificationCenter.default.post(name: .editTaskTitle, object: model)
            }
        }
    }
}


extension TaskListViewController {
    /// Clicks on the pane's background (not a row, a field or a button) deselect, or close the chat.
    @objc func clickedMargin(_ gesture: NSClickGestureRecognizer) {
        clicked(at: gesture.location(in: view))
    }

    /// A click at this point of the pane (its own coordinates).
    func clicked(at point: NSPoint) {
        guard let hit = view.hitTest(view.superview.map { view.convert(point, to: $0) } ?? point) else { return }
        let empty = hit === view || hit === background || hit is NSClipView || hit is NSScrollView
        if empty, !model.selectedTaskIDs.isEmpty || model.pages.contains(where: \.chatOpen) {
            table.click(row: -1)
        }
    }
}


extension TaskListViewController {
    /// Esc in the add field leaves it (the list takes the keys again); what's typed stays.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return in the list's name: it's named, and the title is left (AppKit would select it
        // again and keep editing, a field still open when you go to another list).
        if control === titleLabel, selector == #selector(NSResponder.insertNewline(_:)) {
            view.window?.makeFirstResponder(table)
            return true
        }
        if control === addField, nameKey(selector) { return true }
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if control === addField, addMode == .message {
            // Chat was picked in the + menu: back to a to-do, what's typed stays.
            writeToDo(nil)
            return true
        }
        if control === titleLabel {
            // Esc in the list's name: put the name back and stop editing (nothing is written).
            titleEdit = nil
            titleLabel.stringValue = model.title
            view.window?.makeFirstResponder(table)
            return true
        }
        guard control === addField else { return false }
        view.window?.makeFirstResponder(table)
        return true
    }
}

// MARK: - Continuity Camera (+ ▸ Import from iPhone)

extension TaskListViewController: NSServicesMenuRequestor {
    /// A scan arrives as a PDF, a photo as an image. Each is saved as a file
    /// ("Scan Dec 4 at 5.30 PM.pdf") and added like a dropped file.
    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        let when = Date.now.formatted(.dateTime.month(.abbreviated).day().hour().minute()).replacingOccurrences(of: ":", with: ".")
        let data: Data, name: String
        if let pdf = pasteboard.data(forType: .pdf) {
            data = pdf; name = "Scan \(when).pdf"
        } else if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
                  let jpeg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            data = jpeg; name = "Photo \(when).jpg"
        } else {
            return false
        }
        // Kept where the upload reads it at sync time, in a folder of its own so the name stays.
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uploads").appendingPathComponent(UUIDv7.generate())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        guard (try? data.write(to: url)) != nil else { return false }
        return addFiles([url])
    }
}

/// The list's name in the header. It edits in place, and an editable text field
/// reports no width of its own, so Auto Layout is free to squeeze it to nothing.
/// It's as wide as its text, like a label;
/// the header's trailing constraints still truncate it when there isn't room.
final class ListTitleField: NSTextField {
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        guard let cell else { return size }
        // While editing, measure what's typed (the field editor holds it).
        let text = currentEditor()?.string ?? stringValue
        let measure = cell.copy() as! NSCell
        measure.stringValue = text
        let huge = CGFloat.greatestFiniteMagnitude
        return NSSize(width: ceil(measure.cellSize(forBounds: NSRect(x: 0, y: 0, width: huge, height: huge)).width), height: size.height)
    }
    override var stringValue: String { didSet { invalidateIntrinsicContentSize() } }
    override var font: NSFont? { didSet { invalidateIntrinsicContentSize() } }
    /// Only a click or Rename… edits the name: Tab, or a focused view hiding, never lands here.
    override var canBecomeKeyView: Bool { false }
    /// Clicked into (or focused): the controller takes which list it's naming.
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }
}

/// An add-field chip: an offered one (not chosen) has a dashed outline, which follows its size.
final class AddChipButton: NSButton {
    private let dash = CAShapeLayer()
    var dashed: NSColor? {
        didSet {
            dash.fillColor = nil
            dash.lineWidth = 1
            dash.lineDashPattern = [3, 2]
            dash.strokeColor = dashed?.cgColor
            if dashed != nil, dash.superlayer == nil { layer?.addSublayer(dash) }
            if dashed == nil { dash.removeFromSuperlayer() }
        }
    }
    /// Room either side of the words.
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: size.height)
    }

    override func layout() {
        super.layout()
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        dash.frame = bounds
        dash.path = CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil)
    }
}

/// A one-line strip that scrolls sideways (a list's filter pills): a trackpad's sideways
/// swipe scrolls it as usual; a mouse wheel's up and down scrolls it sideways when it
/// overflows; a trackpad's up and down goes on to the list.
final class SidewaysScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .allowed
        contentView.drawsBackground = false
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// How far the pills fade out at the trailing edge while more are past it.
    static let fadeWidth: CGFloat = 28

    /// Whether the trailing edge fades now: pills past it, not scrolled to the end.
    var fadesNow: Bool {
        let overflow = (documentView?.frame.width ?? 0) - contentView.bounds.width
        return overflow > 0.5 && contentView.bounds.minX < overflow - 0.5
    }

    override func layout() {
        super.layout()
        drawFade()
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        drawFade()
    }

    /// A mask that fades the last `fadeWidth` points out while there's more to scroll to.
    func drawFade() {
        guard fadesNow, bounds.width > Self.fadeWidth, let layer else {
            layer?.mask = nil
            return
        }
        let mask = (layer.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: Double((bounds.width - Self.fadeWidth) / bounds.width)), 1]
        layer.mask = mask
        CATransaction.commit()
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) { return super.scrollWheel(with: event) }
        let overflow = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
        guard !event.hasPreciseScrollingDeltas, overflow > 0 else { return nextResponder?.scrollWheel(with: event) ?? () }
        var origin = contentView.bounds.origin
        origin.x = min(max(0, origin.x - event.scrollingDeltaY * 10), overflow)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

extension TaskListViewController {
    /// The card under the add field for the link being typed (none: no link, or the field's hidden).
    func drawLinkCard() {
        let address = addField.isHidden || writesMessage ? nil : MixedAdd.previewAddress(addField.stringValue)
        linkCard.palette = model.palette
        linkCard.show(address)
        linkCard.isHidden = address == nil
        linkCardHeight.constant = address == nil ? 0 : AddLinkCardView.height
        linkCardTop.constant = address == nil ? 0 : 8
    }
}

/// The add field's link before it's added: its page's picture, title and site, read on the
/// Mac and kept by address (LinkPreviews). Shows only what was read for the address it has now.
final class AddLinkCardView: NSView {
    static let height: CGFloat = 56
    private(set) var address: String?
    var palette: Palette? { didSet { draw() } }
    let picture = NSImageView()
    let title = NSTextField(labelWithString: "")
    let site = NSTextField(labelWithString: "")
    private var loaded: (address: String, preview: LinkPreview, image: NSImage?)?
    private var reading: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        site.font = .systemFont(ofSize: 11)
        site.lineBreakMode = .byTruncatingTail
        for v in [picture, title, site] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            picture.centerYAnchor.constraint(equalTo: centerYAnchor),
            picture.widthAnchor.constraint(equalToConstant: 40),
            picture.heightAnchor.constraint(equalToConstant: 40),
            title.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            site.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            site.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            site.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
        setAccessibilityElement(true)
        setAccessibilityIdentifier("add-link-card")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The address to show (nil: none). Its page is read after a pause in typing.
    func show(_ address: String?) {
        guard address != self.address else { return }
        self.address = address
        reading?.cancel()
        draw()
        guard let address else { return }
        reading = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await LinkPreviews.shared.preview(address)
            guard !Task.isCancelled, let self, self.address == address else { return }
            self.loaded = (address, found.preview, found.image.flatMap { NSImage(contentsOf: $0) })
            self.draw()
        }
    }

    func draw() {
        let shown = loaded?.address == address ? loaded : nil
        layer?.backgroundColor = palette?.bgSunken.cgColor
        title.textColor = palette?.fgPrimary ?? .labelColor
        site.textColor = palette?.fgSecondary ?? .secondaryLabelColor
        picture.image = shown?.image ?? NSImage.icon("link")
        picture.contentTintColor = palette?.fgSecondary
        let address = address ?? ""
        title.stringValue = shown?.preview.title ?? (shown == nil ? String(localized: "Reading the page…") : LinkRecord.shortAddress(address))
        site.stringValue = URL(string: address)?.host() ?? address
        setAccessibilityLabel(title.stringValue + ", " + site.stringValue)
    }
}
