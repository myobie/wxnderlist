import AppKit
import WxCore

/// A search: its pills, then what's being typed, on one well that grows by a line when they don't fit. What
/// could be a pill is offered under it as you type (`QueryWords.suggestions`): Return takes the one that's surely
/// meant, Up and Down choose another, Tab or a click takes it. Backspace at the start takes the last pill off.
/// It's drawn from the query it's shown; what changes is told, and never kept here.
final class QueryField: NSView, NSTextFieldDelegate {
    static let lineHeight: CGFloat = 26
    static let gap: CGFloat = 6
    /// Room for words this wide is enough for any (they scroll); less, and they go on a line of their own.
    static let typing: CGFloat = 110
    /// Room for the caret, before a letter's typed.
    static let caret: CGFloat = 12

    let field = FocusField()
    let well = FieldWell()
    private let icon = NSImageView()
    let offered = QueryOffers()
    private(set) var pills: [QueryPill] = []
    /// At the end of the first line: Save, and ×.
    var ends: [NSView] = [] {
        didSet {
            guard ends != oldValue else { return }
            oldValue.forEach { $0.removeFromSuperview() }
            ends.forEach(addSubview)
            needsLayout = true
        }
    }
    /// One line's height, with its margins: 44 in a list, less in Settings.
    let least: CGFloat
    private(set) var query = ItemQuery()
    private var words = QueryWords()
    private var palette: Palette?
    /// Pills that stay (Completed in Completed).
    var fixed: [ItemQuery.Pill] = []
    var placeholder = String(localized: "Search")

    /// The query changed. `typing`: only the words, a letter at a time.
    var onChange: ((_ query: ItemQuery, _ typing: Bool) -> Void)?
    /// Its height, when its lines change.
    var onHeight: ((CGFloat) -> Void)?
    /// Esc with nothing offered.
    var onLeave: (() -> Void)?
    /// Typing starts or ends.
    var onFocus: ((Bool) -> Void)?
    /// What lists, people and tags are called: asked as typing starts.
    var askWords: (() -> QueryWords)?

    init(least: CGFloat = 44) {
        self.least = least
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        well.field = field
        well.radius = LinkRowMark.cardRadius
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityIdentifier("query")
        field.onFocus = { [weak self] in self?.focusChanged() }
        offered.onPick = { [weak self] in self?.take($0) }
        for view in [well, icon, field] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }
    var isTyping: Bool { field.currentEditor() != nil }

