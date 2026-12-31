import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers
import WxCore

// The page as one text view, as on the Mac: each line of writing, each subtask's title, and
// one character for each divider, link and file (`PageFlat`), so a selection runs from block
// to block and Select All takes the whole page. Keys go by the page's rules (`PageKeys`,
// through `PageFlat`); letters typed among words are the text view's own (autocorrection and
// other languages' keyboards work as anywhere). Subtask boxes, dividers and tiles are drawn
// over the text by SwiftUI, where the text view leaves room for them (`PageOneLayout`).

/// Where the text view left room for what SwiftUI draws over it, in the view's coordinates.
@MainActor @Observable final class PageOneLayout {
    /// Dividers, links and files: their block's room.
    var objects: [String: CGRect] = [:]
    /// Subtasks: their box's place (the first line of the title), by block.
    var boxes: [String: CGRect] = [:]
    /// Tiles' picture heights (one alone, or two to a row), by block.
    var tiles: [String: CGFloat] = [:]
    /// Each block's room (all its lines), for dropping on it and swiping a subtask.
    var blocks: [String: CGRect] = [:]
    /// The lines as the text view has them, each line's room (automation finds lines by them),
    /// and the room after the last line's words.
    var lines: [PageKeys.Line] = []
    var lineRects: [CGRect] = []
    var endRect: CGRect = .zero
    /// The selection (automation reads it).
    var selection = NSRange(location: 0, length: 0)
    /// Whether "Write something here" is drawn (automation reads it).
    var hint = false
    #if DEBUG
    /// Where the caret is drawn and where it belongs, read when asked ("page-caret").
    @ObservationIgnored var caretProbe: (() -> String)?
    #endif
    /// The line the / menu goes under.
    var slashLine: CGRect?
    /// The blocks inside the selection (their tiles and boxes show they're in it).
    var inSelection: Set<String> = []
    /// How tall SwiftUI draws each tile and row (the text view leaves that much room), by block.
    @ObservationIgnored var heights: [String: CGFloat] = [:]
    /// Tells the text view a height changed.
    @ObservationIgnored var heightsChanged: () -> Void = {}

    func set(height: CGFloat, for block: String) {
        guard abs((heights[block] ?? 0) - height) > 0.5 else { return }
        heights[block] = height
        heightsChanged()
    }
}

/// The page's text: a UITextView that holds the whole page.
struct PageOneText: UIViewRepresentable {
    /// The page's lines as the store (or my draft) has them, and `PageEditing.changes` when they were read.
    let lines: [PageKeys.Line]
    let changes: Int
    /// The rows, for copying (titles of links) and the hint.
    let children: PageChildren
    let showsHint: Bool
    let swatch: Swatch
    let editing: PageEditing
    let layout: PageOneLayout
    /// Link, Photo and File (from the / menu or the bar): the detail's pickers.
    var chose: (PageSlash.Item) -> Void = { _ in }

    func makeCoordinator() -> PageOneEditor { PageOneEditor(editing: editing, layout: layout, swatch: swatch) }

    func makeUIView(context: Context) -> PageOneTextView {
        let editor = context.coordinator
        editor.children = children
        editor.chose = chose
        editor.showsHint = showsHint
        editor.show(lines, force: true)
        return editor.textView
    }

    func updateUIView(_ view: PageOneTextView, context: Context) {
        let editor = context.coordinator
        editor.chose = chose
        editor.children = children
        editor.showsHint = showsHint
        let themed = editor.swatch.appearance != swatch.appearance || editor.swatch.colors != swatch.colors
        editor.swatch = swatch
        // SwiftUI also comes with the lines of the page's last drawing (the caret's place changed,
        // say): letters typed since aren't in them, and the text view has those already.
        if changes == editing.changes {
            editor.show(lines, force: themed)
        } else if themed {
            editor.show(editor.written(editor.lines), force: true)
        }
        editor.takeFocus()
        view.setNeedsDisplay()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: PageOneTextView, context: Context) -> CGSize? {
        // (SwiftUI also asks with no width, none and endless: answered at the width it has, or
        // the text would be laid out again and again.)
        let given = proposal.width ?? 0
        let width = given > 100 && given.isFinite ? given : max(view.bounds.width, 100)
        return CGSize(width: width, height: context.coordinator.height(for: width))
    }
}