    /// Draws a query. What's being typed stays as it's typed when it says the same.
    func show(_ query: ItemQuery, words: QueryWords, palette: Palette) {
        self.query = query
        self.words = words
        self.palette = palette
        let font = palette.font(15)
        if field.font != font { field.font = font }
        field.textColor = palette.fgPrimary
        if Self.read(field.stringValue).words != query.words { field.stringValue = query.words }
        field.placeholderAttributedString = query.pills.isEmpty
            ? NSAttributedString(string: placeholder, attributes: [.foregroundColor: palette.fgSecondary, .font: font]) : nil
        icon.image = NSImage.icon("magnifyingglass", String(localized: "Search"))
        drawFocus()
        if pills.map(\.pill) != query.pills || pills.contains(where: { $0.drawn != palette.signature + words.label($0.pill) }) {
            pills.forEach { $0.removeFromSuperview() }
            pills = query.pills.map { pill in
                let view = QueryPill(pill, label: words.label(pill), palette: palette, stays: fixed.contains(pill)) { [weak self] in self?.change { $0.remove(pill) } }
                addSubview(view)
                return view
            }
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func drawFocus() {
        guard let palette else { return }
        well.fill = isTyping ? palette.bgRaised : palette.bgSunken
        well.ring = isTyping ? palette.borderSelected : nil
        needsLayout = true
        icon.contentTintColor = isTyping ? palette.buttons : palette.fgSecondary
    }

    // MARK: Layout

    /// The height its lines take at this width.
    private(set) var height: CGFloat = 0
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: max(height, least)) }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let margin = (least - Self.lineHeight) / 2, left: CGFloat = least >= 44 ? 48 : 34
        var end = bounds.width - 10
        for view in ends.reversed() {
            let size = view.intrinsicContentSize
            view.frame = NSRect(x: end - size.width, y: (least - size.height) / 2, width: size.width, height: size.height)
            end -= size.width + Self.gap
        }
        icon.frame = NSRect(x: left == 48 ? 12 : 8, y: (least - 20) / 2, width: 20, height: 20)
        var x = left, y = margin
        /// The ends are beside the first line only.
        func right() -> CGFloat { y == margin ? end : bounds.width - 10 }
        for pill in pills {
            let width = min(pill.intrinsicContentSize.width, bounds.width - left - 10)
            if x > left, x + width > right() { x = left; y += Self.lineHeight + Self.gap }
            pill.frame = NSRect(x: x, y: y, width: width, height: Self.lineHeight)
            x += width + Self.gap
        }
        // Only words that don't fit after the pills get another line: never an empty one.
        let typed = field.currentEditor()?.string ?? field.stringValue
        let room = typed.isEmpty ? (isTyping ? Self.caret : -Self.gap)
            : min(ceil((typed as NSString).size(withAttributes: [.font: field.font ?? .systemFont(ofSize: 14)]).width) + Self.caret, Self.typing)
        if x > left, right() - x < room { x = left; y += Self.lineHeight + Self.gap }
        let text = field.intrinsicContentSize.height
        field.frame = NSRect(x: x, y: y + (Self.lineHeight - text) / 2, width: max(right() - x, 0), height: text)
        let tall = y + Self.lineHeight + margin
        well.frame = NSRect(x: 0, y: 0, width: bounds.width, height: tall)
        if tall != height {
            height = tall
            invalidateIntrinsicContentSize()
            onHeight?(tall)
        }
        if !offered.isHidden { offered.place(under: self) }
    }

    // MARK: Typing

    /// What's typed, as a search: a pill written out ("due:today") counts once a space follows it, and one that's
    /// half written ("due:to") is no word to look for.
    static func read(_ text: String) -> ItemQuery {
        guard let last = text.split(whereSeparator: \.isWhitespace).last, text.last?.isWhitespace == false else { return ItemQuery(text) }
        var query = ItemQuery(String(text.dropLast(last.count)))
        let half = ["who:", "due:", "is:", "kind:", "assigned:", "by:", "list:", "tag:", "#"].contains { last.lowercased().hasPrefix($0) }
        if !half { query.words = (query.words.isEmpty ? "" : query.words + " ") + last }
        return query
    }

    func controlTextDidChange(_ obj: Notification) {
        needsLayout = true
        let typed = Self.read(field.stringValue)
        if typed.pills.isEmpty {
            var next = query
            next.words = typed.words
            tell(next, typing: true)
        } else {
            // A pill written out is one now, and leaves the words.
            field.stringValue = typed.words.isEmpty ? "" : typed.words + " "
            var next = query
            next.words = typed.words
            for pill in typed.pills { next.add(pill) }
            tell(next, typing: false)
        }
        offer()
    }

    private func tell(_ next: ItemQuery, typing: Bool) {
        guard next != query else { return }
        query = next
        onChange?(next, typing)
    }

    private func change(_ edit: (inout ItemQuery) -> Void) {
        var next = query
        edit(&next)
        tell(next, typing: false)
        if isTyping { offer() }
    }

    private func take(_ offer: QueryWords.Suggestion) {
        field.stringValue = offer.rest.isEmpty ? "" : offer.rest + " "
        change { $0.words = offer.rest; $0.add(offer.pill) }
        if !isTyping { window?.makeFirstResponder(field) }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// With pills and nothing typed it waits for a letter or ↓, so what the search finds isn't covered.
    private func offer(asked: Bool = false) {
        guard let palette, isTyping, asked || query.pills.isEmpty || !field.stringValue.isEmpty else { return offered.hide() }
        offered.show(words.suggestions(field.stringValue, in: query), palette: palette, under: self)
    }

    private func focusChanged() {
        drawFocus()
        if isTyping {
            if let askWords { words = askWords() }
            offer()
        } else {
            offered.hide()
        }
        onFocus?(isTyping)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)) where !offered.isHidden, #selector(NSResponder.moveUp(_:)) where !offered.isHidden:
            offered.move(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
        case #selector(NSResponder.moveDown(_:)): offer(asked: true)
        case #selector(NSResponder.insertNewline(_:)):
            if let chosen = offered.chosenOffer { take(chosen); return true }
            // A pill written out needs no space after it.
            let all = ItemQuery(field.stringValue)
            if !all.pills.isEmpty {
                field.stringValue = all.words
                change { q in q.words = all.words; all.pills.forEach { q.add($0) } }
            } else {
                offered.hide()
                tell(query, typing: false)
                onReturn?()
            }
        case #selector(NSResponder.insertTab(_:)):
            guard !field.stringValue.isEmpty, let offer = offered.chosenOffer ?? offered.offers.first else { return false }
            take(offer)
        case #selector(NSResponder.deleteBackward(_:)):
            guard textView.selectedRange() == NSRange(location: 0, length: 0), let last = query.pills.last, !fixed.contains(last) else { return false }
            change { $0.remove(last) }
        case #selector(NSResponder.cancelOperation(_:)):
            if offered.isHidden { onLeave?() } else { offered.hide() }
        default: return false
        }
        return true
    }

    /// Return with nothing to take.
    var onReturn: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { offered.hide() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        offered.hide()
    }
}