/// A divider's, link's or file's character: as wide as the page (or half, two tiles to a row)
/// and as tall as SwiftUI draws it.
nonisolated final class PageOneAttachment: NSTextAttachment {
    let block: String
    let kind: PageBlock.Kind
    nonisolated(unsafe) weak var editor: PageOneEditor?

    init(block: String, kind: PageBlock.Kind, editor: PageOneEditor) {
        self.block = block
        self.kind = kind
        self.editor = editor
        super.init(data: nil, ofType: nil)
        image = Self.blank
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Nothing drawn (SwiftUI draws it over the room left).
    nonisolated(unsafe) static let blank = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let full = max(60, (textContainer?.size.width ?? lineFrag.width) - 2 * (textContainer?.lineFragmentPadding ?? 0))
        nonisolated(unsafe) let me = editor
        let block = block, kind = kind
        let paired = MainActor.assumeIsolated { me?.slot(of: block)?.columns == 2 }
        let width = paired ? PageOneEditor.pairedWidth(full) : full
        let height = MainActor.assumeIsolated { me?.height(of: block, kind: kind) } ?? 44
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? { Self.blank }
}

/// The page's text view: the keyboard's bar, links and Backspace as every page field
/// (`PageTextView`); copying, cutting and pasting go to the page.
final class PageOneTextView: PageTextView {
    weak var editor: PageOneEditor?
    /// A held selection handle (`watchEdges`): where the finger is, in the window, which of the
    /// selection's ends it moves, and the scrolling while it's held.
    var finger: CGPoint?
    var moving: Moving?
    var edgeLink: CADisplayLink?
    let edgeWatch = PageTouchWatch()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        moveEdgeWatch()
    }

    /// While a held handle scrolls the page, the selection isn't scrolled back into view (a text
    /// view that doesn't scroll asks the to-do's scroll view to show it).
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        if edgeLink != nil { return }
        super.scrollRectToVisible(rect, animated: animated)
    }

    /// Tab and ⇧Tab on a keyboard, in a list (elsewhere they're the system's).
    override var keyCommands: [UIKeyCommand]? {
        guard inList else { return super.keyCommands }
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tabKey(_:)))
        let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(tabKey(_:)))
        tab.wantsPriorityOverSystemBehavior = true
        back.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [tab, back]
    }

    @objc func tabKey(_ command: UIKeyCommand) { _ = editor?.indent(by: command.modifierFlags.contains(.shift) ? -1 : 1) }

    override func copy(_ sender: Any?) {
        if editor?.copySelection() == true { return }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        if editor?.cutSelection() == true { return }
        super.cut(sender)
    }

    private var laidOutWidth: CGFloat = 0
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            setNeedsDisplay()
        }
        editor?.publishLayout()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        editor?.drawHint()
        // With no text at all TextKit draws nothing, its background (where the marks go) too: the
        // bullet of "- " on an empty page is drawn here (design feedback, Dec 22).
        editor?.marksOnView = editor?.storage.length == 0
        if let editor, editor.marksOnView { editor.drawMarks(origin: CGPoint(x: textContainerInset.left, y: textContainerInset.top)) }
    }

    /// The caret over its line's letters. UIKit puts it at the top of the line's whole rect, and a
    /// subtask's or a heading's rect holds its room above too: the caret sat above the words
    /// (TestFlight feedback, Dec 22).
    override func caretRect(for position: UITextPosition) -> CGRect {
        var r = super.caretRect(for: position)
        if let letters = letters(at: offset(from: beginningOfDocument, to: position)) {
            r.origin.y = letters.minY
            r.size.height = letters.height
        }
        return r
    }

    /// From the top of the letters of the caret's line to the bottom (ascender to descender), in
    /// this view; nil where there's no line yet. An empty line has no letters: its caret goes
    /// where its first letter will (the top of the line's used rect, as a subtask's box does).
    func letters(at index: Int) -> CGRect? {
        let text = textStorage.string as NSString
        let character: Int
        if index > 0, index <= text.length, text.character(at: index - 1) != 10 { character = index - 1 }
        else if index < text.length, text.character(at: index) != 10 { character = index }
        else {
            let font: UIFont
            var used: CGRect
            if index < text.length {
                used = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil)
                font = (textStorage.attribute(.font, at: index, effectiveRange: nil) as? UIFont) ?? caretFont(at: index)
            } else {
                layoutManager.ensureLayout(for: textContainer)
                used = layoutManager.extraLineFragmentUsedRect
                guard used.height > 0 else { return nil }   // (no width: it has no letters yet)
                font = caretFont(at: index)
            }
            used.origin.y += textContainerInset.top
            return CGRect(x: 0, y: used.minY.rounded(), width: 0, height: ceil(font.ascender - font.descender))
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y + textContainerInset.top
        let font = caretFont(at: index)
        return CGRect(x: 0, y: (baseline - font.ascender).rounded(), width: 0, height: ceil(font.ascender - font.descender))
    }

    /// The font of the words the caret is in: the character after it, or before it at a line's end.
    func caretFont(at index: Int) -> UIFont {
        let text = textStorage.string as NSString
        for i in [index, index - 1] where i >= 0 && i < text.length && text.character(at: i) != 10 {
            if let f = textStorage.attribute(.font, at: i, effectiveRange: nil) as? UIFont { return f }
        }
        return (typingAttributes[.font] as? UIFont) ?? font ?? .preferredFont(forTextStyle: .body)
    }
}

/// Scrolling while a selection handle is held at the edge of what shows of the page. UIKit does
/// that only in a text view that scrolls itself, and this one is inside the to-do's scroll view:
/// a handle held at the top or the bottom stopped there, so a selection couldn't grow past what
/// was on the screen (heard as a report: it could only be extended down).
extension PageOneTextView {
    enum Moving { case start, end }

    /// The watch goes on the window: a handle isn't inside the text view, so a touch on it never
    /// reaches the text view's own recognizers.
    func watchEdges() {
        _ = KeyboardUp.shared   // (it learns where the keyboard is from then on)
        let watch = edgeWatch
        watch.began = { [weak self] point in
            guard let self, isFirstResponder else { return }
            finger = point
            moving = handle(near: convert(point, from: nil))
        }
        watch.moved = { [weak self] point in
            guard let self, isFirstResponder else { return }
            finger = point
            checkEdges()
        }
        watch.ended = { [weak self] in
            self?.finger = nil
            self?.moving = nil
            self?.stopEdgeScroll()
        }
    }

    func moveEdgeWatch() {
        edgeWatch.view?.removeGestureRecognizer(edgeWatch)
        window?.addGestureRecognizer(edgeWatch)
    }

    /// The to-do's scroll view, the page's text view is in.
    var enclosingScroll: UIScrollView? {
        var view = superview
        while let v = view, !(v is UIScrollView) { view = v.superview }
        return view as? UIScrollView
    }

    /// The top and bottom of what shows of the page, in the window: under the to-do's pinned
    /// title and pills, above the keyboard.
    func shownEdges() -> (top: CGFloat, bottom: CGFloat)? {
        guard let scroll = enclosingScroll, let window else { return nil }
        let frame = scroll.convert(scroll.bounds, to: nil)
        var top = frame.minY + scroll.adjustedContentInset.top
        if (frame.minY..<frame.maxY).contains(PageEdges.pinnedBottom) { top = max(top, PageEdges.pinnedBottom) }
        var bottom = frame.maxY - scroll.adjustedContentInset.bottom
        let keyboard = KeyboardUp.shared.frame
        if KeyboardUp.shared.now, keyboard.height > 0 {
            bottom = min(bottom, window.screen.coordinateSpace.convert(keyboard, to: window).minY)
        }
        return bottom - top > PageEdges.band * 3 ? (top, bottom) : nil
    }

    /// How far into the band at the top (negative) or the bottom (positive) the finger is; 0 outside both.
    func edgeDepth(_ point: CGPoint) -> CGFloat {
        guard let (top, bottom) = shownEdges() else { return 0 }
        let band = PageEdges.band
        if point.y < top + band { return -min(band, top + band - point.y) }
        if point.y > bottom - band { return min(band, point.y - (bottom - band)) }
        return 0
    }