extension NSView {
    /// Its frame, from where what it shows goes: a label's own frame is a little wider than its text.
    var alignmentFrame: NSRect {
        get { alignmentRect(forFrame: frame) }
        set { frame = frame(forAlignmentRect: newValue) }
    }
}

/// One pill in a search: what it says, and an × that takes it off.
final class QueryPill: NSView {
    let pill: ItemQuery.Pill
    let drawn: String
    let label: String
    let text: NSTextField
    private let cross = NSButton()
    private let remove: () -> Void
    private let stays: Bool

    init(_ pill: ItemQuery.Pill, label: String, palette: Palette, stays: Bool, remove: @escaping () -> Void) {
        self.pill = pill
        self.label = label
        self.stays = stays
        self.remove = remove
        drawn = palette.signature + label
        text = NSTextField(labelWithString: label)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = palette.filterOn.cgColor
        layer?.cornerRadius = QueryField.lineHeight / 2
        text.font = palette.font(PillButton.fontSize, .semibold)
        text.textColor = palette.onFilterOn
        text.lineBreakMode = .byTruncatingTail
        addSubview(text)
        if !stays {
            cross.isBordered = false
            cross.image = NSImage.icon("xmark", side: 12)
            cross.imagePosition = .imageOnly
            cross.contentTintColor = palette.onFilterOn
            cross.target = self
            cross.action = #selector(takeOff)
            cross.refusesFirstResponder = true
            cross.setAccessibilityLabel(String(localized: "Remove \(label)"))
            cross.toolTip = String(localized: "Remove")
            addSubview(cross)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(text.intrinsicContentSize.width) + 10 + (stays ? 10 : 26), height: QueryField.lineHeight)
    }

    override func layout() {
        super.layout()
        let size = text.intrinsicContentSize
        text.alignmentFrame = NSRect(x: 10, y: (bounds.height - size.height) / 2, width: bounds.width - 10 - (stays ? 10 : 26), height: size.height)
        cross.frame = NSRect(x: bounds.width - 24, y: 3, width: 20, height: 20)
    }

    @objc func takeOff() { remove() }
}

/// The pills offered while typing a search: a solid card under the field, over whatever's there.
final class QueryOffers: NSView {
    static let rowHeight: CGFloat = 30
    static let width: CGFloat = 320