    /// Which of the selection's handles a touch here takes, if one: they're at its ends, the
    /// start's knob above and the end's below. (While it's dragged UIKit shows the selection
    /// growing, but changes `selectedRange` only when the finger lifts.)
    func handle(near point: CGPoint) -> Moving? {
        guard selectedRange.length > 0, let range = selectedTextRange else { return nil }
        func distance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - point.x, 0, point.x - r.maxX), max(r.minY - point.y, 0, point.y - r.maxY))
        }
        let start = distance(caretRect(for: range.start)), end = distance(caretRect(for: range.end))
        guard min(start, end) < 30 else { return nil }
        return start <= end ? .start : .end
    }

    /// A held handle in a band: the page scrolls until it leaves.
    func checkEdges() {
        guard moving != nil, let finger, edgeDepth(finger) != 0 else { return stopEdgeScroll() }
        if edgeLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(edgeTick))
            link.add(to: .main, forMode: .common)
            edgeLink = link
        }
    }

    func stopEdgeScroll() {
        edgeLink?.invalidate()
        edgeLink = nil
    }

    /// A frame of it: the page scrolls, faster deeper in the band. The handle's own drag puts the
    /// selection's end at what's under the finger.
    @objc func edgeTick() {
        guard let finger, moving != nil, let scroll = enclosingScroll else {
            return stopEdgeScroll()
        }
        let depth = edgeDepth(finger)
        guard depth != 0 else { return stopEdgeScroll() }
        let lowest = -scroll.adjustedContentInset.top
        let highest = max(lowest, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let y = min(highest, max(lowest, scroll.contentOffset.y + depth / PageEdges.band * PageEdges.fastest))
        if y != scroll.contentOffset.y { scroll.contentOffset.y = y }
    }
}

/// Where the to-do's pinned title and pills end, in the window (TaskDetailView measures it), and
/// how the page scrolls at its edges.
@MainActor enum PageEdges {
    static var pinnedBottom: CGFloat = 0
    /// How near the top or the bottom a held handle scrolls the page, and its fastest step a frame.
    static let band: CGFloat = 50
    static let fastest: CGFloat = 14
}

/// Watches a touch on the page without taking part in it: where the finger is while a selection
/// handle is dragged (the text view's own gestures do the dragging).
final class PageTouchWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var began: ((CGPoint) -> Void)?
    var moved: ((CGPoint) -> Void)?
    var ended: (() -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, numberOfTouches <= 1 { began?(touch.location(in: nil)) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { moved?(touch.location(in: nil)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        ended?()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        ended?()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The page's room for text: never cut to the view's height. (A text view that doesn't scroll makes
/// it as tall as itself, and lines past that aren't laid out: the page couldn't grow for them.)
nonisolated final class PageOneContainer: NSTextContainer {
    static let endless: CGFloat = 10_000_000
    override var size: CGSize {
        get { super.size }
        set { super.size = CGSize(width: newValue.width, height: Self.endless) }
    }
}

/// Lists' bullets and numbers and quotes' bars, beside their lines; two tiles to a row.
nonisolated final class PageOneLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    nonisolated(unsafe) weak var editor: PageOneEditor?

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Two tiles in a row (AttachmentGrid): each is a paragraph of its own, so TextKit puts the
    /// second under the first; its line moves up beside the first (as on the Mac).
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<CGRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0, let storage = textStorage else { return false }
        let index = characterIndexForGlyph(at: glyphRange.location)
        guard index < storage.length, let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? PageOneAttachment else { return false }
        let block = attachment.block
        nonisolated(unsafe) let me = editor
        guard let slot = MainActor.assumeIsolated({ me?.slot(of: block) }), slot.columns == 2 else { return false }
        let padding = textContainer.lineFragmentPadding
        let width = PageOneEditor.pairedWidth(textContainer.size.width - padding * 2) + padding * 2
        var rect = lineFragmentRect.pointee
        var used = lineFragmentUsedRect.pointee
        if slot.column == 1 {
            let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
            guard paragraph.location > 0 else { return false }
            let leftGlyph = glyphIndexForCharacter(at: paragraph.location - 1)
            let left = layoutManager.lineFragmentRect(forGlyphAt: leftGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let leftUsed = layoutManager.lineFragmentUsedRect(forGlyphAt: leftGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let x = textContainer.size.width - width
            baselineOffset.pointee += (leftUsed.minY - left.minY) - (used.minY - rect.minY)
            rect = CGRect(x: x, y: left.minY, width: rect.width, height: left.height)
            used = CGRect(x: x + (used.minX - lineFragmentRect.pointee.minX), y: leftUsed.minY, width: used.width, height: leftUsed.height)
        }
        rect.size.width = width
        used.size.width = min(used.width, width - (used.minX - rect.minX))
        lineFragmentRect.pointee = rect
        lineFragmentUsedRect.pointee = used
        return true
    }

    /// UIKit draws the text in strips, and skips a strip with no glyphs in it: an empty last line
    /// has none, so its bullet, number or quote bar was missing until a letter was typed. While
    /// drawing, a strip that holds only that line has the last glyph (the line break before it).
    override func glyphRange(forBoundingRect bounds: CGRect, in container: NSTextContainer) -> NSRange {
        let range = super.glyphRange(forBoundingRect: bounds, in: container)
        guard range.length == 0, numberOfGlyphs > 0, UIGraphicsGetCurrentContext() != nil,
              extraLineFragmentRect.intersects(bounds) else { return range }
        return NSRange(location: numberOfGlyphs - 1, length: 1)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        nonisolated(unsafe) let me = editor
        MainActor.assumeIsolated { me?.drawMarks(origin: origin) }
    }
}

/// The page's editing in one text view: its lines, keys by the page's rules, and what's
/// written (through `PageEditing`, as the fields were).
@MainActor final class PageOneEditor: NSObject, UITextViewDelegate {
    let editing: PageEditing
    let layout: PageOneLayout
    let storage = NSTextStorage()
    let layoutManager = PageOneLayoutManager()
    let textView: PageOneTextView
    var swatch: Swatch
    var children = PageChildren()
    var showsHint = false
    var chose: (PageSlash.Item) -> Void = { _ in }

    /// The page's lines as shown (the last one always writing: `trailingID` when the page ends with something else).
    private(set) var lines: [PageKeys.Line] = []
    /// The empty line after a page that ends with a subtask, divider, link or file (it isn't written while empty).
    let trailingID = UUIDv7.generate()
    /// A change made here, not typed: the text view's delegate lets it through.
    private var programmatic = false
    /// Backspace the text view makes itself (the page found it plain).
    private var plainBackspace = false
    /// The shortcut just made: Backspace next puts it back.
    private var lastShortcut: (undo: PageKeys.Undo, lines: [PageKeys.Line], caret: PageKeys.Caret)?
    /// Tiles two to a row: each tile block's slot.
    private var slots: [String: AttachmentGrid.Slot] = [:]
    private var titleSave: Task<Void, Never>?
    /// `publishLayout` is on its way (`publishSoon`).
    private var publishing = false

    #if DEBUG
    /// "drawnX,belongsX,drawnTop,drawnBottom,lettersTop,lettersBottom": the caret UIKit draws and
    /// where it belongs (in the text view), and its line's letters (the same where there's no line
    /// yet); or "none" with no caret showing.
    func caretProbe() -> String {
        guard textView.isFirstResponder, let end = textView.selectedTextRange?.end else { return "none" }
        func find(_ v: UIView) -> UIView? {
            for s in v.subviews {
                if NSStringFromClass(type(of: s)).contains("CursorView"), !s.isHidden, s.alpha > 0 || s.layer.animationKeys() != nil { return s }
                if let f = find(s) { return f }
            }
            return nil
        }
        guard let cursor = find(textView) else { return "none" }
        let drawn = cursor.convert(cursor.bounds, to: textView)
        let belongs = textView.caretRect(for: end).midX
        let letters = textView.letters(at: textView.offset(from: textView.beginningOfDocument, to: end)) ?? drawn
        return [drawn.midX, belongs, drawn.minY, drawn.maxY, letters.minY, letters.maxY].map { "\(Int($0.rounded()))" }.joined(separator: ",")
    }
    #endif

    init(editing: PageEditing, layout: PageOneLayout, swatch: Swatch) {
        self.editing = editing
        self.layout = layout
        self.swatch = swatch
        let container = PageOneContainer(size: CGSize(width: 320, height: PageOneContainer.endless))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        textView = PageOneTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 40), textContainer: container)
        super.init()
        layoutManager.editor = self
        textView.editor = self
        textView.delegate = self
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        // What's drawn stays as it was while the page gets wider or narrower (an iPad's to-do, written
        // in), never stretched; then it's drawn again (layoutSubviews).
        textView.contentMode = .topLeft
        textView.textContainerInset = UIEdgeInsets(top: D.paragraphPadding, left: 0, bottom: D.paragraphPadding, right: 0)
        textView.adjustsFontForContentSizeCategory = true
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.accessibilityIdentifier = "page-text"
        textView.accessibilityLabel = String(localized: "Page")
        textView.onBackspace = { [weak self] _ in self?.backspace() ?? false }
        textView.onPaste = { [weak self] pasteboard in self?.paste(pasteboard) ?? false }
        textView.onBlock = { [weak self] item, _ in self?.chooseBlock(item) }
        textView.onIndent = { [weak self] by in _ = self?.indent(by: by) }
        textView.watchEdges()
        layout.heightsChanged = { [weak self] in self?.relayout() }
        #if DEBUG
        layout.caretProbe = { [weak self] in self?.caretProbe() ?? "none" }
        #endif
    }

    // MARK: Lines

    /// The lines with the empty last line a page needs to be written after.
    func withTrailing(_ lines: [PageKeys.Line]) -> [PageKeys.Line] {
        guard let last = lines.last, last.isWriting else { return lines + [.text("", block: trailingID)] }
        return lines
    }

    /// The lines as they're written (without an empty trailing line nothing was typed on).
    func written(_ lines: [PageKeys.Line]) -> [PageKeys.Line] {
        guard let last = lines.last, last.block == trailingID, last.text.isEmpty, last.style == nil else { return lines }
        return Array(lines.dropLast())
    }

    /// The page as the store (or my draft) has it: drawn again unless it's what's shown
    /// already (lines whose rows aren't in the store yet, made here, are kept).
    func show(_ given: [PageKeys.Line], force: Bool = false) {
        let new = withTrailing(given)
        if !force {
            guard textView.markedTextRange == nil else { return }
            let known = Set(given.map(\.block))
            let shown = written(lines).filter { known.contains($0.block) || !($0.kind == .link || $0.kind == .file || $0.kind == .subtask) }
            if shown == given || shown == written(new) { return }
        }
        let selection = textView.selectedRange
        lines = new
        render()
        let length = storage.length
        setSelection(NSRange(location: min(selection.location, length), length: min(selection.length, max(0, length - min(selection.location, length)))))
    }

    /// The caret (or the selection's start) on the lines.
    var caret: PageKeys.Caret { PageFlat.caret(at: textView.selectedRange.location, in: lines) }

    /// The page and the caret for the rules: the selected block, and the shortcut to put back.
    func state(at index: Int? = nil) -> PageKeys.State {
        let at = PageFlat.caret(at: index ?? textView.selectedRange.location, in: lines)
        var s = PageKeys.State(lines: lines, caret: at, selected: editing.selected)
        if let last = lastShortcut, last.lines == lines, last.caret == at { s.shortcut = last.undo }
        return s
    }

    // MARK: Drawing the text

    #if DEBUG
    /// How often the whole page was set in the text view again (the unit tests check typing doesn't).
    var renders = 0
    #endif

    func render() {
        #if DEBUG
        renders += 1
        #endif
        programmatic = true
        defer { programmatic = false }
        slots = [:]
        let tiles = AttachmentGrid.slots(lines.map(isTile))
        for (i, slot) in tiles.enumerated() { if let slot { slots[lines[i].block] = slot } }
        let out = NSMutableAttributedString()
        for i in lines.indices {
            let piece = NSMutableAttributedString(attributedString: string(i))
            if i < lines.count - 1 {
                var attrs = attributes(i)
                attrs[.attachment] = nil
                piece.append(NSAttributedString(string: "\n", attributes: attrs))
            }
            out.append(piece)
        }
        storage.setAttributedString(out)
        textView.typingAttributes = attributes(caretLine)
        textView.invalidateIntrinsicContentSize()
        textView.setNeedsLayout()
        textView.setNeedsDisplay()
    }

    func isTile(_ line: PageKeys.Line) -> Bool {
        switch line.kind {
        case .file: true
        case .link: children.links.first { $0.id.lowercased() == line.ref?.lowercased() }?.isWeb ?? true
        default: false
        }
    }

    func slot(of block: String) -> AttachmentGrid.Slot? { slots[block] }

    nonisolated static func pairedWidth(_ available: CGFloat) -> CGFloat { max(30, floor((available - D.tileGap) / 2)) }

    /// How much room a divider, link or file takes (as SwiftUI draws it, once measured).
    func height(of block: String, kind: PageBlock.Kind) -> CGFloat {
        if kind == .divider { return D.dividerWeight + 2 * D.dividerMargin }
        if let h = layout.heights[block] { return h }
        guard let line = lines.first(where: { $0.block == block }), isTile(line) else { return 44 }
        return slots[block]?.columns == 2 ? D.tilePaired + 24 : D.tileWide + 24
    }

    /// A line drawn: its words in its style, or the room for what's drawn over it.
    func string(_ i: Int) -> NSAttributedString {
        let line = lines[i]
        let out: NSMutableAttributedString
        switch line.kind {
        case .text:
            out = NSMutableAttributedString(attributedString: PageStyle.attributed(.text(line.text, style: line.style, marks: line.marks, id: line.block), swatch: swatch))
        case .subtask:
            out = NSMutableAttributedString(attributedString: PageStyle.subtask(line.text, done: line.done, swatch: swatch))
        default:
            let attachment = PageOneAttachment(block: line.block, kind: line.kind, editor: self)
            out = NSMutableAttributedString(attachment: attachment)
        }
        let paragraph = self.paragraph(i)
        out.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: out.length))
        if !line.isObject, out.length == 0 { return NSAttributedString(string: "", attributes: attributes(i)) }
        return out
    }

    /// A line's attributes with no words (for the empty line and typing).
    func attributes(_ i: Int) -> [NSAttributedString.Key: Any] {
        guard lines.indices.contains(i) else { return PageStyle.base(nil, swatch: swatch) }
        let line = lines[i]
        var attrs = PageStyle.base(line.isWriting ? line.style : nil, swatch: swatch)
        attrs[.paragraphStyle] = paragraph(i)
        return attrs
    }

    /// Where a line sits: writing in from the page's edge (a list's or quote's further), a
    /// subtask's title beside its box; the room between blocks.
    func paragraph(_ i: Int) -> NSParagraphStyle {
        let line = lines[i]
        let p = ((PageStyle.base(line.isWriting ? line.style : nil, swatch: swatch)[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        let previous = i > 0 ? lines[i - 1] : nil, next = i + 1 < lines.count ? lines[i + 1] : nil
        let lastOfBlock = next?.block != line.block
        switch line.kind {
        case .text:
            let indent = D.paragraphInset + (line.style?.isList == true ? (line.style == .quote ? D.quoteIndent : D.listIndent) : 0)
            // An item under another: its tabs, then its words, its other lines under them.
            let level = PageText.level(line.text, line.style)
            p.firstLineHeadIndent = indent
            p.headIndent = indent + CGFloat(level) * D.nestIndent
            if PageText.nests(line.style) {
                p.tabStops = (0..<level).map { NSTextTab(textAlignment: .left, location: indent + CGFloat($0 + 1) * D.nestIndent) }
                p.defaultTabInterval = D.nestIndent
            }
            // (A subtask has its own room above it: as far from the writing above as below.)
            if lastOfBlock { p.paragraphSpacing = next?.kind == .subtask ? D.paragraphPadding : 2 * D.paragraphPadding }
            if previous?.block != line.block {
                p.paragraphSpacingBefore = line.style == .heading ? D.headingAbove : line.style == .subheading ? D.subheadingAbove : 0
            }
        case .subtask:
            p.firstLineHeadIndent = D.subtaskTextInset
            p.headIndent = D.subtaskTextInset
            p.tailIndent = -D.rowMarkInset
            let pad = D.subtaskPadding(subtaskAbove: previous?.kind == .subtask, subtaskBelow: next?.kind == .subtask)
            p.paragraphSpacingBefore = pad.top
            p.paragraphSpacing = pad.bottom + (next?.kind == .subtask ? 0 : D.paragraphPadding)
        default:
            p.firstLineHeadIndent = 0
            p.headIndent = 0
            p.lineSpacing = 0
            let tile = isTile(line)
            let firstOfGrid = !(previous.map(isTile) ?? false), lastOfGrid = !(next.map(isTile) ?? false)
            p.paragraphSpacingBefore = tile ? (firstOfGrid ? 8 : (slots[line.block]?.column == 1 ? 0 : D.tileGap)) : 0
            p.paragraphSpacing = tile && lastOfGrid ? 8 : (line.kind == .link && !tile ? 8 : 0)
        }
        return p
    }

    /// The line the caret is on.
    var caretLine: Int { PageFlat.caret(at: textView.selectedRange.location, in: lines).line }

    /// One line's look again (its words unchanged): marks moved by typing, an address typed.
    func restyle(_ i: Int) {
        guard lines.indices.contains(i), textView.markedTextRange == nil else { return }
        let start = PageFlat.starts(lines)[i]
        let drawn = string(i)
        let range = NSRange(location: start, length: drawn.length)
        guard NSMaxRange(range) <= storage.length, (storage.string as NSString).substring(with: range) == drawn.string else { return }
        programmatic = true
        let selection = textView.selectedRange
        storage.beginEditing()
        drawn.enumerateAttributes(in: NSRange(location: 0, length: drawn.length)) { attrs, r, _ in
            storage.setAttributes(attrs, range: NSRange(location: start + r.location, length: r.length))
        }
        storage.endEditing()
        textView.selectedRange = selection
        programmatic = false
    }

    /// Where the selection was last (which way the caret moved: `settleCaret`).
    private var lastSelection = NSRange(location: 0, length: 0)

    func setSelection(_ range: NSRange) {
        programmatic = true
        textView.selectedRange = range
        programmatic = false
        lastSelection = range
        textView.typingAttributes = attributes(caretLine)
        publishSelection()
    }

    // MARK: Size and what's drawn over the text

    func height(for width: CGFloat) -> CGFloat {
        if abs(textView.bounds.width - width) > 0.5 {
            textView.frame.size.width = width
            publishSoon()
        }
        layoutManager.ensureLayout(for: textView.textContainer)
        var used = layoutManager.usedRect(for: textView.textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty { used = used.union(extra) }
        return max(96, ceil(used.maxY + textView.textContainerInset.top + textView.textContainerInset.bottom))
    }

    func relayout() {
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        textView.invalidateIntrinsicContentSize()
        textView.setNeedsLayout()
    }

    /// The view isn't always laid out for a new width (scrolled out of sight as it changed): the
    /// boxes stayed where the old width had them. Later, as SwiftUI is measuring now.
    private func publishSoon() {
        guard !publishing else { return }
        publishing = true
        DispatchQueue.main.async { [weak self] in
            self?.publishing = false
            self?.publishLayout()
        }
    }

    /// Where the tiles, dividers and subtask boxes go.
    func publishLayout() {
        let inset = textView.textContainerInset
        var objects: [String: CGRect] = [:]
        var boxes: [String: CGRect] = [:]
        let starts = PageFlat.starts(lines)
        for (i, line) in lines.enumerated() {
            let start = starts[i]
            if line.isObject {
                guard start < storage.length else { continue }
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: 1), actualCharacterRange: nil)
                var r = layoutManager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
                r.origin.x += inset.left
                r.origin.y += inset.top
                objects[line.block] = r
            } else if line.kind == .subtask {
                let r = firstLineRect(at: start)
                boxes[line.block] = CGRect(x: D.subtaskBoxInset, y: r.minY, width: D.subtaskBox, height: r.height)
            }
        }
        var tiles: [String: CGFloat] = [:]
        for (block, slot) in slots { tiles[block] = slot.columns == 2 ? D.tilePaired : D.tileWide }
        if layout.tiles != tiles { layout.tiles = tiles }
        if layout.objects != objects { layout.objects = objects }
        var rects: [CGRect] = []
        for (i, line) in lines.enumerated() {
            if line.isObject { rects.append(objects[line.block] ?? .zero); continue }
            let start = starts[i]
            var r = firstLineRect(at: start)
            if line.length > 0, start < storage.length {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: line.length), actualCharacterRange: nil)
                layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in r = r.union(used.offsetBy(dx: inset.left, dy: inset.top)) }
            }
            // From where its words start (the room beside them isn't the line's).
            let left = paragraph(i).headIndent
            if r.minX < left { r = CGRect(x: left, y: r.minY, width: max(1, r.maxX - left), height: r.height) }
            rects.append(r)
        }
        var blocks: [String: CGRect] = [:]
        for (line, r) in zip(lines, rects) { blocks[line.block] = blocks[line.block].map { $0.union(r) } ?? r }
        if layout.blocks != blocks { layout.blocks = blocks }
        #if DEBUG
        if layout.lines != lines { layout.lines = lines }
        if layout.lineRects != rects { layout.lineRects = rects }
        if let last = rects.last {
            let x = min(last.maxX + 4, textView.bounds.width - 24)
            let end = CGRect(x: x, y: last.minY, width: max(20, textView.bounds.width - x), height: max(last.height, 20))
            if layout.endRect != end { layout.endRect = end }
        }
        #endif
        if layout.boxes != boxes { layout.boxes = boxes }
        publishSlash()
    }

    /// The first line of the line of the page starting at `start` (the empty last line too).
    func firstLineRect(at start: Int) -> CGRect {
        let inset = textView.textContainerInset
        // (The empty last line has no place until everything before it is laid out.)
        layoutManager.ensureLayout(for: textView.textContainer)
        var r: CGRect
        if start >= storage.length {
            r = layoutManager.extraLineFragmentRect
            if r.isEmpty, storage.length == 0 { r = CGRect(x: 0, y: 0, width: textView.bounds.width, height: PageStyle.lineHeight(nil)) }
        } else {
            r = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
        }
        return r.offsetBy(dx: inset.left, dy: inset.top)
    }

    func publishSelection() {
        textView.inList = lines.indices.contains(caretLine) && PageText.nests(lines[caretLine].style)
        let range = textView.selectedRange
        #if DEBUG
        if layout.selection != range { layout.selection = range }
        #endif
        var inside = Set<String>()
        if range.length > 0 {
            for (i, start) in PageFlat.starts(lines).enumerated() where (lines[i].isObject || lines[i].kind == .subtask) && start >= range.location && start < NSMaxRange(range) {
                inside.insert(lines[i].block)
            }
        }
        if layout.inSelection != inside { layout.inSelection = inside }
    }

    /// The / menu goes under its line.
    func publishSlash() {
        var at: CGRect?
        if let slash = editing.slash, let i = lines.firstIndex(where: { $0.block == slash.block }) {
            let line = PageKeys.caret(block: slash.block, offset: slash.start, in: lines)?.line ?? i
            at = firstLineRect(at: PageFlat.starts(lines)[line])
        }
        if layout.slashLine != at { layout.slashLine = at }
    }

    /// Bullets, numbers and quotes' bars beside their lines.
    func drawMarks(origin: CGPoint) {
        let starts = PageFlat.starts(lines)
        var numbering = PageText.Numbering()
        let font = PageStyle.font(nil, design: swatch.appearance.font.systemDesign)
        for (i, line) in lines.enumerated() {
            guard line.isWriting, let style = line.style, style.isList else { continue }
            let start = starts[i]
            var rect: CGRect
            if start >= storage.length {
                rect = layoutManager.extraLineFragmentRect
            } else {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: max(1, line.length)), actualCharacterRange: nil)
                rect = .null
                layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in rect = rect.union(used) }
                if line.length == 0 { rect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil) }
            }
            guard !rect.isNull, !rect.isEmpty || rect.height > 0 else { continue }
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            if style == .quote {
                UIColor(swatch.fillBase).setFill()
                UIBezierPath(roundedRect: CGRect(x: D.paragraphInset, y: rect.minY, width: D.quoteBar, height: rect.height), cornerRadius: D.quoteBar / 2).fill()
                continue
            }
            let level = PageText.level(line.text, style)
            let marker = PageText.marker(style, level: level, number: numbering.next(block: line.block, level: level))
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(swatch.fgSecondary)]
            let firstLine = start >= storage.length ? rect : layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
            (marker as NSString).draw(at: CGPoint(x: D.paragraphInset + 8 + CGFloat(level) * D.nestIndent, y: firstLine.minY), withAttributes: attrs)
        }
    }

    /// Whether "Write something here" shows: on the last line while nothing is written.
    var hintShows: Bool {
        guard showsHint, let last = lines.last, last.isWriting, last.text.isEmpty, last.style == nil else { return false }
        return textView.markedTextRange == nil
    }
    /// Whether the text view last drew the hint: typing doesn't draw the view again, so the hint
    /// is redrawn when it should come or go.
    private var hintDrawn = false

    /// Whether the text view last drew the marks itself (with no text, TextKit draws none): once
    /// there's text, TextKit draws them, so the view's go.
    var marksOnView = false

    func updateHint() {
        if hintShows != hintDrawn || (marksOnView && storage.length > 0) { textView.setNeedsDisplay() }
    }

    /// "Write something here" on the last line while nothing is written.
    func drawHint() {
        hintDrawn = hintShows
        #if DEBUG
        let drawn = hintDrawn
        DispatchQueue.main.async { [layout] in if layout.hint != drawn { layout.hint = drawn } }
        #endif
        guard hintDrawn, let last = lines.last, last.isWriting else { return }
        let r = firstLineRect(at: PageFlat.starts(lines)[lines.count - 1])
        let attrs: [NSAttributedString.Key: Any] = [.font: PageStyle.font(nil, design: swatch.appearance.font.systemDesign), .foregroundColor: UIColor(swatch.fgTertiary)]
        (PageView.placeholder as NSString).draw(at: CGPoint(x: D.paragraphInset, y: r.minY), withAttributes: attrs)
    }

    // MARK: Keys

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if programmatic || plainBackspace { return true }
        // Another language's keyboard composing: what it makes is read once it's typed.
        if view.markedTextRange != nil { return true }
        // Backspace on one character: UIKit asks here first, then calls deleteBackward, where the
        // page's rules for it are (`backspace`).
        let selection = view.selectedRange
        if text.isEmpty, selection.length == 0, range.length > 0, NSMaxRange(range) == selection.location,
           (storage.string as NSString).rangeOfComposedCharacterSequence(at: range.location).length == range.length { return true }
        if text == "\t", indent(by: 1, range) { return false }
        if text == "\n", range.length == 0, let slash = editing.slash {
            if let first = PageSlash.items(matching: slash.query).first { choose(first) }
            return false
        }
        let old = lines
        let edit = PageFlat.replace(range, with: text, in: state(at: range.location))
        if edit.plain {
            lines = edit.state.lines
            lastShortcut = nil
            editing.write(PageKeys.State(lines: written(lines), caret: edit.state.caret), from: written(old), links: [:], typing: true)
            return true
        }
        apply(edit, from: old)
        return false
    }

    /// Tab (1), ⇧Tab (-1) and the bar's buttons: the item the caret is in, or those in the selection,
    /// a level deeper or less. False: no list item there.
    func indent(by step: Int, _ range: NSRange? = nil) -> Bool {
        guard textView.markedTextRange == nil,
              let done = PageFlat.indent(range ?? textView.selectedRange, by: step, in: state()) else { return false }
        apply(done.edit, from: lines)
        setSelection(done.range)
        return true
    }

    /// The caret is never among the tabs before an item's words (`PageFlat.pastTabs`).
    private func settleCaret() {
        let now = textView.selectedRange, old = lastSelection
        lastSelection = now
        guard now.length == 0, textView.markedTextRange == nil, PageText.nests(lines.indices.contains(caretLine) ? lines[caretLine].style : nil),
              let at = PageFlat.pastTabs(now.location, from: old.length == 0 ? old.location : -1, in: storage.string) else { return }
        setSelection(NSRange(location: at, length: 0))
    }

    /// Backspace: the page's rules (a selection goes at once, rows and all). True: the page took it.
    func backspace() -> Bool {
        guard textView.markedTextRange == nil else { return false }
        let old = lines
        let edit = PageFlat.backspace(textView.selectedRange, in: state())
        if edit.plain {
            lines = edit.state.lines
            lastShortcut = nil
            editing.write(PageKeys.State(lines: written(lines), caret: edit.state.caret), from: written(old), links: [:], typing: true)
            plainBackspace = true
            DispatchQueue.main.async { [weak self] in self?.plainBackspace = false }
            return false
        }
        apply(edit, from: old)
        return true
    }

    /// A change the page made: drawn, the caret placed, written.
    func apply(_ edit: PageFlat.Edit, from old: [PageKeys.Line]) {
        lines = withTrailing(edit.state.lines)
        render()
        let caret = PageKeys.clamped(edit.state.caret, lines)
        setSelection(NSRange(location: PageFlat.index(of: caret, in: lines), length: 0))
        lastShortcut = edit.state.shortcut.map { ($0, lines, caret) }
        editing.write(PageKeys.State(lines: written(lines), caret: caret, selected: edit.state.selected), from: written(old), links: edit.links, typing: false)
        updateSlash()
        scheduleTitles()
    }

    func textViewDidChange(_ view: UITextView) {
        guard !programmatic else { return }
        plainBackspace = false
        reconcile()
        if view.markedTextRange == nil { restyle(caretLine) }
        textView.invalidateIntrinsicContentSize()
        textView.setNeedsLayout()
        updateSlash()
        scheduleTitles()
        updateHint()
    }

    /// What the text view changed without asking (another language's keyboard, dictation,
    /// autocorrection): read from the difference, by the same rules.
    func reconcile() {
        let have = storage.string as NSString, want = PageFlat.string(lines) as NSString
        guard !have.isEqual(to: want as String) else { return }
        var prefix = 0
        while prefix < have.length, prefix < want.length, have.character(at: prefix) == want.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < have.length - prefix, suffix < want.length - prefix,
              have.character(at: have.length - 1 - suffix) == want.character(at: want.length - 1 - suffix) { suffix += 1 }
        let range = NSRange(location: prefix, length: want.length - prefix - suffix)
        let text = have.substring(with: NSRange(location: prefix, length: have.length - prefix - suffix))
        let old = lines
        let edit = PageFlat.replace(range, with: text, in: state(at: prefix))
        if edit.plain || textView.markedTextRange != nil {
            if !edit.plain { return }
            lines = edit.state.lines
            editing.write(PageKeys.State(lines: written(lines), caret: edit.state.caret), from: written(old), links: [:], typing: true)
        } else {
            apply(edit, from: old)
        }
    }

    func textViewDidChangeSelection(_ view: UITextView) {
        guard !programmatic else { return }
        settleCaret()
        // Moving the caret leaves a selected block and a shortcut.
        if editing.selected != nil { editing.selected = nil }
        textView.typingAttributes = attributes(caretLine)
        publishSelection()
        updateSlash()
    }

    func textViewDidBeginEditing(_ view: UITextView) { editing.active = "page" }

    func textViewDidEndEditing(_ view: UITextView) {
        editing.active = nil
        editing.slash = nil
        editing.commitTitles()
        editing.dropUntitled()
        editing.flush()
    }

    /// Titles typed are written after a pause (renaming as you type would write each letter).
    func scheduleTitles() {
        titleSave?.cancel()
        titleSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.editing.commitTitles()
        }
    }

    /// The / menu while the caret ends a line that's "/" and letters.
    func updateSlash() {
        let c = caret
        var slash: PageSlash?
        if textView.selectedRange.length == 0, lines.indices.contains(c.line) {
            let line = lines[c.line]
            if line.isWriting, line.block != trailingID || !line.text.isEmpty, c.offset == line.length, line.text.hasPrefix("/"),
               line.text.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
               let (block, offset) = PageKeys.offset(of: PageKeys.Caret(line: c.line, offset: 0), in: lines) {
                slash = PageSlash(block: block, start: offset, query: String(line.text.dropFirst()))
            }
        }
        if editing.slash != slash { editing.slash = slash }
        publishSlash()
    }

    func choose(_ item: PageSlash.Item) {
        editing.flush()
        let then = editing.chooseSlash(item)
        refresh()
        chose(then)
    }

    /// A change made through the page's editing, shown now: a letter typed before SwiftUI draws
    /// the page again goes on the changed line.
    func refresh() {
        show(editing.lines)
        takeFocus()
    }

    /// The keyboard's bar or the selection menu: what the caret's line becomes.
    func chooseBlock(_ item: PageSlash.Item) {
        let c = caret
        guard lines.indices.contains(c.line) else { return }
        let line = lines[c.line]
        editing.flush()
        let then: PageSlash.Item
        if line.block == trailingID, line.text.isEmpty, line.style == nil {
            then = editing.applyBlock(item, in: PageEditing.endID, caret: 0)
        } else if line.kind == .subtask {
            then = item
        } else if let (block, offset) = PageKeys.offset(of: c, in: lines) {
            then = editing.applyBlock(item, in: block, caret: offset)
        } else { return }
        refresh()
        chose(then)
    }

    /// The caret where the page's editing put it (a block made, the + menu's subtask, a tap below the page).
    func takeFocus() {
        guard let focus = editing.focus else { return }
        var index: Int?
        if focus.id == PageEditing.endID {
            index = storage.length
        } else if let i = lines.firstIndex(where: { $0.block == focus.id }) {
            if lines[i].kind == .subtask {
                index = PageFlat.starts(lines)[i] + min(focus.caret, lines[i].length)
            } else if let c = PageKeys.caret(block: focus.id, offset: focus.caret, in: lines) {
                index = PageFlat.index(of: c, in: lines)
            }
        }
        guard let index else { return }
        editing.focus = nil
        if textView.isFirstResponder {
            setSelection(NSRange(location: min(index, storage.length), length: 0))
            updateSlash()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.textView.isFirstResponder { self.textView.becomeFirstResponder() }
            self.setSelection(NSRange(location: min(index, self.storage.length), length: 0))
            self.updateSlash()
        }
    }

    // MARK: Copy, cut, paste

    /// Copy: a selection across lines (or with a divider, link or file in it) as Markdown;
    /// within one line's words, as the text view copies. True: copied here.
    func copySelection() -> Bool {
        let range = textView.selectedRange
        guard range.length > 0 else { return false }
        let a = PageFlat.caret(at: range.location, in: lines), b = PageFlat.caret(at: NSMaxRange(range), in: lines)
        guard a.line != b.line || lines[a.line].isObject else { return false }
        Session.pasteboard.string = PageFlat.markdown(range, of: lines, children: children)
        return true
    }

    func cutSelection() -> Bool {
        guard copySelection() else { return false }
        let old = lines
        apply(PageFlat.backspace(textView.selectedRange, in: state()), from: old)
        return true
    }

    /// A paste: a picture or files go on the page as files; text by the page's rules (lines of
    /// Markdown make their blocks, an address alone a link), over the selection.
    func paste(_ pasteboard: UIPasteboard) -> Bool {
        switch PagePaste.decide(hasImage: pasteboard.hasImages, urls: pasteboard.urls ?? [], text: pasteboard.string) {
        case .picture:
            guard let data = pasteboard.image?.uprightPNG, let url = AttachButtons.keep(data, name: "Pasted Image.png") else { return false }
            putFiles([url])
            return true
        case .files(let urls):
            let copies = urls.compactMap { url -> URL? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let copy = AttachButtons.uploadFolder().appendingPathComponent(url.lastPathComponent)
                return (try? FileManager.default.copyItem(at: url, to: copy)) != nil ? copy : nil
            }
            guard !copies.isEmpty else { return false }
            putFiles(copies)
            return true
        case .text, .nothing:
            guard let text = pasteboard.string, !text.isEmpty else { return true }
            let range = textView.selectedRange
            let old = lines
            let edit = PageFlat.replace(range, with: text.replacingOccurrences(of: "\r\n", with: "\n"), in: state(at: range.location))
            apply(edit, from: old)
            return true
        }
    }

    /// Files put on the page at the caret (over a selection).
    func putFiles(_ urls: [URL]) {
        let refs = editing.attach(urls)
        let old = lines
        var s = state()
        let range = textView.selectedRange
        if range.length > 0 { s = PageFlat.replace(range, with: "", in: s).state }
        if case .changed(let change) = PageKeys.press(.files(refs), s) {
            apply(PageFlat.Edit(state: change.state, links: change.links, plain: false), from: old)
        }
    }

    /// The selection's menu: Cut, Copy and the rest, then what the line can become.
    func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let blocks = PageSlash.barItems.filter { ![.link, .photo, .file].contains($0) }.map { item in
            UIAction(title: item.title, image: UIImage.icon(item.symbol)) { [weak self] _ in self?.chooseBlock(item) }
        }
        return UIMenu(children: suggestedActions + [UIMenu(options: .displayInline, children: blocks)])
    }
}