    private(set) var offers: [QueryWords.Suggestion] = []
    /// The one Return takes: the first if it's surely meant, else none until Up or Down picks one.
    private(set) var chosen: Int?
    var chosenOffer: QueryWords.Suggestion? { chosen.map { offers[$0] } }
    var onPick: ((QueryWords.Suggestion) -> Void)?
    private(set) var rows: [Row] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(String(localized: "Search for"))
    }

    required init?(coder: NSCoder) { fatalError() }
    nonisolated override var isFlipped: Bool { true }

    func show(_ offers: [QueryWords.Suggestion], palette: Palette, under field: NSView) {
        if offers != self.offers || isHidden { chosen = offers.first?.sure == true ? 0 : nil }
        self.offers = offers
        rows.forEach { $0.removeFromSuperview() }
        rows = offers.enumerated().map { i, offer in
            let row = Row(offer, palette: palette) { [weak self] in self?.onPick?(offer) }
            row.frame = NSRect(x: 4, y: 4 + CGFloat(i) * Self.rowHeight, width: 0, height: Self.rowHeight)
            addSubview(row)
            return row
        }
        layer?.backgroundColor = palette.bgRaised.cgColor
        layer?.borderColor = palette.borderSubtle.cgColor
        isHidden = offers.isEmpty
        if isHidden { removeFromSuperview() } else { place(under: field) }
        drawChosen()
    }

    /// Under the field; over it where there's no room below.
    func place(under field: NSView) {
        guard let top = field.window?.contentView else { return }
        if superview !== top { top.addSubview(self, positioned: .above, relativeTo: nil) }
        let at = field.convert(field.bounds, to: top)
        let size = NSSize(width: min(Self.width, at.width), height: CGFloat(offers.count) * Self.rowHeight + 8)
        // The window's content may count from its bottom.
        let flipped = top.isFlipped
        let below = flipped ? at.maxY + 4 : at.minY - 4 - size.height
        let above = flipped ? at.minY - 4 - size.height : at.maxY + 4
        let fits = flipped ? below + size.height <= top.bounds.height : below >= 0
        let fitsAbove = flipped ? above >= 0 : above + size.height <= top.bounds.height
        frame = NSRect(origin: NSPoint(x: at.minX, y: fits || !fitsAbove ? below : above), size: size)
        for row in rows { row.frame.size.width = size.width - 8 }
    }

    func hide() {
        offers = []
        chosen = nil
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        isHidden = true
        removeFromSuperview()
    }

    func move(_ by: Int) {
        guard !offers.isEmpty else { return }
        chosen = chosen.map { ($0 + by + offers.count) % offers.count } ?? (by > 0 ? 0 : offers.count - 1)
        drawChosen()
    }

    private func drawChosen() { for (i, row) in rows.enumerated() { row.chosen = i == chosen } }

    final class Row: NSView {
        private let pick: () -> Void
        private let palette: Palette
        private let icon = NSImageView()
        let label = NSTextField(labelWithString: ""), note = NSTextField(labelWithString: "")
        var chosen = false {
            didSet {
                layer?.backgroundColor = chosen ? palette.bgBase.cgColor : nil
                setAccessibilitySelected(chosen)
            }
        }

        init(_ offer: QueryWords.Suggestion, palette: Palette, pick: @escaping () -> Void) {
            self.pick = pick
            self.palette = palette
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 7
            icon.image = NSImage.icon(offer.symbol, side: 16)
            icon.contentTintColor = palette.fgSecondary
            label.stringValue = offer.label
            label.font = palette.font(13)
            label.textColor = palette.fgPrimary
            note.stringValue = offer.note ?? ""
            note.font = palette.font(12)
            note.textColor = palette.fgSecondary
            for view in [icon, label, note] { addSubview(view) }
            for field in [label, note] { field.lineBreakMode = .byTruncatingTail }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(offer.label)
        }

        required init?(coder: NSCoder) { fatalError() }
        nonisolated override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
            let name = label.intrinsicContentSize, more = note.intrinsicContentSize
            let width = min(ceil(name.width), bounds.width - 40)
            label.alignmentFrame = NSRect(x: 32, y: (bounds.height - name.height) / 2, width: width, height: name.height)
            let x = 32 + width + 8
            note.alignmentFrame = NSRect(x: x, y: (bounds.height - more.height) / 2, width: max(bounds.width - x - 8, 0), height: more.height)
        }

        override func mouseDown(with event: NSEvent) { pick() }
        override func accessibilityPerformPress() -> Bool { pick(); return true }
    }
}