/// Draws `content` in a view of its own: what it reads (observable) draws only it again.
struct Observing<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

// MARK: - Dragging and swiping

/// A block that can be picked up (a long press that moves; its menu opens first). Nil: one the page doesn't place yet.
struct PagePickup<Picked: View>: ViewModifier {
    let id: String?
    @Binding var dragging: String?
    /// What's under the finger while it's dragged (nil: the block as it's drawn).
    let picked: (() -> Picked)?

    init(id: String?, dragging: Binding<String?>, @ViewBuilder picked: @escaping () -> Picked) {
        (self.id, _dragging, self.picked) = (id, dragging, picked)
    }

    init(id: String?, dragging: Binding<String?>) where Picked == EmptyView {
        (self.id, _dragging, picked) = (id, dragging, nil)
    }

    func body(content: Content) -> some View {
        // SwiftUI's draggable, not onDrag: with onDrag the long-press menu never finishes
        // animating (the app never idles while it's open).
        if let id, let picked {
            content.draggable(pickUp(id), preview: picked)
        } else if let id {
            content.draggable(pickUp(id))
        } else {
            content
        }
    }

    /// Called when the drag begins (draggable's payload is made then).
    func pickUp(_ id: String) -> PageBlockItem {
        dragging = id
        return PageBlockItem(id: id)
    }
}

/// A block dropped on the page: before the block it's over on its top half, after it on its bottom half.
struct PageDrop: DropDelegate {
    let layout: PageOneLayout
    let blocks: [PageBlock]
    @Binding var dragging: String?
    @Binding var dropAt: PageDropAt?
    let move: (String, String?) -> Void

    /// The block nearest `point`, and which side of its middle that is.
    func target(_ point: CGPoint) -> PageDropAt? {
        func distance(_ r: CGRect) -> CGFloat { max(r.minY - point.y, point.y - r.maxY, 0) }
        let rooms = blocks.compactMap { b in layout.blocks[b.id].map { (b.id, $0) } }
        // Two tiles in a row are as near: the one under the finger.
        let nearest = rooms.min { a, b in
            let (x, y) = (distance(a.1), distance(b.1))
            return x == y ? abs(a.1.midX - point.x) < abs(b.1.midX - point.x) : x < y
        }
        return nearest.map { PageDropAt(rowID: $0.0, below: point.y > $0.1.midY) }
    }

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard dragging != nil else { return DropProposal(operation: .forbidden) }
        let at = target(info.location)
        if dropAt != at { dropAt = at }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { dropAt = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil; dropAt = nil }
        guard let id = dragging, let at = target(info.location) else { return false }
        move(id, PageText.dropTarget(on: at.rowID, below: at.below, in: blocks))
        return true
    }
}
