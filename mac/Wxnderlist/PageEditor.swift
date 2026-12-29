import AppKit
import Quartz
import UniformTypeIdentifiers
import WxCore

/// The detail page (how every to-do opens): one editor that holds the
/// to-do's page, its blocks in order (docs/architecture.md, ### page).
///
/// How it works: the page is drawn in one text view, a paragraph per line.
/// Writing is text; each paragraph carries its block's id and style as
/// attributes, so lines of one block stay one block. A subtask is a
/// paragraph of its own (its title, typed in place; a box drawn in front).
/// Files, links and dividers are one attachment character each, on a
/// line of their own. Children no block places are drawn after, in a second
/// view; when the page doesn't end with writing, a third view after them is
/// where writing goes (`end`): typing there places what's above it first.
///
/// Saving reads the view back as blocks and writes the edits from the page as
/// it was when the view was last in step with the store (`PageText.edits`,
/// `SyncEngine.editPage(taskID:from:_:)`), so a remote edit that arrives
/// while you type is kept. What's drawn comes from the store (the page and
/// the to-do's children) plus what's being typed. Opening a to-do never
/// writes anything.
final class PageEditor: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    let model: AppModel
    let taskID: String
    /// The page's blocks (editable).
    let storage = NSTextStorage()
    let textView: PageTextView
    /// Children no block places, drawn after (not editable).
    let leftoverStorage = NSTextStorage()
    let leftovers: PageTextView
    /// Where writing goes after everything, when the page doesn't end with writing.
    let endStorage = NSTextStorage()
    let endView: PageTextView
    static let hint = String(localized: "Write something here")
    let placeholder = ClickThroughLabel(labelWithString: PageEditor.hint)
    private var textHeight: NSLayoutConstraint!
    private var leftoverHeight: NSLayoutConstraint!
    private var leftoverGap: NSLayoutConstraint!
    private var endHeight: NSLayoutConstraint!
    private var placeholderTop: NSLayoutConstraint!

    /// The to-do's children as the store has them (without `hiding`).
    private(set) var children = PageChildren()
    /// Files drawn elsewhere, by id: a file item's own file shows above its page.
    var hiding: Set<String> = []
    /// What each child looks like, by "kind:id".
    private var looks: [String: EmbedLook] = [:]
    /// Rows made here that the store doesn't have yet (drawn until it does).
    private var drafts: [String: PageDraft] = [:]
    /// Rows deleted from the page here: undo brings them back (as new rows).
    private var deleted: [String: PageDraft] = [:]
    /// The children the page showed after the last edit (to see what an edit removed).
    private var shownChildren = Set<String>()
    /// The leftovers drawn now (redrawn only when they change).
    private var shownLeftovers: [String] = []
    private var shownLeftoverLooks: [EmbedLook] = []
    private var shownLeftoverKinds: [PageBlock.Kind] = []

    /// Where editing began: the stored page when the view was last in step with the store.
    private var base: PageBase?
    /// The blocks the view drew then (a block it didn't draw is kept as it is when saving).
    private var drawnIDs = Set<String>()
    /// Subtask titles as drawn (a save renames only what was typed).
    private var drawnTitles: [String: String] = [:]
    /// The empty last line: which block it is (it has no characters to say so).
    private var trailing: ParagraphInfo?
    /// The block the last line follows when `trailing` was set (it holds only while that's so).
    private var trailingAfter: String?
    /// The block selected by Backspace (a ring); Backspace or Delete again deletes it.
    private(set) var selectedBlock: String?
    /// Something was typed (or placed) since the last save.
    private var dirty = false
    private var saveTask: Task<Void, Never>?
    private var saving = 0
    private var session: PageSession?
    /// A change made by code (not typed): the delegate lets it through as is.
    private var programmatic = false
    /// The page's own undo (typing, placing and deleting blocks).
    private let undo = UndoManager()

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        textView = Self.makeTextView(storage)
        leftovers = Self.makeTextView(leftoverStorage)
        endView = Self.makeTextView(endStorage)
        super.init(frame: .zero)
        // Quitting: what's typed is saved now, not after the pause (AppModel.finishEditing).
        NotificationCenter.default.addObserver(self, selector: #selector(finishEditing), name: .finishEditing, object: nil)

        for view in [textView, endView] {
            view.editor = self
            view.delegate = self
            view.isEditable = true
            view.isSelectable = true
            view.allowsUndo = true
        }
        for view in [textView, leftovers] { (view.layoutManager as? PageLayoutManager)?.editor = self }
        textView.setAccessibilityLabel(String(localized: "Page"))
        endView.setAccessibilityLabel(String(localized: "Write after everything"))
        endView.isEnd = true
        storage.delegate = self
        leftovers.editor = self
        leftovers.isLeftovers = true
        leftovers.isEditable = false
        leftovers.isSelectable = true  // to get clicks (a click on a title types in it; elsewhere: writing at the end)
        leftovers.setAccessibilityLabel(String(localized: "Not on the page yet"))

        placeholder.isSelectable = false
        // The hint wraps to the page's width.
        placeholder.lineBreakMode = .byWordWrapping
        placeholder.maximumNumberOfLines = 0
        placeholder.cell?.wraps = true
        placeholder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [textView, leftovers, endView, placeholder] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        textHeight = textView.heightAnchor.constraint(equalToConstant: 30)
        leftoverHeight = leftovers.heightAnchor.constraint(equalToConstant: 0)
        leftoverGap = leftovers.topAnchor.constraint(equalTo: textView.bottomAnchor, constant: 0)
        endHeight = endView.heightAnchor.constraint(equalToConstant: 0)
        placeholderTop = placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: PageTextView.inset.height)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textHeight,
            leftoverGap,
            leftovers.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftovers.trailingAnchor.constraint(equalTo: trailingAnchor),
            leftoverHeight,
            endView.topAnchor.constraint(equalTo: leftovers.bottomAnchor),
            endView.leadingAnchor.constraint(equalTo: leadingAnchor),
            endView.trailingAnchor.constraint(equalTo: trailingAnchor),
            endView.bottomAnchor.constraint(equalTo: bottomAnchor),
            endHeight,
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PageTextView.inset.width + PageEmbedDrawing.writingStart),
            // The page is at least 96 tall.
            heightAnchor.constraint(greaterThanOrEqualToConstant: DetailLayout.pageMinHeight),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            placeholderTop,
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    static func makeTextView(_ storage: NSTextStorage) -> PageTextView {
        // TextKit 1 (a layout manager), which draws attachment cells and the rows behind subtasks.
        let layout = PageLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = PageTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 30), textContainer: container)
        view.isRichText = true
        view.importsGraphics = false
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = PageTextView.checksSpelling
        view.isAutomaticTextReplacementEnabled = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = PageTextView.inset
        view.focusRingType = .none
        return view
    }

    var palette: Palette { model.palette }

    // MARK: - Paragraphs

    /// Which block a paragraph of writing is: its id, text or subtask, its style, a subtask's row.
    struct ParagraphInfo: Equatable {
        var block: String
        var kind: PageBlock.Kind
        var style: PageBlock.Style?
        var ref: String?

        static func text(_ style: PageBlock.Style? = nil) -> ParagraphInfo { ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: style) }
        static func subtask(ref: String) -> ParagraphInfo { ParagraphInfo(block: UUIDv7.generate(), kind: .subtask, ref: ref) }
    }

    /// A line of the page: its text (without the newline), the range with the
    /// newline, and what it is (an attachment, or writing or a subtask).
    struct Paragraph {
        var range: NSRange
        var enclosing: NSRange
        var attachment: PageAttachment?
        var info: ParagraphInfo?
        var isBlock: Bool { attachment != nil || info?.kind == .subtask }
        var blockID: String? { attachment?.blockID ?? info?.block }
    }

    func paragraphs(_ s: NSTextStorage? = nil, resolveFinal: Bool = true) -> [Paragraph] {
        let s = s ?? storage
        let text = s.string as NSString
        var out: [Paragraph] = []
        var start = 0
        while true {
            let search = NSRange(location: start, length: text.length - start)
            let newline = text.range(of: "\n", options: [], range: search)
            let end = newline.location == NSNotFound ? text.length : newline.location
            let range = NSRange(location: start, length: end - start)
            let enclosing = NSRange(location: start, length: end - start + (newline.location == NSNotFound ? 0 : 1))
            var p = Paragraph(range: range, enclosing: enclosing)
            if range.length == 1, let a = s.attribute(.attachment, at: start, effectiveRange: nil) as? PageAttachment {
                p.attachment = a
            } else if enclosing.length > 0 {
                p.info = info(s.attributes(at: start, effectiveRange: nil))
            }
            out.append(p)
            if newline.location == NSNotFound { break }
            start = NSMaxRange(newline)
        }
        if resolveFinal, s === storage, let last = out.indices.last, out[last].enclosing.length == 0 {
            out[last].info = finalInfo(out)
        }
        return out
    }

    func info(_ attrs: [NSAttributedString.Key: Any]) -> ParagraphInfo? {
        guard let block = attrs[.pageBlock] as? String, let kind = (attrs[.pageKind] as? String).flatMap(PageBlock.Kind.init(rawValue:)),
              attrs[.attachment] == nil else { return nil }
        return ParagraphInfo(block: block, kind: kind, style: (attrs[.pageStyle] as? String).flatMap(PageBlock.Style.init(rawValue:)), ref: attrs[.pageRef] as? String)
    }

    /// The empty last line: the block set for it (while it follows the same
    /// block), else another line of the writing above it (a paragraph or a
    /// list), else a new paragraph. A new one is remembered (`trailing`), so every
    /// read after this one gives the line the same block id: reading the lines
    /// (`paragraphs()`) can set it.
    func finalInfo(_ paragraphs: [Paragraph]) -> ParagraphInfo? {
        let previous = paragraphs.count > 1 ? paragraphs[paragraphs.count - 2] : nil
        if storage.length == 0 { return trailing }
        if let trailing, trailingAfter == previous?.blockID { return trailing }
        if let info = previous?.info, info.kind == .text, info.style == nil || info.style?.isList == true { return info }
        let new = ParagraphInfo.text()
        trailing = new
        trailingAfter = previous?.blockID
        return new
    }

    /// What the empty last line shows before anything is typed on it: a subtask's box,
    /// a list item's bullet or number, a quote's bar (not a number: it isn't numbered).
    enum EmptyLineMark: Equatable { case box, bullet, number, quoteBar }

    static func emptyLineMark(_ info: ParagraphInfo?) -> EmptyLineMark? {
        guard let info else { return nil }
        if info.kind == .subtask { return .box }
        switch info.style {
        case .bullet: return .bullet
        case .number: return .number
        case .quote: return .quoteBar
        default: return nil
        }
    }

    /// The hint ("Write something here") shows in the last writing place while nothing is written
    /// (as `PageText.showsHint`): under files and links, but not once there's a subtask, a divider
    /// or a line made something ("- " on an empty page makes a list item with no characters yet,
    /// and the hint would sit on top of its bullet).
    var hintShows: Bool {
        let ns = storage.string as NSString
        let typing = endView.isHidden ? paragraphs(resolveFinal: false).last?.range.length ?? 0 : endStorage.length
        let lines = paragraphs(resolveFinal: false).lazy.map { p in
            p.attachment.map { PageKeys.Line(block: "", kind: $0.kind) }
                ?? PageKeys.Line(block: "", kind: p.info?.kind ?? .text, style: p.info?.style, text: ns.substring(with: p.range))
        }
        return Self.hintShows(page: lines, leftovers: shownLeftoverKinds, typing: typing, lastLine: lastLineInfo, caretOnHintLine: caretOnHintLine)
    }

    /// Whether the caret is where the hint is drawn (the last writing place), or nowhere on the page.
    var caretOnHintLine: Bool {
        let focus = window?.firstResponder
        if focus === endView { return true }
        guard focus === textView else { return true }
        guard endView.isHidden else { return false }
        let caret = textView.selectedRange()
        return caret.location >= (paragraphs(resolveFinal: false).last?.range.location ?? 0)
    }

    /// `typing`: how much the last writing place holds. `lastLine`: the page's empty last line.
    /// `caretOnHintLine`: the caret is on that line, or not on the page: the hint is never on
    /// another line than the caret (Return on an empty page, then ↑: no hint below the caret).
    static func hintShows(page: some Sequence<PageKeys.Line>, leftovers: [PageBlock.Kind], typing: Int, lastLine: ParagraphInfo?, caretOnHintLine: Bool = true) -> Bool {
        guard typing == 0, caretOnHintLine, lastLine == nil || lastLine?.kind == .text && lastLine?.style == nil else { return false }
        func attached(_ kind: PageBlock.Kind) -> Bool { kind == .file || kind == .link }
        return leftovers.allSatisfy(attached) && page.allSatisfy { attached($0.kind) || $0.isWriting && $0.style == nil && PageText.isBlank($0.text) }
    }

    /// The empty last line's block, as `finalInfo` reads it (nil: there's no
    /// empty last line, or it would get a new paragraph). Changes nothing.
    var lastLineInfo: ParagraphInfo? {
        if storage.length == 0 { return trailing }
        guard (storage.string as NSString).hasSuffix("\n") else { return nil }
        let all = paragraphs(resolveFinal: false)
        let previous = all.count > 1 ? all[all.count - 2] : nil
        if let trailing, trailingAfter == previous?.blockID { return trailing }
        if let info = previous?.info, info.kind == .text, info.style?.isList == true { return info }
        return nil
    }

    /// Sets the empty last line's block.
    func setTrailing(_ info: ParagraphInfo?) {
        trailing = info
        let all = paragraphs()
        trailingAfter = all.count > 1 ? all[all.count - 2].blockID : nil
    }

    func paragraph(at index: Int, in list: [Paragraph]? = nil) -> (Int, Paragraph)? {
        let list = list ?? paragraphs()
        for (i, p) in list.enumerated() where index >= p.range.location && index <= NSMaxRange(p.range) { return (i, p) }
        return nil
    }

    // MARK: - Drawing from the store

    /// Draws from the store: the children always; the blocks unless an edit
    /// is on its way (then the save brings them back).
    func refresh() {
        // A dead key's ¨ (or an input method's word) waits for its vowel as marked text:
        // putting a drawing in now would end it, so draw once it's typed.
        if Self.composing(textView) || Self.composing(endView) { refreshAfterComposing = true; return }
        refreshAfterComposing = false
        let page = (try? model.store.page(forTask: taskID)) ?? nil
        children = ((try? model.store.pageChildren(forTask: taskID)) ?? PageChildren()).hiding(hiding)
        var newLooks: [String: EmbedLook] = [:]
        for child in children.ordered { newLooks[child.key] = PageDraft(child).look }
        // Drafts the store now has are drawn from the store.
        for key in drafts.keys where newLooks[key] != nil { drafts[key] = nil }
        let looksChanged = newLooks != looks
        looks = newLooks

        if !busy {
            let blocks = page?.blocks ?? []
            let (rendered, info) = render(blocks)
            // "- " or "> " on an empty page: nothing is written yet, so the store has no line
            // for the style; it stays on the empty line (session state, like the caret) until
            // something is typed there. The store alone doesn't have it.
            let styledEmptyLine = rendered.length == 0 && storage.length == 0 && PageEditor.emptyLineMark(trailing) != nil
            // Return on an empty page: empty lines aren't saved (there's nothing to save), so the
            // store doesn't have them at the save's refresh. They stay while you're on the page, as the caret does.
            let emptyLinesHere = rendered.length == 0 && Self.onlyEmptyLines(storage.string) && window?.firstResponder === textView
            if !styledEmptyLine && !emptyLinesHere {
                // Only when it draws something else: putting a drawing in forgets the undo steps, so
                // after a save that changed nothing here, ⌘Z would have nothing to bring back.
                if Self.key(rendered) != Self.key(storage) { apply(rendered) }
                trailing = info
                trailingAfter = paragraphs(resolveFinal: false).dropLast().last?.blockID
            }
            base = page.map { PageBase(pageID: $0.id, body: $0.body) }
            drawnIDs = Set(PageText.draw(blocks, children).compactMap { $0.placed ? $0.blockID : nil })
            drawnTitles = Dictionary(children.subtasks.map { ($0.id.lowercased(), $0.title) }, uniquingKeysWith: { a, _ in a })
            drawnBody = .some(page?.body)
        }
        if looksChanged { relayout() }
        restyle()
        drawLeftovers()
        fit()
        if let page, page.revision > 0, session == nil { openSession(page.id) }
    }

    /// The stored page this view was last drawn from (nil: typed in since, or never drawn).
    private var drawnBody: Data??

    /// Pages' writing or sync's notes changed, and nothing else did: this page is drawn again only if
    /// its writing is new here. While I type or save, the save draws it.
    func pagesChanged() {
        let page = (try? model.store.page(forTask: taskID)) ?? nil
        if let page, page.revision > 0, session == nil { openSession(page.id) }
        if busy { return }
        if let drawnBody, drawnBody == page?.body { return }
        refresh()
    }

    /// Typing hasn't been saved yet, or a save is on its way.
    var busy: Bool { saveTask != nil || saving > 0 || dirty || waitingForTitle }

    /// A subtask line with no title yet ("[] " was just typed): it isn't saved
    /// (a row needs a title), so drawing from the store would take it away.
    var waitingForTitle: Bool {
        paragraphs().contains { p in
            guard let info = p.info, info.kind == .subtask, let ref = info.ref else { return false }
            return !children.subtasks.contains { $0.id.lowercased() == ref.lowercased() }
                && (storage.string as NSString).substring(with: p.range).trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    func look(_ attachment: PageAttachment) -> EmbedLook? {
        if attachment.kind == .divider { return PageDraft.dividerLook }
        guard let key = attachment.key else { return nil }
        return looks[key] ?? drafts[key]?.look
    }

    func look(key: String) -> EmbedLook? { looks[key] ?? drafts[key]?.look }

    // MARK: - Tiles' pictures

    /// Tiles' pictures by row key: an image file, a web page's preview.
    private var pictures: [String: NSImage] = [:]
    /// Rows whose picture is being fetched, or has none (asked once per row and state).
    private var askedPictures = Set<String>()

    /// The tiles on the page, "file:name" → whether its picture is drawn (for checks).
    var tileReport: [String: Bool] {
        Dictionary(children.ordered.compactMap { c in
            look(key: c.key).flatMap { $0.tile ? ($0.summary, pictures[c.key] != nil) : nil }
        }, uniquingKeysWith: { a, _ in a })
    }

    private func show(_ image: NSImage, for key: String) {
        pictures[key] = image
        relayout()
    }

    /// A tile's picture if it's here; otherwise fetched (once), and the page drawn again when it comes.
    func picture(_ key: String) -> NSImage? {
        if let picture = pictures[key] { return picture }
        guard let child = children.ordered.first(where: { $0.key == key }) else { return nil }
        let ask: String
        switch child {
        case .file(let f): ask = key + "|" + f.state
        case .link(let l): ask = key + "|" + l.url
        case .subtask: return nil
        }
        guard !askedPictures.contains(ask) else { return nil }
        askedPictures.insert(ask)
        let engine = model.engine
        switch child {
        case .file(let f) where f.state == "ready" && Videos.isVideo(f):
            // A video: a frame from it, and its length for the tile.
            Deferred.begin()
            Task { @MainActor [weak self] in
                defer { Deferred.end() }
                guard let url = try? await FileCache.shared.file(f, engine: engine) else { return }
                let still = await VideoStill.load(url)
                self?.videoLengths[key] = still.length
                if let picture = still.picture { self?.show(picture, for: key) }
            }
        case .file(let f):
            // A picture: the image itself (other files show their icon, as on the iPhone).
            guard f.state == "ready", f.contentType.hasPrefix("image/") else { return nil }
            // Counted (Deferred): it comes from our own server, and checks wait for it.
            Deferred.begin()
            Task { @MainActor [weak self] in
                defer { Deferred.end() }
                guard let url = await FileCache.shared.fileWhenItCan(f, engine: engine, tries: 8),
                      let image = Thumbnail.image(at: url, maxPixelSize: 1200).map({ NSImage(cgImage: $0, size: .zero) }) else { return }
                self?.show(image, for: key)
            }
        case .link(let l):
            // A web page's preview (from the page itself: not counted, the web takes its time).
            guard l.isWeb else { return nil }
            Task { @MainActor [weak self] in
                let known = await LinkPreviews.shared.cached(l.url)
                let found: (preview: LinkPreview, image: URL?)
                if let known { found = known } else { found = await LinkPreviews.shared.preview(l.url) }
                guard let image = found.image.flatMap({ NSImage(contentsOf: $0) }) else { return }
                self?.show(image, for: key)
            }
        case .subtask:
            break
        }
        return nil
    }

    // MARK: - Videos playing in place

    /// Videos' lengths by row key ("0:42"), read with their frame.
    private var videoLengths: [String: String] = [:]
    func videoLength(_ key: String) -> String? { videoLengths[key] }

    /// The video playing in place (its row key), and its player over its tile. Session state,
    /// as a selection is: the tile under it is drawn from the store as ever.
    private(set) var playingVideo: String?
    private var videoView: InlineVideoView?

    /// Plays a video file in its tile (from its local copy, fetched first if need be).
    func playVideo(_ key: String) {
        guard let file = children.files.first(where: { "file:\($0.id.lowercased())" == key }), file.state == "ready", Videos.isVideo(file) else { return }
        stopVideo()
        playingVideo = key
        let engine = model.engine
        Task { @MainActor [weak self] in
            guard let url = try? await FileCache.shared.file(file, engine: engine), let self, self.playingVideo == key else { return }
            let view = InlineVideoView(url: url, radius: PageEmbedDrawing.blockRadius)
            self.videoView = view
            self.placeVideo()
            view.play()
            self.relayout()
        }
        relayout()
    }

    /// Stops the video playing in place (its tile shows its picture and play button again).
    func stopVideo() {
        guard playingVideo != nil || videoView != nil else { return }
        videoView?.playerView.player?.pause()
        videoView?.removeFromSuperview()
        videoView = nil
        playingVideo = nil
        relayout()
    }

    /// Where the tile at `index` sits in the grid (AttachmentGrid.slots over the text's
    /// paragraphs: a tile is a paragraph that's one file or web link drawn as a tile). nil: not a tile.
    func tileSlot(_ text: NSAttributedString?, at index: Int) -> AttachmentGrid.Slot? {
        guard let text, index < text.length else { return nil }
        let string = text.string as NSString
        var ranges: [NSRange] = []
        var tiles: [Bool] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
            ranges.append(enclosing)
            guard range.length == 1, let a = text.attribute(.attachment, at: range.location, effectiveRange: nil) as? PageAttachment else { tiles.append(false); return }
            tiles.append(self.look(a)?.tile == true)
        }
        guard let i = ranges.firstIndex(where: { NSLocationInRange(index, $0) }) else { return nil }
        return AttachmentGrid.slots(tiles)[i]
    }

    /// Each tile on the page, in order: its picture's box and what a click finds in the middle
    /// of the picture and on its × (the key of the tile there, "" for nothing). For the checks.
    var tileLayout: [[String: Any]] {
        var out: [[String: Any]] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            guard let a = value as? PageAttachment, let key = a.key, look(a)?.tile == true, let (view, box) = tileBox(key) else { return }
            let frame = NSRect(x: box.minX, y: box.minY - 1, width: box.width, height: box.height)
            let x = Self.removeRect(in: frame)
            out.append(["key": key, "box": [box.minX, box.minY, box.width, box.height].map { Double($0.rounded()) },
                        "middle": block(at: NSPoint(x: box.midX, y: box.midY), in: view)?.key ?? "",
                        "x": block(at: NSPoint(x: x.midX, y: x.midY), in: view)?.key ?? ""])
        }
        return out
    }

    /// Where a row's tile is now: the text view drawing it and its picture's box there.
    func tileBox(_ key: String) -> (PageTextView, NSRect)? {
        for view in [textView, leftovers] {
            guard let layout = view.layoutManager, let container = view.textContainer, let s = view.textStorage else { continue }
            var found: Int?
            s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { value, range, stop in
                if (value as? PageAttachment)?.key == key { found = range.location; stop.pointee = true }
            }
            guard let index = found else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            let origin = view.textContainerOrigin
            let frame = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            return (view, PageEmbedDrawing.tileBox(in: frame))
        }
        return nil
    }

    /// Puts the player over its tile (after every layout: the page moves under it). A video no
    /// longer on the page stops.
    func placeVideo() {
        guard let key = playingVideo, let view = videoView else { return }
        guard look(key: key)?.video == true, let (host, box) = tileBox(key) else { stopVideo(); return }
        if view.superview !== host { host.addSubview(view) }
        if view.frame != box { view.frame = box }
    }

    /// Whether a click (in the text view) is on the picture of the tile drawn in `frame`.
    static func isOnPicture(_ point: NSPoint, tile frame: NSRect) -> Bool {
        PageEmbedDrawing.tileBox(in: frame).contains(point)
    }

    /// Whether a subtask paragraph is ticked: its row's state, else (a row made here) its own.
    func isDone(ref: String?, draft: Bool?) -> Bool {
        if let ref, let row = children.subtasks.first(where: { $0.id.lowercased() == ref.lowercased() }) { return row.completed }
        if let ref, case .subtask(_, let done)? = drafts["subtask:\(ref.lowercased())"] { return done }
        return draft ?? false
    }

    /// The page's blocks drawn for editing (what `PageText.draw` places), and
    /// the block of the empty last line, if there is one.
    func render(_ blocks: [PageBlock]) -> (NSAttributedString, ParagraphInfo?) {
        let out = NSMutableAttributedString()
        // Subtask titles as typed: a save trims them, and a space typed at a title's end (with the
        // next word still to come) stays when the save comes back.
        var typed: [String: String] = [:]
        for p in paragraphs(resolveFinal: false) where p.info?.kind == .subtask {
            if let ref = p.info?.ref { typed[ref.lowercased()] = (storage.string as NSString).substring(with: p.range) }
        }
        var pieces: [(NSAttributedString, [NSAttributedString.Key: Any])] = []
        var trailing: ParagraphInfo?
        for drawn in PageText.draw(blocks, children) where drawn.placed {
            switch drawn {
            case .text(let block):
                let info = ParagraphInfo(block: block.id, kind: .text, style: block.style)
                let attrs = attributes(info)
                let text = NSMutableAttributedString(string: block.text ?? "", attributes: attrs)
                for mark in block.allMarks {
                    if let r = Self.utf16Range(block.text ?? "", mark.start, mark.end) { text.addAttribute(.pageMark(mark.name), value: true, range: r) }
                }
                for line in Self.lines(text) { pieces.append((line, attrs)) }
                trailing = (block.text ?? "").hasSuffix("\n") || (block.text ?? "").isEmpty ? info : nil
            case .divider(let id):
                pieces.append((attachmentString(PageAttachment(blockID: id, kind: .divider, ref: nil)), attachmentAttributes))
                trailing = nil
            case .child(.subtask(let row), let id):
                let info = ParagraphInfo(block: id ?? UUIDv7.generate(), kind: .subtask, ref: row.id)
                let title = typed[row.id.lowercased()].flatMap { $0.trimmingCharacters(in: .whitespaces) == row.title ? $0 : nil } ?? row.title
                pieces.append((NSAttributedString(string: title, attributes: attributes(info)), attributes(info)))
                trailing = nil
            case .child(let child, let id):
                pieces.append((attachmentString(PageAttachment(blockID: id, kind: child.kind, ref: child.id)), attachmentAttributes))
                trailing = nil
            case .end:
                break
            }
        }
        for (i, (piece, attrs)) in pieces.enumerated() {
            out.append(piece)
            if i < pieces.count - 1 { out.append(NSAttributedString(string: "\n", attributes: attrs)) }
        }
        return (out, trailing)
    }

    /// A text's lines as pieces (the last one may be empty).
    static func lines(_ s: NSAttributedString) -> [NSAttributedString] {
        var out: [NSAttributedString] = []
        let text = s.string as NSString
        var start = 0
        while true {
            let r = text.range(of: "\n", options: [], range: NSRange(location: start, length: text.length - start))
            if r.location == NSNotFound {
                out.append(s.attributedSubstring(from: NSRange(location: start, length: text.length - start)))
                return out
            }
            out.append(s.attributedSubstring(from: NSRange(location: start, length: r.location - start)))
            start = NSMaxRange(r)
        }
    }

    /// Characters start..<end (Unicode scalars) of a text as a UTF-16 range.
    static func utf16Range(_ text: String, _ start: Int, _ end: Int) -> NSRange? {
        let scalars = text.unicodeScalars
        guard start >= 0, end > start, end <= scalars.count else { return nil }
        let a = scalars.index(scalars.startIndex, offsetBy: start), b = scalars.index(scalars.startIndex, offsetBy: end)
        return NSRange(a..<b, in: text)
    }

    /// UTF-16 offsets in a text as Unicode scalar offsets.
    static func scalarOffset(_ text: String, _ utf16: Int) -> Int {
        let ns = text as NSString
        return ns.substring(to: min(utf16, ns.length)).unicodeScalars.count
    }

    func attachmentString(_ attachment: PageAttachment) -> NSAttributedString {
        let cell = PageEmbedCell()
        cell.editor = self
        attachment.attachmentCell = cell
        let s = NSMutableAttributedString(attachment: attachment)
        s.addAttributes(attachmentAttributes, range: NSRange(location: 0, length: s.length))
        if let id = attachment.blockID { s.addAttribute(.pageBlock, value: id, range: NSRange(location: 0, length: s.length)) }
        return s
    }

    /// What the view shows, to compare two drawings: the text with each block
    /// and paragraph's identity.
    static func key(_ s: NSAttributedString) -> String {
        var out = ""
        // Whose writing the last run was: a run that differs only in how it looks (a strike, a link, the
        // font an emoji is drawn in) goes on from it. Restyling gives the page those; a drawing has none yet.
        var last: String?
        let text = s.string as NSString
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { attrs, range, _ in
            if let a = attrs[.attachment] as? PageAttachment {
                out += "⟦\(a.kind.rawValue):\(a.ref ?? "")@\(a.blockID ?? "")⟧"
                last = nil
            } else {
                let marks = PageMark.Name.allCases.filter { attrs[.pageMark($0)] as? Bool == true }.map(\.rawValue).joined(separator: ",")
                let whose = "⟨\(attrs[.pageBlock] as? String ?? "")|\(attrs[.pageKind] as? String ?? "")|\(attrs[.pageStyle] as? String ?? "")|\(attrs[.pageRef] as? String ?? "")|\(marks)⟩"
                if whose != last { out += whose }
                last = whose
                out += text.substring(with: range)
            }
        }
        return out
    }

    /// Puts a drawing in, keeping the cursor where it was relative to the text around it.
    func apply(_ rendered: NSAttributedString) {
        let old = storage.string as NSString
        let new = rendered.string as NSString
        let selection = textView.selectedRange()
        var prefix = 0
        while prefix < old.length, prefix < new.length, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        let delta = new.length - old.length
        func shift(_ location: Int) -> Int { location <= prefix ? location : max(prefix, min(new.length, location + delta)) }
        // A selected block stays selected through a redraw (a sync landing, say): the
        // cursor moving here isn't a person moving it. If the block went, see below.
        keepSelectedBlock = true
        defer { keepSelectedBlock = false }
        programmatic = true
        textView.breakUndoCoalescing()
        storage.setAttributedString(rendered)
        programmatic = false
        let location = min(shift(selection.location), new.length)
        textView.setSelectedRange(NSRange(location: location, length: min(selection.length, new.length - location)))
        // Earlier typing's undo steps point into the old text.
        undo.removeAllActions()
        shownChildren = childKeys()
        if let selectedBlock, !paragraphs().contains(where: { $0.blockID == selectedBlock }) { self.selectedBlock = nil }
    }

    /// The rows the page shows, as "kind:id".
    func childKeys() -> Set<String> {
        Set(paragraphs().compactMap { p in
            if let a = p.attachment { return a.key }
            if p.info?.kind == .subtask, let ref = p.info?.ref { return "subtask:\(ref.lowercased())" }
            return nil
        })
    }

    /// The attachments in the page, with where each is.
    func attachments(in s: NSAttributedString? = nil) -> [(Int, PageAttachment)] {
        let s = s ?? storage
        var out: [(Int, PageAttachment)] = []
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            if let a = value as? PageAttachment { out.append((range.location, a)) }
        }
        return out
    }

    var isLeftoverShown: Bool { !leftovers.isHidden }
    /// The place to write after everything shows (the page doesn't end with writing).
    var isEndShown: Bool { !endView.isHidden }

    func drawLeftovers() {
        let placed = childKeys()
        let rest = children.ordered.filter { !placed.contains($0.key) }
        let keys = rest.map(\.key)
        let shownLooks = keys.compactMap { look(key: $0) }
        if keys != shownLeftovers || shownLooks != shownLeftoverLooks {
            shownLeftovers = keys
            shownLeftoverLooks = shownLooks
            // The lines placing them would write (subtasks as the page's own rows, typed in or
            // not: one spacing), without the last newline.
            let out = NSTextStorage(attributedString: leftoverLines())
            if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
            for p in paragraphs(out) where p.info?.kind == .subtask && isDone(ref: p.info?.ref, draft: nil) {
                out.addAttributes([.foregroundColor: palette.fgSecondary, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: p.range)
            }
            leftoverStorage.setAttributedString(out)
        }
        shownLeftoverKinds = rest.map(\.kind)
        leftovers.isHidden = keys.isEmpty
        // The end: when the page doesn't end with writing, or a leftover is below it.
        let last = paragraphs().last
        let places = Self.writingPlaces(pageEmpty: storage.length == 0 && trailing == nil, endsWithBlock: last?.isBlock == true,
                                        leftovers: !keys.isEmpty, pageFocused: window?.firstResponder === textView)
        endView.isHidden = !places.end
        textView.isHidden = !places.page
        leftoverGap.constant = Self.leftoverGap(none: keys.isEmpty, pageShown: !textView.isHidden, firstIsSubtask: rest.first?.kind == .subtask, pageTopExtra: textView.topExtra)
        placeholder.isHidden = !hintShows
        if !placeholder.isHidden { placeHint() }
        placeholder.textColor = palette.fgTertiary
        placeholder.font = palette.font(14)
    }

    /// How far below its writing place's top the hint is (for the tests).
    var hintTop: CGFloat { placeholderTop.constant }

    /// Puts the hint on the last writing place's line. Only when it shows: finding the line lays out a copy of the page.
    private func placeHint() {
        placeholderTop.isActive = false
        placeholderTop = placeholder.firstBaselineAnchor.constraint(equalTo: endView.isHidden ? textView.topAnchor : endView.topAnchor, constant: hintBaseline)
        placeholderTop.isActive = true
    }

    /// Which writing places show: the page's text view, and the end (writing after everything,
    /// when the page doesn't end with writing or children are drawn after it). An empty page is
    /// one line: the end while you're not in it, the page's text view while you are (all deleted:
    /// the caret stays where it was). Never both with nothing between them, or the caret was on
    /// one line and the hint on the one below it.
    static func writingPlaces(pageEmpty: Bool, endsWithBlock: Bool, leftovers: Bool, pageFocused: Bool) -> (page: Bool, end: Bool) {
        let end = (pageEmpty && (!pageFocused || leftovers)) || endsWithBlock || leftovers
        return (page: !(pageEmpty && end && !pageFocused), end: end)
    }

    /// How far below its view's top the hint's baseline is: where the baseline of writing typed on
    /// the last writing place goes (the page's empty last line, or the end), so the hint sits on
    /// the caret's line exactly (a first line has no paragraph spacing above it, later lines do).
    var hintBaseline: CGFloat {
        endView.isHidden ? Self.emptyLineBaseline(textView, attributes: attributes(lastLineInfo ?? .text()))
            : Self.emptyLineBaseline(endView, attributes: attributes(.text()))
    }

    /// The baseline of a character typed after everything in `view` (from the view's top),
    /// measured by laying it out: a copy of the text with "W" after it, set as `view` sets it.
    static func emptyLineBaseline(_ view: PageTextView, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        guard let source = view.textStorage, let container = view.textContainer else { return PageTextView.inset.height }
        let copy = NSTextStorage(attributedString: source)
        copy.append(NSAttributedString(string: "W", attributes: attributes))
        let layout = NSLayoutManager()
        copy.addLayoutManager(layout)
        let scratch = NSTextContainer(size: NSSize(width: container.size.width, height: .greatestFiniteMagnitude))
        scratch.lineFragmentPadding = container.lineFragmentPadding
        layout.addTextContainer(scratch)
        layout.ensureLayout(for: scratch)
        let glyph = layout.glyphIndexForCharacter(at: copy.length - 1)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return view.textContainerOrigin.y + line.minY + layout.location(forGlyphAt: glyph).y
    }

    /// The space between the page's text and the children drawn after it. A subtask first: as far
    /// as from the row above it on the page (its paragraph spacing; the two views' insets and the
    /// leftovers' first-row pad already part it; the page's own first-row pad is in its height, not
    /// below its last row), so rows added elsewhere are spaced as typed ones.
    static func leftoverGap(none: Bool, pageShown: Bool, firstIsSubtask: Bool, pageTopExtra: CGFloat) -> CGFloat {
        guard !none, pageShown else { return 0 }
        guard firstIsSubtask else { return 4 }
        return paragraphStyle(.subtask(ref: "")).paragraphSpacingBefore - 2 * PageTextView.inset.height - PageLayoutManager.rowPad + pageTopExtra
    }

    /// Blocks change size and look with their rows (a title, a tick).
    func relayout() {
        for (s, view) in [(storage, textView), (leftoverStorage, leftovers)] {
            let all = NSRange(location: 0, length: s.length)
            view.layoutManager?.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
            view.layoutManager?.invalidateDisplay(forCharacterRange: all)
            view.needsDisplay = true
        }
        fit()
    }

    func fit() {
        for view in [textView, leftovers, endView] { view.invalidateTextContainerOrigin() }
        func height(_ view: NSTextView) -> CGFloat {
            guard let layout = view.layoutManager, let container = view.textContainer else { return 0 }
            layout.ensureLayout(for: container)
            return ceil(layout.usedRect(for: container).height + view.textContainerInset.height * 2 + ((view as? PageTextView)?.topExtra ?? 0))
        }
        let text = textView.isHidden ? 0 : max(30, height(textView))
        if abs(textHeight.constant - text) > 0.5 { textHeight.constant = text }
        let rest = leftovers.isHidden ? 0 : height(leftovers)
        if abs(leftoverHeight.constant - rest) > 0.5 { leftoverHeight.constant = rest }
        let end = endView.isHidden ? 0 : max(30, height(endView))
        if abs(endHeight.constant - end) > 0.5 { endHeight.constant = end }
        // The hint is on the last line (under the files above it), on its baseline.
        if !placeholder.isHidden {
            let baseline = hintBaseline
            if abs(placeholderTop.constant - baseline) > 0.5 { placeholderTop.constant = baseline }
        }
        placeVideo()
    }

    override func layout() {
        super.layout()
        fit()
    }

    // MARK: - Styling

    /// Where a list item's writing starts: lists are indented 29.
    static let listIndent: CGFloat = 29
    /// How much further in an item under another is, for each level (`PageText.level`): the tabs
    /// at its line's start go that far each.
    static let nestIndent: CGFloat = 24
    /// Where a quote's writing starts: its 3 bar, then 12.
    static let quoteIndent: CGFloat = PageEmbedDrawing.writingStart + 3 + 12

    /// A paragraph's layout: writing 14/21, padded 4 above and below, 7 in
    /// and 2 from the right; headings 17/22 (12 above) and 15/20 (10 above); list items 2 above and
    /// below, 29 in. A subtask is set like a list item: its line 22, 2 above and below, no background
    /// (its row, `rowPad` around the line, is only for the selection ring). `level`: how deep a list's item is.
    static func paragraphStyle(_ info: ParagraphInfo?, level: Int = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let start = info?.kind == .subtask ? PageEmbedDrawing.textStart : PageEmbedDrawing.writingStart
        p.firstLineHeadIndent = start
        p.headIndent = start
        p.tailIndent = -2
        p.minimumLineHeight = 21
        p.maximumLineHeight = 21
        p.paragraphSpacingBefore = 4
        p.paragraphSpacing = 4
        guard let info else { return p }
        if info.kind == .subtask {
            // As a list item's: 2 above and below (rows touch: their boxes reach `rowPad`, 2, past the line).
            p.paragraphSpacingBefore = PageLayoutManager.rowPad
            p.paragraphSpacing = PageLayoutManager.rowPad
            p.minimumLineHeight = PageEmbedDrawing.subtaskLine
            p.maximumLineHeight = PageEmbedDrawing.subtaskLine
            p.tailIndent = -12
            return p
        }
        switch info.style {
        case .heading:
            p.paragraphSpacingBefore = 12; p.minimumLineHeight = 22; p.maximumLineHeight = 22
        case .subheading:
            p.paragraphSpacingBefore = 10; p.minimumLineHeight = 20; p.maximumLineHeight = 20
        case .bullet, .number:
            // An item under another: its tabs, then its words, its other lines under them.
            p.firstLineHeadIndent = listIndent; p.headIndent = listIndent + CGFloat(level) * nestIndent
            p.tabStops = (0..<level).map { NSTextTab(textAlignment: .left, location: listIndent + CGFloat($0 + 1) * nestIndent) }
            p.defaultTabInterval = nestIndent
            p.paragraphSpacingBefore = 2; p.paragraphSpacing = 2
        case .quote:
            p.firstLineHeadIndent = quoteIndent; p.headIndent = quoteIndent
        case nil: break
        }
        return p
    }

    /// The line height a paragraph is set in.
    static func lineHeight(_ info: ParagraphInfo?) -> CGFloat {
        paragraphStyle(info).minimumLineHeight
    }

    /// Attached things (files, links, dividers): 8 above, 4 below (with the writing's own 4, 8 apart).
    static let embedStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = 4
        p.paragraphSpacingBefore = 8
        return p
    }()

    var attachmentAttributes: [NSAttributedString.Key: Any] {
        [.font: palette.font(14), .foregroundColor: palette.fgPrimary, .paragraphStyle: Self.embedStyle]
    }

    func font(_ info: ParagraphInfo?) -> NSFont {
        switch info?.style {
        case .heading: palette.font(17, .bold)
        case .subheading: palette.font(15, .bold)
        default: palette.font(14)
        }
    }

    /// A paragraph's attributes: its block and how it looks.
    func attributes(_ info: ParagraphInfo) -> [NSAttributedString.Key: Any] { attributes(info, level: 0) }

    func attributes(_ info: ParagraphInfo, level: Int) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.font: font(info), .foregroundColor: info.style == .quote ? palette.fgSecondary : palette.fgPrimary,
                                                .paragraphStyle: Self.paragraphStyle(info, level: level), .pageBlock: info.block, .pageKind: info.kind.rawValue,
                                                .baselineOffset: DetailLayout.baselineOffset(font(info), line: Self.lineHeight(info))]
        if let style = info.style { a[.pageStyle] = style.rawValue }
        if let ref = info.ref { a[.pageRef] = ref }
        return a
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        drawnBody = nil
        let queued = unstyled != nil
        unstyled = Self.touched(unstyled, edited: editedRange, delta: delta)
        guard !queued else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let range = unstyled else { return }
            unstyled = nil
            restyle(range)
            regrid()
        }
    }

    /// Where characters changed since they were last styled (nil: nowhere).
    private var unstyled: NSRange?

    /// `before` (where characters had changed) after one more edit, with that edit's place.
    /// `edited` is where the new characters are, `delta` how much longer the text got.
    static func touched(_ before: NSRange?, edited: NSRange, delta: Int) -> NSRange {
        guard let before else { return edited }
        // The end of what the edit replaced, in the text as it was before it.
        let oldEnd = NSMaxRange(edited) - delta
        let start = min(before.location, edited.location)
        let end = NSMaxRange(before) > oldEnd ? NSMaxRange(before) + delta : NSMaxRange(edited)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// An edit can join or part two tiles (writing typed or deleted between them, a tile added
    /// or removed), which changes the tiles on either side of it: lay out a page with tiles again.
    func regrid() {
        var tiles = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let a = value as? PageAttachment, look(a)?.tile == true { tiles += 1 }
        }
        guard tiles > 1, let layout = textView.layoutManager else { return }
        layout.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        textView.needsDisplay = true
        fit()
    }

    /// The theme's fonts and colours, from each paragraph's block and style,
    /// marks, and a done subtask's strike. `edited`: only the paragraphs an edit touched there (and
    /// the ones it borders on: it can join or part them); nil: all, as after a change of theme or rows.
    func restyle(_ edited: NSRange? = nil) {
        if edited == nil { styleViews() }
        guard storage.length > 0 else { return updateTypingAttributes() }
        storage.beginEditing()
        for p in paragraphs() where p.enclosing.length > 0 && (edited.map { Self.borders(p.enclosing, on: $0) } ?? true) { restyle(p) }
        storage.endEditing()
        updateTypingAttributes()
        textView.needsDisplay = true
    }

    /// Whether a paragraph holds any of `range`, or touches it.
    static func borders(_ paragraph: NSRange, on range: NSRange) -> Bool {
        paragraph.location <= NSMaxRange(range) && range.location <= NSMaxRange(paragraph)
    }

    /// The theme's colours for links, the caret and the selection.
    private func styleViews() {
        for view in [textView, endView] {
            view.linkTextAttributes = [.foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
            view.insertionPointColor = palette.link
            view.selectedTextAttributes = [.backgroundColor: palette.link.withAlphaComponent(0.18)]
        }
        endView.typingAttributes = attributes(.text())
    }

    /// How deep a list's item is: the tabs its line starts with.
    func level(of p: Paragraph) -> Int {
        guard PageText.nests(p.info?.style), p.range.length > 0 else { return 0 }
        return PageText.level((storage.string as NSString).substring(with: p.range), p.info?.style)
    }

    /// One paragraph's look.
    private func restyle(_ p: Paragraph) {
        if p.attachment != nil {
            storage.addAttribute(.paragraphStyle, value: Self.embedStyle, range: p.enclosing)
            return
        }
        guard let info = p.info else { return }
        let done = info.kind == .subtask && isDone(ref: info.ref, draft: storage.attribute(.pageDone, at: p.enclosing.location, effectiveRange: nil) as? Bool)
        let style = Self.paragraphStyle(info, level: level(of: p))
        storage.addAttributes([.font: font(info), .paragraphStyle: style,
                               .baselineOffset: DetailLayout.baselineOffset(font(info), line: Self.lineHeight(info)),
                               .foregroundColor: done ? palette.fgSecondary : info.style == .quote ? palette.fgSecondary : palette.fgPrimary], range: p.enclosing)
        if done { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: p.range) } else { storage.removeAttribute(.strikethroughStyle, range: p.enclosing) }
        // Marks.
        let base = font(info)
        // Worked out first, then set (an attributed string can't change while it's enumerated).
        var marked: [(NSRange, NSFont, Bool)] = []
        var underlined: [NSRange] = []
        storage.enumerateAttributes(in: p.range) { attrs, range, _ in
            if attrs[.pageUnderline] as? Bool == true { underlined.append(range) }
            let bold = attrs[.pageBold] as? Bool == true, italic = attrs[.pageItalic] as? Bool == true, code = attrs[.pageCode] as? Bool == true
            guard bold || italic || code else { return }
            // Code 12.5 mono; bold 650 (between semibold and bold) in writing.
            var f = code ? NSFont.monospacedSystemFont(ofSize: 12.5, weight: bold ? .bold : .regular) : base
            if bold, !code { f = info.style == .heading || info.style == .subheading ? base : palette.font(base.pointSize, NSFont.Weight(0.35)) }
            if italic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            marked.append((range, f, code))
        }
        storage.removeAttribute(.backgroundColor, range: p.enclosing)
        storage.removeAttribute(.underlineStyle, range: p.enclosing)
        for (range, f, code) in marked {
            storage.addAttribute(.font, value: f, range: range)
            if code { storage.addAttribute(.backgroundColor, value: palette.fillBase, range: range) }
        }
        for range in underlined { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        // Addresses written in the text are links (drawn by linkTextAttributes; a click opens them).
        storage.removeAttribute(.link, range: p.enclosing)
        if info.kind != .subtask {
            for link in TextLinks.find(in: (storage.string as NSString).substring(with: p.range)) {
                storage.addAttribute(.link, value: link.url, range: NSRange(location: p.range.location + link.range.location, length: link.range.length))
            }
        }
    }

    /// What's typed takes the caret's paragraph's block and look (no marks: they don't grow).
    func updateTypingAttributes() {
        let caret = textView.selectedRange().location
        if let (_, p) = paragraph(at: caret), let info = p.info { textView.typingAttributes = attributes(info, level: level(of: p)) } else { textView.typingAttributes = attributes(.text()) }
    }

    // MARK: - Editing

    func undoManager(for view: NSTextView) -> UndoManager? { view === textView ? undo : nil }

    func textDidChange(_ notification: Notification) {
        guard !programmatic else { return }
        // Marked text (⌥U's ¨ before its vowel) isn't typed yet: moving it to the page,
        // saving it or redrawing around it would end it. The vowel changes the text again.
        if let view = notification.object as? NSTextView, Self.composing(view) { return }
        if (notification.object as? NSTextView) === endView { writeAtEnd() } else if (notification.object as? NSTextView) === textView { edited() }
        if refreshAfterComposing { refresh() }
    }

    /// Whether this view holds marked text: a dead key's accent, or an input method's word, not typed yet.
    static func composing(_ view: NSTextView) -> Bool { view.hasMarkedText() }

    /// A refresh that came while text was composing; it runs once that's typed.
    private var refreshAfterComposing = false

    /// After any change to the page (typed, placed, undone): rows whose block
    /// was removed are deleted; a deleted row's block that came back (undo)
    /// brings the row back.
    func edited() {
        for p in paragraphs() {
            if let a = p.attachment, let key = a.key {
                if look(a) == nil, let gone = deleted[key] { remake(gone, attachment: a, paragraph: nil) }
            } else if let info = p.info, info.kind == .subtask, let ref = info.ref {
                let key = "subtask:\(ref.lowercased())"
                if look(key: key) == nil, let gone = deleted[key] { remake(gone, attachment: nil, paragraph: p) }
            }
        }
        let now = childKeys()
        for key in shownChildren.subtracting(now) where look(key: key) != nil { deleteRow(key) }
        shownChildren = now
        dirty = true
        drawLeftovers()
        fit()
        scheduleSave()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard (notification.object as? NSTextView) === textView else { return }
        if !keepSelectedBlock, selectedBlock != nil { selectedBlock = nil }
        updateTypingAttributes()
        textView.needsDisplay = true
        formatBar.update()
        updateHint()
    }

    /// The page gained or lost focus: an empty page's writing place (and the hint) follow it, and
    /// empty lines kept while you were on it go (drawn from the store again).
    func focusChanged() { refresh() }

    /// Lines with nothing on them (Return on an empty page), or nothing at all.
    static func onlyEmptyLines(_ text: String) -> Bool { !text.isEmpty && text.allSatisfy { $0 == "\n" } }

    /// The hint shows while the caret is on its line (or not on the page): redrawn as the caret
    /// moves and as the page gains or loses focus.
    func updateHint() {
        let shows = hintShows
        if placeholder.isHidden == shows { placeholder.isHidden = !shows; if shows { placeHint(); fit() } }
    }

    private var keepSelectedBlock = false

    /// Typing next to an attachment goes on a line of its own; typing triggers
    /// "[] " (a subtask), "# " and the other styles, "/" (the menu) and marks.
    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        guard view === textView, !programmatic, let text else { return true }
        selectedBlock = nil
        guard !text.isEmpty else { return true }
        let cleaned = text.replacingOccurrences(of: "\u{FFFC}", with: "")
        let before = range.location > 0 && isAttachment(range.location - 1) && !cleaned.hasPrefix("\n")
        let after = range.upperBound < storage.length && isAttachment(range.upperBound) && !cleaned.hasSuffix("\n")
        if before || after || cleaned != text {
            let all = paragraphs()
            // Before an attachment: a line of the writing above it, if there is some; after one: new writing.
            let previous = paragraph(at: range.location, in: all).flatMap { i, _ in i > 0 ? all[i - 1].info : nil }
            let info = before ? ParagraphInfo.text() : (previous?.kind == .text ? previous! : .text())
            let fixed = NSMutableAttributedString(string: (before ? "\n" : "") + cleaned + (after ? "\n" : ""), attributes: attributes(info))
            if before { fixed.setAttributes(attachmentAttributes.merging([.pageBlock: storage.attribute(.pageBlock, at: range.location - 1, effectiveRange: nil) ?? ""]) { a, _ in a }, range: NSRange(location: 0, length: 1)) }
            let caret = range.location + fixed.length - (after ? 1 : 0)
            DispatchQueue.main.async { [weak self] in self?.replace(range, with: fixed, caret: caret) }
            return false
        }
        if text == "/", range.length == 0 {
            // From the run loop: a menu opened inside a main-queue block holds the queue while it's open.
            RunLoop.main.perform { MainActor.assumeIsolated { [weak self] in self?.typedSlash(at: range.location + 1) } }
        } else if [" ", "-", "*", "`"].contains(text), range.length == 0, textView.selectedRange() == range {
            // A space after "# ", "[] " and the rest, the third "-" of "---", a mark's closing one.
            return !press(.type(text))
        }
        return true
    }

    func isAttachment(_ index: Int) -> Bool {
        index >= 0 && index < storage.length && storage.attribute(.attachment, at: index, effectiveRange: nil) is PageAttachment
    }

    /// Return, Backspace and Delete on the page (see docs/architecture.md, "Writing on the page").
    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        if view === endView {
            if selector == #selector(NSResponder.insertNewline(_:)) { endStorage.append(NSAttributedString(string: "\n", attributes: attributes(.text()))); writeAtEnd(); return true }
            if selector == #selector(NSResponder.deleteBackward(_:)), endView.selectedRange() == NSRange(location: 0, length: 0) { return backspaceAtEnd() }
            let up = selector == #selector(NSResponder.moveUp(_:))
            if up || selector == #selector(NSResponder.moveLeft(_:)), endStorage.length == 0 { return leaveEnd(up: up) }
            return false
        }
        guard view === textView else { return false }
        let selection = textView.selectedRange()
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if selection.length == 0, press(.return) { return true }
            selectedBlock = nil
            // Typed at the page's end, the new line goes on from the one it's typed on, whatever
            // look an empty last line had before (a line Backspace joined to this one).
            if NSMaxRange(selection) == storage.length, let (_, p) = paragraph(at: selection.location), p.range.length > 0 { trailing = nil }
            return false
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
            let back = selector == #selector(NSResponder.deleteBackward(_:))
            if selection.length > 0 {
                // A selection with blocks in it goes at once, their rows too (only writing: the text view's).
                selectedBlock = nil
                let (state, all) = keysState()
                guard let (i, p) = paragraph(at: selection.location, in: all),
                      let (j, q) = paragraph(at: NSMaxRange(selection), in: all) else { return false }
                let from = PageKeys.Caret(line: i, offset: selection.location - p.range.location)
                let to = PageKeys.Caret(line: j, offset: NSMaxRange(selection) - q.range.location)
                return apply(PageKeys.deleting(from: from, to: to, state), key: back ? .backspace : .delete, from: state)
            }
            return press(back ? .backspace : .delete)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            return indent(by: selector == #selector(NSResponder.insertTab(_:)) ? 1 : -1)
        case #selector(NSResponder.moveToBeginningOfLine(_:)), #selector(NSResponder.moveToLeftEndOfLine(_:)), #selector(NSResponder.moveToBeginningOfParagraph(_:)):
            // At an item's words already: its line starts there (what's before them is its level).
            guard selection.length == 0, let (_, p) = paragraph(at: selection.location) else { return false }
            let level = level(of: p)
            return level > 0 && selection.location == p.range.location + level
        case #selector(NSResponder.cancelOperation(_:)):
            if playingVideo != nil { stopVideo(); return true }
            if selectedBlock != nil { selectedBlock = nil; textView.needsDisplay = true; return true }
            // Leaves the page: the to-dos have the keys again, so the next Esc closes the detail.
            textView.window?.makeFirstResponder((textView.window?.windowController as? MainWindowController)?.activeTasks.table)
            return true
        default:
            if selectedBlock != nil { selectedBlock = nil; textView.needsDisplay = true }
            // → or ↓ at the page's end: on to the writing below its last block.
            let down = selector == #selector(NSResponder.moveDown(_:))
            let last = paragraphs().last
            let from = down && last?.attachment != nil ? last!.range.location : storage.length
            if isEndShown, selection.length == 0, selection.location >= from, down || selector == #selector(NSResponder.moveRight(_:)) {
                focusEnd()
                return true
            }
            return false
        }
    }

    /// Tab and ⇧Tab: the item the caret is in, or those in the selection, a level deeper or less
    /// (`PageKeys.indenting`). False: no list item there.
    func indent(by step: Int) -> Bool {
        let selection = textView.selectedRange()
        let (state, all) = keysState()
        guard let (i, p) = paragraph(at: selection.location, in: all), let (j, q) = paragraph(at: NSMaxRange(selection), in: all),
              let done = PageKeys.indenting(by: step, from: PageKeys.Caret(line: i, offset: selection.location - p.range.location),
                                            to: PageKeys.Caret(line: j, offset: NSMaxRange(selection) - q.range.location), state) else { return false }
        apply(.changed(PageKeys.Change(state: done.state)), key: step > 0 ? .tab : .backtab, from: state)
        let now = paragraphs()
        guard selection.length > 0, done.from.line < now.count, done.to.line < now.count else { return true }
        let start = now[done.from.line].range.location + done.from.offset
        textView.setSelectedRange(NSRange(location: start, length: max(0, now[done.to.line].range.location + done.to.offset - start)))
        return true
    }

    /// The caret is never among the tabs before an item's words (`PageFlat.pastTabs`).
    func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard view === textView, !programmatic, new.length == 0, new.location < storage.length,
              PageText.nests((storage.attribute(.pageStyle, at: new.location, effectiveRange: nil) as? String).flatMap(PageBlock.Style.init(rawValue:))),
              let at = PageFlat.pastTabs(new.location, from: old.length == 0 ? old.location : -1, in: storage.string) else { return new }
        return NSRange(location: at, length: 0)
    }

    /// Selects a block (a ring): Backspace or Delete again deletes it, any other key leaves it.
    func select(_ blockID: String?) {
        guard let blockID else { return }
        keepSelectedBlock = true
        selectedBlock = blockID
        if let p = paragraphs().first(where: { $0.blockID == blockID }) {
            textView.setSelectedRange(NSRange(location: p.info?.kind == .subtask ? NSMaxRange(p.range) : p.range.location, length: 0))
        }
        keepSelectedBlock = false
        textView.needsDisplay = true
        relayout()
    }

    /// An undoable change made by code (placing, deleting or turning a block
    /// into another). It's its own undo step, recorded here.
    func replace(_ range: NSRange, with text: NSAttributedString, caret: Int?, trailing newTrailing: ParagraphInfo?? = nil) {
        guard range.upperBound <= storage.length else { return }
        let old = storage.attributedSubstring(from: range)
        let oldCaret = textView.selectedRange().location
        let oldTrailing = (trailing, trailingAfter)
        programmatic = true
        textView.breakUndoCoalescing()
        textView.allowsUndo = false
        let ok = textView.shouldChangeText(in: range, replacementString: text.string)
        if ok {
            storage.replaceCharacters(in: range, with: text)
            textView.didChangeText()
        }
        textView.allowsUndo = true
        programmatic = false
        guard ok else { return }
        if let newTrailing { setTrailing(newTrailing) }
        let changed = NSRange(location: range.location, length: text.length)
        undo.registerUndo(withTarget: self) { editor in
            editor.replace(changed, with: old, caret: oldCaret)
            editor.trailing = oldTrailing.0
            editor.trailingAfter = oldTrailing.1
        }
        if let caret { textView.setSelectedRange(NSRange(location: min(caret, storage.length), length: 0)) }
        restyle()
        // What's typed next takes the line's look (an emptied line keeps its style).
        updateTypingAttributes()
        edited()
    }

    /// The paragraphs from `from` through the end of the run of paragraphs of
    /// `block` that starts there, as a range.
    func blockRun(from i: Int, _ all: [Paragraph]) -> Range<Int> {
        var end = i + 1
        while end < all.count, let b = all[end].info?.block, b == all[i].info?.block, all[i].info != nil { end += 1 }
        return i..<end
    }

    /// The text of paragraphs i..<j with their newlines, given new attributes.
    func reattributed(_ run: Range<Int>, _ all: [Paragraph], _ info: ParagraphInfo) -> NSMutableAttributedString {
        guard let first = run.first, let last = run.last else { return NSMutableAttributedString() }
        let range = NSRange(location: all[first].enclosing.location, length: NSMaxRange(all[last].enclosing) - all[first].enclosing.location)
        let s = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        s.addAttributes(attributes(info), range: NSRange(location: 0, length: s.length))
        // Items that aren't a list's any more have no level: their tabs go.
        if !PageText.nests(info.style) {
            for i in run.reversed() where level(of: all[i]) > 0 {
                s.deleteCharacters(in: NSRange(location: all[i].range.location - range.location, length: level(of: all[i])))
            }
        }
        return s
    }

    // MARK: - Lines that become blocks

    /// The writing line at `caret`, just started with "[ ] " (+ ▸ Subtask, "/" ▸ Subtask), becomes a
    /// subtask titled by the rest of the line. Typing goes through PageKeys, not here.
    func subtaskFromPrefix(at caret: Int) {
        let all = paragraphs()
        guard let (i, p) = paragraph(at: caret, in: all), p.info?.kind == .text else { return }
        let line = (storage.string as NSString).substring(with: p.range)
        let prefix = caret - p.range.location
        makeSubtaskParagraph(i, all, title: (line as NSString).substring(from: prefix), completed: false, caretInTitle: 0)
    }

    /// The line i becomes a subtask with `title` (made when the page is
    /// saved, if it has a title): the writing above stays its block, the
    /// writing below it becomes a new one.
    func makeSubtaskParagraph(_ i: Int, _ all: [Paragraph], title: String, completed: Bool, caretInTitle: Int) {
        guard let info = all[i].info else { return }
        let ref = UUIDv7.generate()
        let sub = ParagraphInfo.subtask(ref: ref)
        let run = blockRun(from: i, all)
        let out = NSMutableAttributedString(string: title, attributes: attributes(sub))
        if completed { out.addAttribute(.pageDone, value: true, range: NSRange(location: 0, length: out.length)) }
        let range: NSRange
        if run.count > 1 {
            out.append(NSAttributedString(string: "\n", attributes: attributes(sub)))
            out.append(reattributed((i + 1)..<run.upperBound, all, ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: info.style)))
            range = NSRange(location: all[i].enclosing.location, length: NSMaxRange(all[run.upperBound - 1].enclosing) - all[i].enclosing.location)
        } else {
            if all[i].enclosing.length > all[i].range.length { out.append(NSAttributedString(string: "\n", attributes: attributes(sub))) }
            range = all[i].enclosing
        }
        drafts["subtask:\(ref.lowercased())"] = .subtask(title: title, completed: completed)
        // Nothing left on the last line: it's the subtask, waiting for its title.
        let finalLine = i == all.count - 1 && out.length == 0
        replace(range, with: out, caret: all[i].range.location + caretInTitle, trailing: finalLine ? .some(sub) : nil)
    }

    /// The line gets a style, as a block of its own (the lines after it stay theirs, as a block of their own).
    func styleLine(_ i: Int, _ all: [Paragraph], _ style: PageBlock.Style, dropping prefix: Int) {
        let info = all[i].info ?? .text()
        let run = blockRun(from: i, all)
        let mine = ParagraphInfo.text(style)
        let line = storage.attributedSubstring(from: all[i].enclosing).mutableCopy() as! NSMutableAttributedString
        line.deleteCharacters(in: NSRange(location: 0, length: min(max(prefix, PageText.nests(style) ? 0 : level(of: all[i])), line.length)))
        line.addAttributes(attributes(mine), range: NSRange(location: 0, length: line.length))
        let out = line
        var end = all[i].enclosing
        if run.count > 1 {
            out.append(reattributed((i + 1)..<run.upperBound, all, ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: info.style)))
            end = NSRange(location: all[i].enclosing.location, length: NSMaxRange(all[run.upperBound - 1].enclosing) - all[i].enclosing.location)
        }
        // Nothing left on the last line: what's typed next takes the style.
        let finalLine = i == all.count - 1 && out.length == 0
        replace(end, with: out, caret: all[i].range.location, trailing: finalLine ? .some(mine) : nil)
    }

    enum LineBlock { case divider, link(String) }

    /// A line becomes a divider or a link block, with writing after it to go on in.
    func replaceLine(_ i: Int, _ all: [Paragraph], with block: LineBlock) {
        let p = all[i]
        let info = p.info ?? .text()
        let run = blockRun(from: i, all)
        let out = NSMutableAttributedString()
        let attachment: PageAttachment
        switch block {
        case .divider: attachment = PageAttachment(blockID: UUIDv7.generate(), kind: .divider, ref: nil)
        case .link(let url):
            let id = UUIDv7.generate()
            attachment = PageAttachment(blockID: UUIDv7.generate(), kind: .link, ref: id)
            drafts["link:\(id)"] = .link(url: url, title: nil)
            let taskID = taskID
            model.perform { engine in
                let link = try await engine.addLink(to: taskID, url: url, id: id)
                await engine.describeFromPage(link.id)
            }
        }
        // The lines above stay their block; the line goes; the lines below (or a new line) follow the block.
        out.append(attachmentString(attachment))
        let after = ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: info.style?.isList == true ? info.style : nil)
        out.append(NSAttributedString(string: "\n", attributes: attachmentAttributes.merging([.pageBlock: attachment.blockID ?? ""]) { a, _ in a }))
        var range = p.enclosing
        if run.count > 1 {
            out.append(reattributed((i + 1)..<run.upperBound, all, after))
            range = NSRange(location: p.enclosing.location, length: NSMaxRange(all[run.upperBound - 1].enclosing) - p.enclosing.location)
            replace(range, with: out, caret: p.range.location + 2)
        } else {
            let hasNewline = p.enclosing.length > p.range.length
            if hasNewline {
                // Writing follows already: a new empty line before it.
                out.append(NSAttributedString(string: "\n", attributes: attributes(after)))
            }
            replace(range, with: out, caret: p.range.location + 2, trailing: hasNewline ? nil : .some(after))
        }
    }

    /// Deletes a block: its line goes, its row goes (undo brings it back),
    /// and the writing on either side joins (as a remove does in the document).
    func deleteBlock(_ blockID: String) {
        let all = paragraphs()
        guard let i = all.firstIndex(where: { $0.blockID == blockID }) else { return }
        let p = all[i]
        selectedBlock = nil
        var range = p.enclosing
        var replacement = NSMutableAttributedString()
        if p.enclosing.length == p.range.length, i > 0 {
            // The last line: the newline before it goes instead.
            range = NSRange(location: p.range.location - 1, length: p.range.length + 1)
        } else if i > 0, let above = all[i - 1].info, above.kind == .text, i + 1 < all.count, let below = all[i + 1].info, below.kind == .text, below.block != above.block {
            // Writing on both sides joins into the block above.
            let run = blockRun(from: i + 1, all)
            range = NSRange(location: p.enclosing.location, length: NSMaxRange(all[run.upperBound - 1].enclosing) - p.enclosing.location)
            replacement = reattributed(run, all, above)
        }
        replace(range, with: replacement, caret: range.location)
    }

    // MARK: - Keys (PageKeys: the rules, shared with the iPhone)

    /// The shortcut just made (`PageKeys.Undo`), with the page and caret it
    /// left: Backspace undoes it while nothing else has happened since.
    /// (The page as lines, not as the view has it: a save's redraw doesn't change them.)
    private var lastShortcut: (undo: PageKeys.Undo, lines: [PageKeys.Line], caret: PageKeys.Caret)?

    /// The page as lines, the caret's line and offset, the selected block, and the shortcut just made.
    func keysState(extraEmptyLine: Bool = false) -> (PageKeys.State, [Paragraph]) {
        let all = paragraphs()
        let ns = storage.string as NSString
        var lines: [PageKeys.Line] = []
        for p in all {
            if let a = p.attachment {
                lines.append(PageKeys.Line(block: a.blockID ?? UUIDv7.generate(), kind: a.kind, ref: a.ref))
                continue
            }
            let info = p.info ?? .text()
            let text = ns.substring(with: p.range)
            if info.kind == .subtask {
                let draft = p.range.length > 0 ? storage.attribute(.pageDone, at: p.range.location, effectiveRange: nil) as? Bool : nil
                lines.append(.subtask(text, ref: info.ref ?? UUIDv7.generate(), done: isDone(ref: info.ref, draft: draft), block: info.block))
            } else {
                var marks: [PageMark] = []
                for name in PageMark.Name.allCases where p.range.length > 0 {
                    storage.enumerateAttribute(.pageMark(name), in: p.range) { value, r, _ in
                        guard value as? Bool == true else { return }
                        let start = r.location - p.range.location
                        marks.append(PageMark(name, Self.scalarOffset(text, start), Self.scalarOffset(text, start + r.length)))
                    }
                }
                lines.append(.text(text, style: info.style, marks: marks, block: info.block))
            }
        }
        let location = textView.selectedRange().location
        var caret = PageKeys.Caret(line: max(0, lines.count - 1), offset: 0)
        if let (i, p) = paragraph(at: location, in: all) { caret = PageKeys.Caret(line: i, offset: location - p.range.location) }
        if extraEmptyLine {
            lines.append(.text("", block: "end"))
            caret = PageKeys.Caret(line: lines.count - 1, offset: 0)
        }
        var state = PageKeys.State(lines: lines, caret: caret, selected: selectedBlock)
        if let last = lastShortcut, last.caret == caret, last.lines == lines, !extraEmptyLine { state.shortcut = last.undo }
        return (state, all)
    }

    /// A key by the rules: the page changed as they say (true), or the text view types it (false).
    func press(_ key: PageKeys.Key) -> Bool {
        let (state, _) = keysState()
        return apply(PageKeys.press(key, state), key: key, from: state)
    }

    /// Backspace at the start of the empty writing after the page's blocks: as on an
    /// empty line after the last one (a subtask's title takes the caret; a link is selected).
    func backspaceAtEnd() -> Bool {
        placeLeftovers()
        let (state, _) = keysState(extraEmptyLine: true)
        guard case .changed(var change) = PageKeys.press(.backspace, state) else { return true }
        // Still there (a block selected): that line is the end's own, not the page's.
        if change.state.lines.last?.block == "end" { change.state.lines.removeLast() }
        change.state.caret = PageKeys.clamped(change.state.caret, change.state.lines)
        var page = state
        page.lines.removeLast()
        window?.makeFirstResponder(textView)
        return apply(.changed(change), key: .backspace, from: page)
    }

    @discardableResult
    func apply(_ outcome: PageKeys.Outcome, key: PageKeys.Key, from state: PageKeys.State) -> Bool {
        lastShortcut = nil
        guard case .changed(let change) = outcome else {
            if selectedBlock != nil { selectedBlock = nil; textView.needsDisplay = true }
            return false
        }
        let new = change.state
        // A shortcut made as a key is typed (not Backspace taking one back): what the key typed
        // plainly first, as its own undo step, so ⌘Z gives back "- " as Backspace does.
        if let undo = new.shortcut, key != .backspace, undo.lines != state.lines {
            draw(undo.lines, caret: undo.caret, from: state.lines)
            if self.undo.groupingLevel > 0 { self.undo.endUndoGrouping(); self.undo.beginUndoGrouping() }
            draw(new.lines, caret: new.caret, from: undo.lines)
        } else {
            draw(new.lines, caret: new.caret, from: state.lines)
        }
        for line in PageKeys.newSubtasks(from: state.lines, to: new.lines) {
            guard let ref = line.ref?.lowercased() else { continue }
            drafts["subtask:" + ref] = .subtask(title: line.text, completed: line.done)
        }
        for (id, url) in change.links {
            drafts["link:\(id)"] = .link(url: url, title: nil)
            let taskID = taskID
            model.perform { engine in
                let link = try await engine.addLink(to: taskID, url: url, id: id)
                await engine.describeFromPage(link.id)
            }
        }
        keepSelectedBlock = true
        selectedBlock = new.selected
        keepSelectedBlock = false
        if let undo = new.shortcut { lastShortcut = (undo, new.lines, PageKeys.clamped(new.caret, new.lines)) }
        textView.needsDisplay = true
        relayout()
        return true
    }

    /// Draws `lines` in place of `old` (what the view shows), changing only the lines
    /// between the ones they share at the start and the end, as one undo step.
    func draw(_ lines: [PageKeys.Line], caret: PageKeys.Caret, from old: [PageKeys.Line]) {
        guard !lines.isEmpty else { return }
        let all = paragraphs()
        guard all.count == old.count else { return }
        var start = 0
        while start < min(old.count, lines.count), old[start] == lines[start] { start += 1 }
        var end = 0
        while end < min(old.count, lines.count) - start, old[old.count - 1 - end] == lines[lines.count - 1 - end] { end += 1 }
        let out = NSMutableAttributedString()
        let range: NSRange
        if end == 0 {
            // To the end of the page: the last lines (one at least on each side) are drawn again.
            start = min(start, old.count - 1, lines.count - 1)
            let from = all[start].enclosing.location
            range = NSRange(location: from, length: storage.length - from)
            for (k, line) in lines[start...].enumerated() {
                let (text, newline) = lineString(line)
                out.append(text)
                if start + k < lines.count - 1 { out.append(NSAttributedString(string: "\n", attributes: newline)) }
            }
        } else {
            let from = start < old.count ? all[start].enclosing.location : storage.length
            let to = all[old.count - end].enclosing.location
            range = NSRange(location: from, length: to - from)
            for line in lines[start..<(lines.count - end)] {
                let (text, newline) = lineString(line)
                out.append(text)
                out.append(NSAttributedString(string: "\n", attributes: newline))
            }
        }
        let last = lines[lines.count - 1]
        // The last line's look, for when it's empty: now, or once its words are deleted (not the look of
        // the line that was last before).
        let trailingInfo: ParagraphInfo?? = .some(last.isObject ? nil : info(of: last))
        if range.length == 0, out.length == 0 {
            if last.text.isEmpty, let trailingInfo { setTrailing(trailingInfo); restyle(); updateTypingAttributes() }
        } else {
            replace(range, with: out, caret: nil, trailing: trailingInfo)
        }
        let now = paragraphs()
        if caret.line < now.count {
            let p = now[caret.line]
            textView.setSelectedRange(NSRange(location: p.range.location + min(caret.offset, p.range.length), length: 0))
            updateTypingAttributes()
        }
    }

    func info(of line: PageKeys.Line) -> ParagraphInfo {
        ParagraphInfo(block: line.block, kind: line.kind == .subtask ? .subtask : .text, style: line.style, ref: line.ref)
    }

    /// A line as the view draws it, and the attributes of the newline after it.
    func lineString(_ line: PageKeys.Line) -> (NSAttributedString, [NSAttributedString.Key: Any]) {
        if line.isObject {
            let a = PageAttachment(blockID: line.block, kind: line.kind, ref: line.ref)
            return (attachmentString(a), attachmentAttributes.merging([.pageBlock: line.block]) { a, _ in a })
        }
        let info = info(of: line)
        let attrs = attributes(info, level: PageText.level(line.text, line.style))
        let text = NSMutableAttributedString(string: line.text, attributes: attrs)
        if line.kind == .subtask, line.done { text.addAttribute(.pageDone, value: true, range: NSRange(location: 0, length: text.length)) }
        for mark in line.marks {
            if let r = Self.utf16Range(line.text, mark.start, mark.end) { text.addAttribute(.pageMark(mark.name), value: true, range: r) }
        }
        return (text, attrs)
    }

    // MARK: - Making and deleting rows

    /// Where a new subtask goes among the subtasks, by the page's order.
    func placement(of ref: String) -> SyncEngine.Placement {
        PageText.subtaskPlacements(refs: paragraphs().compactMap { $0.info?.kind == .subtask ? $0.info?.ref : nil },
                                   known: Set(children.subtasks.map(\.id)), making: [ref])[ref] ?? .bottom
    }

    /// The row's id as stored (refs read lowercase).
    func rowID(_ key: String) -> String {
        guard let colon = key.firstIndex(of: ":") else { return key }
        let id = String(key[key.index(after: colon)...])
        return children.ordered.first { $0.key == key }?.id ?? id
    }

    /// A pasted address on its own becomes a link, placed where it was pasted.
    func embedLink(_ address: String, title: String? = nil, at index: Int? = nil) {
        var url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !LinkRecord.isAddress(url), url.contains("."), !url.contains(" ") { url = "https://" + url }
        guard LinkRecord.isAddress(url) else { return }
        let id = UUIDv7.generate()
        drafts["link:\(id)"] = .link(url: url, title: title)
        insertAttachment(PageAttachment(blockID: UUIDv7.generate(), kind: .link, ref: id), at: index ?? caretOrEnd)
        let (taskID, address) = (taskID, url)
        model.perform { engine in
            let link = try await engine.addLink(to: taskID, url: address, title: title, id: id)
            await engine.describeFromPage(link.id)
        }
    }

    /// Dropped files become the to-do's files, placed where they were dropped.
    func embedFiles(_ urls: [URL], at index: Int? = nil) {
        var at = index ?? caretOrEnd
        for url in urls {
            let id = UUIDv7.generate()
            drafts["file:\(id)"] = .file(nil, name: url.lastPathComponent)
            let before = storage.length
            insertAttachment(PageAttachment(blockID: UUIDv7.generate(), kind: .file, ref: id), at: at)
            at += storage.length - before
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let (taskID, path) = (taskID, url.path)
            model.perform { _ = try await $0.attachFile(to: taskID, path: path, contentType: type, id: id) }
        }
    }

    /// An attachment put in at a place, on a line of its own (an empty line is replaced).
    func insertAttachment(_ attachment: PageAttachment, at index: Int) {
        let all = paragraphs()
        let index = min(max(0, index), storage.length)
        if let (_, p) = paragraph(at: index, in: all), p.range.length == 0, p.info?.kind == .text, p.enclosing.length > 0 {
            // An empty line: the attachment takes it.
            let out = NSMutableAttributedString(attributedString: attachmentString(attachment))
            out.append(NSAttributedString(string: "\n", attributes: attachmentAttributes.merging([.pageBlock: attachment.blockID ?? ""]) { a, _ in a }))
            return replace(p.enclosing, with: out, caret: p.range.location + out.length)
        }
        let out = NSMutableAttributedString()
        let previous = index > 0 ? storage.attributes(at: index - 1, effectiveRange: nil) : [:]
        if index > 0, (storage.string as NSString).character(at: index - 1) != 10 {
            out.append(NSAttributedString(string: "\n", attributes: info(previous).map(attributes) ?? attachmentAttributes))
        }
        out.append(attachmentString(attachment))
        if index < storage.length, (storage.string as NSString).character(at: index) != 10 {
            out.append(NSAttributedString(string: "\n", attributes: attachmentAttributes.merging([.pageBlock: attachment.blockID ?? ""]) { a, _ in a }))
        } else if index < storage.length {
            // The newline after it is the attachment's line's.
        }
        replace(NSRange(location: index, length: 0), with: out, caret: index + out.length)
    }

    /// + ▸ Subtask: a subtask line at the end, ready to type the title (its row is made when it has one).
    func startSubtask() {
        window?.makeFirstResponder(textView)
        let all = paragraphs()
        let last = all.last
        if let last, last.info?.kind == .text, last.info?.style == nil, last.range.length == 0, let info = last.info {
            // The empty last line takes it.
            replace(NSRange(location: storage.length, length: 0), with: NSAttributedString(string: "[ ] ", attributes: attributes(info)), caret: storage.length + 4)
            subtaskFromPrefix(at: storage.length)
            return
        }
        let info = ParagraphInfo.text()
        let out = NSMutableAttributedString()
        if storage.length > 0 {
            let lastAttrs: [NSAttributedString.Key: Any] = last.flatMap { p in p.attachment != nil ? attachmentAttributes.merging([.pageBlock: p.blockID ?? ""]) { a, _ in a } : p.info.map(attributes) } ?? attachmentAttributes
            out.append(NSAttributedString(string: "\n", attributes: lastAttrs))
        }
        out.append(NSAttributedString(string: "[ ] ", attributes: attributes(info)))
        textView.isHidden = false
        replace(NSRange(location: storage.length, length: 0), with: out, caret: storage.length + out.length)
        subtaskFromPrefix(at: storage.length)
        drawLeftovers()
        fit()
    }

    /// A click on the page past its writing (or on its hint): the caret goes at the end.
    func focusEnd() {
        if isEndShown {
            window?.makeFirstResponder(endView)
            endView.setSelectedRange(NSRange(location: endStorage.length, length: 0))
            // Where you'll type is in view (the end may be far down a long page).
            endView.scrollRangeToVisible(endView.selectedRange())
        } else {
            textView.isHidden = false
            window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: storage.length, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    /// A click on the page itself (between its parts, past the end): writing starts there.
    override func mouseDown(with event: NSEvent) { focusEnd() }

    var caretOrEnd: Int {
        window?.firstResponder === textView ? textView.selectedRange().upperBound : storage.length
    }

    /// A line for each child nothing places, in the order they're drawn (each with its newline).
    func leftoverLines() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let placed = childKeys()
        for child in children.ordered where !placed.contains(child.key) {
            if case .subtask(let row) = child {
                let info = ParagraphInfo.subtask(ref: row.id)
                out.append(NSAttributedString(string: row.title + "\n", attributes: attributes(info)))
            } else {
                let a = PageAttachment(blockID: UUIDv7.generate(), kind: child.kind, ref: child.id)
                out.append(attachmentString(a))
                out.append(NSAttributedString(string: "\n", attributes: attachmentAttributes.merging([.pageBlock: a.blockID ?? ""]) { a, _ in a }))
            }
        }
        return out
    }

    /// The children nothing placed go on the page, where they're drawn: the caret can be beside
    /// them, and the keys work on them.
    func placeLeftovers() {
        let lines = NSMutableAttributedString(attributedString: leftoverLines())
        guard lines.length > 0 else { return }
        lines.deleteCharacters(in: NSRange(location: lines.length - 1, length: 1))
        if storage.length > 0 {
            let all = paragraphs()
            let last = all.last.flatMap { p in p.attachment != nil ? attachmentAttributes.merging([.pageBlock: p.blockID ?? ""]) { a, _ in a } : p.info.map(attributes) } ?? attachmentAttributes
            lines.insert(NSAttributedString(string: "\n", attributes: last), at: 0)
        }
        replace(NSRange(location: storage.length, length: 0), with: lines, caret: nil)
        drawLeftovers()
        fit()
    }

    /// Write Above, in a block's menu: an empty line above it, the caret there (as Return does
    /// before it, or with it selected).
    @objc func writeAboveItem(_ sender: NSMenuItem) {
        guard let t = target(sender) else { return }
        if t.blockID == nil { placeLeftovers() }
        guard let id = t.blockID ?? paragraphs().first(where: { ($0.attachment?.key ?? $0.info?.ref.map { "subtask:" + $0.lowercased() }) == t.key && t.key != nil })?.blockID else { return }
        let (state, _) = keysState()
        textView.isHidden = false
        window?.makeFirstResponder(textView)
        apply(.changed(PageKeys.Change(state: PageKeys.lineAbove(id, state))), key: .return, from: state)
    }

    /// A click on the title of a subtask drawn after the page (added elsewhere): the children
    /// nothing placed go on the page, and the caret goes where the click was, in its title.
    func editLeftover(_ event: NSEvent) -> Bool {
        guard let hit = block(at: event, in: leftovers), hit.kind == .subtask, !DetailDesign.isOnSubtaskBox(x: Double(hit.x)),
              let layout = leftovers.layoutManager, let container = leftovers.textContainer else { return false }
        let point = leftovers.convert(event.locationInWindow, from: nil)
        let origin = leftovers.textContainerOrigin
        let index = layout.characterIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard let line = paragraphs(leftoverStorage).first(where: { NSLocationInRange(index, $0.enclosing) || index == NSMaxRange($0.range) }), let ref = line.info?.ref else { return false }
        let offset = min(max(0, index - line.range.location), line.range.length)
        placeLeftovers()
        guard let placed = paragraphs().first(where: { $0.info?.kind == .subtask && $0.info?.ref?.lowercased() == ref.lowercased() }) else { return false }
        textView.isHidden = false
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: placed.range.location + min(offset, placed.range.length), length: 0))
        return true
    }

    /// Whether the pointer is on the title of a subtask drawn after the page (a click there types in it).
    func isOnLeftoverTitle(_ event: NSEvent) -> Bool {
        guard let hit = block(at: event, in: leftovers), hit.kind == .subtask else { return false }
        return !DetailDesign.isOnSubtaskBox(x: Double(hit.x))
    }

    /// ← or ↑ at the start of the empty writing after the page's blocks: the caret goes before the
    /// last one (← after it), so Return there makes a line above it.
    func leaveEnd(up: Bool) -> Bool {
        placeLeftovers()
        guard storage.length > 0 else { return false }
        window?.makeFirstResponder(textView)
        let last = paragraphs().last?.range.location ?? storage.length
        textView.setSelectedRange(NSRange(location: up ? last : storage.length, length: 0))
        return true
    }

    /// Writing at the end, after the children nothing placed: they're placed
    /// first, then what was typed goes on in the page.
    func writeAtEnd() {
        let typed = endStorage.string
        guard !typed.isEmpty else { return }
        programmatic = true
        endStorage.setAttributedString(NSAttributedString())
        programmatic = false
        let out = NSMutableAttributedString()
        let all = paragraphs()
        let lastAttrs: [NSAttributedString.Key: Any] = all.last.flatMap { p in p.attachment != nil ? attachmentAttributes.merging([.pageBlock: p.blockID ?? ""]) { a, _ in a } : p.info.map(attributes) } ?? attachmentAttributes
        if storage.length > 0 { out.append(NSAttributedString(string: "\n", attributes: lastAttrs)) }
        out.append(leftoverLines())
        let info = ParagraphInfo.text()
        // Its last key goes in by the rules, as if typed on the page ("[] ", "# ", "---" make blocks).
        let last = typed.last.map(String.init)
        let ruled = last.map { [" ", "-", "*", "`"].contains($0) } ?? false
        let first = ruled ? String(typed.dropLast()) : typed
        out.append(NSAttributedString(string: first, attributes: attributes(info)))
        textView.isHidden = false
        window?.makeFirstResponder(textView)
        replace(NSRange(location: storage.length, length: 0), with: out, caret: storage.length + out.length,
                trailing: first.hasSuffix("\n") || first.isEmpty ? .some(info) : nil)
        drawLeftovers()
        fit()
        if ruled, let last, !press(.type(last)) {
            textView.insertText(last, replacementRange: textView.selectedRange())
        }
        if typed.hasSuffix("/") { typedSlash(at: storage.length) }
    }

    /// A block was deleted from the page: its row goes too (remembered, so undo can bring it back).
    func deleteRow(_ key: String) {
        guard let draft = stored(key) ?? drafts[key] else { return }
        deleted[key] = draft
        drafts[key] = nil
        let id = rowID(key)
        guard stored(key) != nil else { return }
        let kind = draft.kind
        model.perform { engine in
            switch kind {
            case .subtask: try await engine.deleteSubtask(id)
            case .file: try await engine.deleteFile(id)
            case .link: try await engine.deleteLink(id)
            case .note, .text, .divider: break
            }
        }
    }

    /// The row a key points at, as the store has it.
    func stored(_ key: String) -> PageDraft? {
        children.ordered.first { $0.key == key }.map(PageDraft.init)
    }

    /// Undo put back a deleted row's block: the row comes back as a new one.
    func remake(_ draft: PageDraft, attachment: PageAttachment?, paragraph: Paragraph?) {
        let id = UUIDv7.generate()
        let taskID = taskID
        if let attachment { attachment.ref = id }
        if let paragraph {
            storage.addAttribute(.pageRef, value: id, range: paragraph.enclosing.length > 0 ? paragraph.enclosing : NSRange(location: 0, length: 0))
            if paragraph.enclosing.length == 0, var t = trailing { t.ref = id; trailing = t }
        }
        drafts["\(draft.kind.rawValue):\(id)"] = draft
        switch draft {
        case .subtask(let title, let completed):
            let placement = placement(of: id)
            model.perform { try await $0.addSubtask(to: taskID, title: title, completed: completed, placement: placement, id: id) }
        case .link(let url, let title):
            model.perform { _ = try await $0.addLink(to: taskID, url: url, title: title, id: id) }
        case .file(let file, _):
            guard let file else { return }
            model.perform { engine in
                let local = try await FileCache.shared.file(file, engine: engine)
                _ = try await engine.attachFile(to: taskID, path: local.path, contentType: file.contentType, id: id)
            }
        }
    }

    // MARK: - Saving

    @objc private func finishEditing() { if saveTask != nil { saveNow() } }

    func scheduleSave() {
        saveTask?.cancel()
        Deferred.begin()
        saveTask = Task { [weak self] in
            defer { Deferred.end() }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// The page as the view has it: its blocks, the subtasks to make (typed
    /// here, with a title now) and the ones to rename (titles typed). Blocks
    /// the view didn't draw (writing that's only whitespace, a row that isn't
    /// here) stay where they were.
    func read() -> (blocks: [PageBlock], make: [(ref: String, title: String, completed: Bool)], rename: [(id: String, title: String)]) {
        let all = paragraphs()
        var blocks: [PageBlock] = []
        var make: [(String, String, Bool)] = []
        var rename: [(String, String)] = []
        var used = Set<String>()
        var group: (info: ParagraphInfo, lines: [NSAttributedString])?
        func flush() {
            guard let g = group else { return }
            group = nil
            let joined = NSMutableAttributedString()
            for (i, line) in g.lines.enumerated() {
                if i > 0 { joined.append(NSAttributedString(string: "\n")) }
                joined.append(line)
            }
            let text = joined.string
            var marks: [PageMark] = []
            for name in PageMark.Name.allCases {
                joined.enumerateAttribute(.pageMark(name), in: NSRange(location: 0, length: joined.length)) { value, range, _ in
                    guard value as? Bool == true else { return }
                    marks.append(PageMark(name, Self.scalarOffset(text, range.location), Self.scalarOffset(text, NSMaxRange(range))))
                }
            }
            blocks.append(.text(text, style: g.info.style, marks: marks, id: g.info.block))
        }
        for (i, p) in all.enumerated() {
            if let a = p.attachment {
                flush()
                if a.blockID == nil || used.contains(a.blockID!) { a.blockID = UUIDv7.generate() }
                used.insert(a.blockID!)
                if a.kind == .divider { blocks.append(.divider(id: a.blockID!)) } else if let ref = a.ref { blocks.append(.child(a.kind, ref: ref, id: a.blockID!)) }
                continue
            }
            // The empty view of a page with nothing on it draws no block.
            if all.count == 1, p.enclosing.length == 0, trailing == nil, storage.length == 0 { continue }
            guard var info = p.info ?? (i > 0 ? all[i - 1].info.flatMap { $0.kind == .text ? $0 : nil } : nil) ?? Optional(ParagraphInfo.text()) else { continue }
            let line = storage.attributedSubstring(from: p.range)
            if info.kind == .subtask {
                flush()
                if used.contains(info.block) { info.block = UUIDv7.generate(); setInfo(info, for: p) }
                used.insert(info.block)
                let title = line.string.trimmingCharacters(in: .whitespaces)
                guard let ref = info.ref else { continue }
                let exists = children.subtasks.contains { $0.id.lowercased() == ref.lowercased() }
                if !exists {
                    guard !title.isEmpty else { continue }
                    // Ticked: its title says so, else the line it was made as ("[x] " with no title yet).
                    var drafted = false
                    if case .subtask(_, let c)? = drafts["subtask:\(ref.lowercased())"] { drafted = c }
                    let done = (p.range.length > 0 ? storage.attribute(.pageDone, at: p.range.location, effectiveRange: nil) as? Bool : nil) ?? drafted
                    make.append((ref, title, done))
                    drafts["subtask:\(ref.lowercased())"] = .subtask(title: title, completed: done)
                } else if !title.isEmpty, title != drawnTitles[ref.lowercased()] {
                    rename.append((ref, title))
                    drawnTitles[ref.lowercased()] = title
                }
                blocks.append(.child(.subtask, ref: ref, id: info.block))
                continue
            }
            if let g = group, g.info.block == info.block {
                group?.lines.append(line)
                continue
            }
            flush()
            if used.contains(info.block) { info.block = UUIDv7.generate(); setInfo(info, for: p) }
            if p.info == nil { setInfo(info, for: p) }
            used.insert(info.block)
            group = (info, [line])
        }
        flush()
        // Blocks the view didn't draw stay after the block before them.
        let ids = Set(blocks.map(\.id))
        var out = blocks
        for (i, block) in (base?.blocks ?? []).enumerated() where !ids.contains(block.id) && !drawnIDs.contains(block.id) {
            let anchor = (base?.blocks ?? [])[..<i].last { b in out.contains { $0.id == b.id } }
            let at = anchor.flatMap { a in out.firstIndex { $0.id == a.id } }.map { $0 + 1 } ?? 0
            out.insert(block, at: at)
        }
        return (out, make, rename)
    }

    /// Gives a paragraph a block (writes its attributes; the empty last line keeps it aside).
    func setInfo(_ info: ParagraphInfo, for p: Paragraph) {
        if p.enclosing.length == 0 { trailing = info; return }
        storage.addAttributes([.pageBlock: info.block, .pageKind: info.kind.rawValue], range: p.enclosing)
    }

    /// Writes what changed since editing began, merged into the stored page
    /// (someone else's edit that arrived meanwhile stays). A page is made only
    /// once there's something on it.
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        // One save at a time: the next one starts from what this one wrote.
        guard saving == 0 else { scheduleSave(); return }
        dirty = false
        let (blocks, make, rename) = read()
        let from = base
        let edits = PageText.edits(from: from?.blocks ?? [], to: blocks)
        guard !edits.isEmpty || !make.isEmpty || !rename.isEmpty else { refreshSoon(); return }
        saving += 1
        Deferred.begin()
        let engine = model.engine, coordinator = model.coordinator, taskID = taskID
        // Each after the ones before it on the page, those made in this save too (they're made in order).
        let placements = PageText.subtaskPlacements(refs: paragraphs().compactMap { $0.info?.kind == .subtask ? $0.info?.ref : nil },
                                                    known: Set(children.subtasks.map(\.id)), making: make.map(\.ref))
        let session = from.flatMap { b in self.session?.pageID == b.pageID ? self.session : nil }
        Task { [weak self] in
            var next: PageBase?
            do {
                for m in make { _ = try await engine.addSubtask(to: taskID, title: m.title, completed: m.completed, placement: placements[m.ref] ?? .bottom, id: m.ref) }
                for r in rename { try await engine.renameSubtask(r.id, title: r.title) }
                if !edits.isEmpty {
                    if let session {
                        // A failed push is fine: the edit is stored and the next sync sends it.
                        next = try await session.edit(from: from, edits)
                    } else {
                        next = try await engine.editPage(taskID: taskID, from: from, edits)
                    }
                } else {
                    next = from
                }
            } catch {
                await MainActor.run { self?.model.present(error) }
            }
            await coordinator.nudge()
            await MainActor.run {
                Deferred.end()
                guard let self else { return }
                self.saving -= 1
                // Where the next edit starts from, even if typing goes on (refresh only moves it when the view is in step).
                if let next { self.base = next; self.drawnIDs.formUnion(blocks.map(\.id)) }
                self.refresh()
            }
        }
    }

    func refreshSoon() { DispatchQueue.main.async { [weak self] in self?.refresh() } }

    func openSession(_ pageID: String) {
        let session = PageSession(engine: model.engine, transport: model.transport, pageID: pageID)
        self.session = session
        Task {
            try? await session.open { [weak self] _ in
                // Someone's edit, already merged into the stored page.
                DispatchQueue.main.async { self?.refresh() }
            }
        }
    }

    /// Leaving the to-do: what was typed is saved first.
    func close() {
        formatBar.hide()
        saveTask?.cancel()
        saveTask = nil
        let session = session
        // Kept alive until the last save is written (a save may be on its way).
        Task { @MainActor in
            while self.saving > 0 { try? await Task.sleep(for: .milliseconds(50)) }
            self.saveNow()
            while self.saving > 0 { try? await Task.sleep(for: .milliseconds(50)) }
            await session?.close()
        }
    }

    // MARK: - The / menu

    struct SlashItem {
        let title: String
        let symbol: String
        /// What typing does the same (shown at the item's end): "[ ]", "#", "---"…
        var hint = ""
        let run: (PageEditor) -> Void
    }

    static let slashItems: [SlashItem] = [
        SlashItem(title: String(localized: "Subtask"), symbol: "checklist", hint: "[ ]") { $0.slashSubtask() },
        SlashItem(title: String(localized: "Link"), symbol: "link", hint: String(localized: "paste")) { $0.slashLink() },
        SlashItem(title: String(localized: "Photo"), symbol: "photo") { $0.slashFile(images: true) },
        SlashItem(title: String(localized: "File"), symbol: "doc") { $0.slashFile(images: false) },
        SlashItem(title: String(localized: "Heading"), symbol: "textformat.size.larger", hint: "#") { $0.slashStyle(.heading) },
        SlashItem(title: String(localized: "Subheading"), symbol: "textformat.size", hint: "##") { $0.slashStyle(.subheading) },
        SlashItem(title: String(localized: "Bulleted List"), symbol: "list.bullet", hint: "-") { $0.slashStyle(.bullet) },
        SlashItem(title: String(localized: "Numbered List"), symbol: "list.number", hint: "1.") { $0.slashStyle(.number) },
        SlashItem(title: String(localized: "Quote"), symbol: "text.quote", hint: ">") { $0.slashStyle(.quote) },
        SlashItem(title: String(localized: "Divider"), symbol: "minus", hint: "---") { $0.slashDivider() },
    ]

    /// "/" on an empty line: the menu at the caret. Typing picks by name,
    /// ↑↓ and Return choose, Escape closes it (and the "/" stays).
    func typedSlash(at caret: Int) {
        guard let (_, p) = paragraph(at: caret), p.info?.kind == .text,
              (storage.string as NSString).substring(with: p.range) == "/" else { return }
        let menu = NSMenu()
        for (i, item) in Self.slashItems.enumerated() {
            let m = menu.addItem(withTitle: item.title, action: #selector(slashChosen(_:)), keyEquivalent: "")
            m.target = self
            m.tag = i
            m.image = NSImage.icon(item.symbol, side: 16)
            if !item.hint.isEmpty {
                // The title, then its typed shortcut at the menu's end in the faint text colour.
                let tabs = NSMutableParagraphStyle()
                tabs.tabStops = [NSTextTab(textAlignment: .right, location: 200)]
                let title = NSMutableAttributedString(string: item.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: tabs])
                title.append(NSAttributedString(string: "\t" + item.hint, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                                                                                      .foregroundColor: palette.fgTertiary, .paragraphStyle: tabs]))
                m.attributedTitle = title
            }
        }
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let glyph = layout.glyphIndexForCharacter(at: max(0, caret - 1))
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let point = NSPoint(x: rect.minX + textView.textContainerOrigin.x, y: rect.maxY + textView.textContainerOrigin.y + 4)
        slashMenuShown = true
        // The snapshot automation picks with pageSlash (a menu open here would wait for a person).
        if !Self.automated { menu.popUp(positioning: nil, at: point, in: textView) }
    }

    @objc func slashChosen(_ sender: NSMenuItem) { chooseSlash(Self.slashItems[sender.tag].title) }

    /// Set by the snapshot automation: the / menu isn't opened (a step picks from it).
    static var automated = false
    /// The / menu was opened (and nothing picked yet).
    private(set) var slashMenuShown = false

    /// The title of the block selected by Backspace (for the report).
    var selectedTitle: String? {
        selectedBlock.flatMap { id in paragraphs().first { $0.blockID == id } }.map(title(of:))
    }

    /// Picks a / menu item by its title (the "/" goes first).
    func chooseSlash(_ title: String) {
        slashMenuShown = false
        guard let item = Self.slashItems.first(where: { $0.title == title }) else { return }
        let caret = textView.selectedRange().location
        let all = paragraphs()
        if let (i, p) = paragraph(at: caret, in: all), (storage.string as NSString).substring(with: p.range) == "/" {
            // The line stays (empty, and the last line keeps its look).
            let last = i == all.count - 1 && p.enclosing.length == p.range.length
            replace(NSRange(location: p.range.location, length: 1), with: NSAttributedString(), caret: p.range.location,
                    trailing: last ? .some(p.info ?? .text()) : nil)
        }
        item.run(self)
    }

    func currentLine() -> (Int, [Paragraph])? {
        let all = paragraphs()
        return paragraph(at: textView.selectedRange().location, in: all).map { ($0.0, all) }
    }

    func slashSubtask() {
        // A subtask line to type the title in (its row is made when it has one).
        guard let (_, all) = currentLine(), let (_, p) = paragraph(at: textView.selectedRange().location, in: all), p.info?.kind == .text else { return startSubtask() }
        replace(NSRange(location: p.range.location, length: 0), with: NSAttributedString(string: "[ ] ", attributes: attributes(p.info!)), caret: p.range.location + 4)
        subtaskFromPrefix(at: p.range.location + 4)
    }

    func slashLink() {
        guard let text = Prompt.text(String(localized: "Add Link"), message: String(localized: "A web page, an email or any address."), placeholder: "https://"),
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        embedLink(text, at: textView.selectedRange().location)
    }

    func slashFile(images: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        if images { panel.allowedContentTypes = [.image] }
        let at = textView.selectedRange().location
        guard panel.runModal() == .OK else { return }
        embedFiles(panel.urls, at: at)
    }

    func slashStyle(_ style: PageBlock.Style) {
        guard let (i, all) = currentLine(), (all[i].info?.kind ?? .text) == .text else { return }
        styleLine(i, all, style, dropping: 0)
    }

    func slashDivider() {
        guard let (i, all) = currentLine(), (all[i].info?.kind ?? .text) == .text else { return }
        replaceLine(i, all, with: .divider)
    }

    // MARK: - Marks

    /// ⌘B, ⌘I, ⌘U and the format bar: the mark over the selected writing, on unless all of it
    /// has it already (then off). Subtasks and attached things aren't marked.
    func toggleMark(_ name: PageMark.Name) {
        let range = textView.selectedRange()
        guard range.length > 0, let out = Self.toggled(name, storage.attributedSubstring(from: range)) else { return }
        replace(range, with: out, caret: nil)
        textView.setSelectedRange(range)
        formatBar.update()
    }

    /// The writing in `text`, line by line (not the line breaks; not subtasks or attachments).
    static func writing(in text: NSAttributedString) -> [NSRange] {
        var out: [NSRange] = []
        let ns = text.string as NSString
        text.enumerateAttribute(.pageKind, in: NSRange(location: 0, length: text.length)) { kind, range, _ in
            guard kind as? String == PageBlock.Kind.text.rawValue else { return }
            var start = range.location
            for i in range.location..<range.upperBound where ns.character(at: i) == 10 || ns.character(at: i) == 0xFFFC {
                if i > start { out.append(NSRange(location: start, length: i - start)) }
                start = i + 1
            }
            if range.upperBound > start { out.append(NSRange(location: start, length: range.upperBound - start)) }
        }
        return out
    }

    /// Whether every character of the writing in `text` has the mark (none: false).
    static func allMarked(_ name: PageMark.Name, _ text: NSAttributedString) -> Bool {
        let writing = writing(in: text)
        guard !writing.isEmpty else { return false }
        return writing.allSatisfy { r in
            var every = true
            text.enumerateAttribute(.pageMark(name), in: r) { value, _, stop in if value as? Bool != true { every = false; stop.pointee = true } }
            return every
        }
    }

    /// `text` with the mark toggled over its writing (nil: there's no writing in it).
    static func toggled(_ name: PageMark.Name, _ text: NSAttributedString) -> NSAttributedString? {
        let writing = writing(in: text)
        guard !writing.isEmpty else { return nil }
        let off = allMarked(name, text)
        let out = NSMutableAttributedString(attributedString: text)
        for r in writing {
            if off { out.removeAttribute(.pageMark(name), range: r) } else { out.addAttribute(.pageMark(name), value: true, range: r) }
        }
        return out
    }

    /// The format bar's ¶: the selected lines of writing take `style` (nil: plain paragraphs).
    /// Each run of selected lines becomes one block (a list stays one list, numbered from 1);
    /// lines after it that were in the same block become a block of their own.
    func styleSelectedLines(_ style: PageBlock.Style?) {
        let selection = textView.selectedRange()
        let all = paragraphs()
        let picked = all.indices.filter { i in
            all[i].info?.kind == .text && (NSIntersectionRange(all[i].enclosing, selection).length > 0
                || (selection.length == 0 && NSLocationInRange(selection.location, NSRange(location: all[i].enclosing.location, length: all[i].enclosing.length + 1))))
        }
        var runs: [Range<Int>] = []
        for i in picked {
            if let last = runs.last, last.upperBound == i { runs[runs.count - 1] = last.lowerBound..<(i + 1) } else { runs.append(i..<(i + 1)) }
        }
        // From the last: the earlier runs stay where they are.
        for run in runs.reversed() {
            let all = paragraphs()
            let out = reattributed(run, all, ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: style))
            var end = NSMaxRange(all[run.upperBound - 1].enclosing)
            if let old = all[run.upperBound - 1].info?.block {
                var j = run.upperBound
                while j < all.count, all[j].info?.block == old { j += 1 }
                if j > run.upperBound {
                    out.append(reattributed(run.upperBound..<j, all, ParagraphInfo(block: UUIDv7.generate(), kind: .text, style: all[run.upperBound].info?.style)))
                    end = NSMaxRange(all[j - 1].enclosing)
                }
            }
            let start = all[run.lowerBound].enclosing.location
            replace(NSRange(location: start, length: end - start), with: out, caret: nil)
        }
        let start = min(selection.location, storage.length)
        textView.setSelectedRange(NSRange(location: start, length: min(selection.length, storage.length - start)))
        formatBar.update()
    }

    /// The styles ¶ offers (the / menu's that apply to lines of writing), and Text to undo them.
    static let lineStyles: [(String, String, PageBlock.Style?)] = [
        (String(localized: "Text"), "text.alignleft", nil),
        (String(localized: "Heading"), "textformat.size.larger", .heading),
        (String(localized: "Subheading"), "textformat.size", .subheading),
        (String(localized: "Bulleted List"), "list.bullet", .bullet),
        (String(localized: "Numbered List"), "list.number", .number),
        (String(localized: "Quote"), "text.quote", .quote),
    ]

    /// The keys that mark the selected writing with ⌘ (the format bar's tips show these).
    static let markKeys: [String: PageMark.Name] = ["b": .bold, "i": .italic, "u": .underline]

    /// The bar over a selection of writing (¶, B, I, U).
    private(set) lazy var formatBar = PageFormatBar(editor: self)

    // MARK: - Dragging blocks

    /// The line where a dragged block would land.
    private lazy var dropLine: NSView = {
        let v = NSView()
        v.wantsLayer = true
        v.isHidden = true
        textView.addSubview(v)
        return v
    }()

    /// Pressing on a block (a link, file or divider; a subtask's box)
    /// and moving picks it up; letting go puts it there. A press that doesn't
    /// move is a click. False: not on a block (the text view handles it).
    func dragBlock(_ event: NSEvent, in view: PageTextView) -> Bool {
        guard view === textView, let hit = block(at: event, in: view), let blockID = hit.blockID else { return false }
        if hit.kind == .subtask, !DetailDesign.isOnSubtaskBox(x: Double(hit.x)) { return false }
        let start = event.locationInWindow
        var target: Int?
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            guard target != nil || hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4 else { continue }
            view.autoscroll(with: next)
            target = dropTarget(for: view.convert(next.locationInWindow, from: nil))
            showDropLine(at: target)
        }
        dropLine.isHidden = true
        guard let target else { return click(event, in: view) || true }
        moveBlock(blockID, before: target)
        return true
    }

    /// The paragraph a block dropped at `point` goes before (the paragraph count: at the end).
    func dropTarget(for point: NSPoint) -> Int {
        let all = paragraphs()
        let last = all.last?.enclosing.length == 0 ? all.count - 1 : all.count
        for (i, p) in all.enumerated() where i < last {
            let r = rect(of: p)
            if point.y < r.midY { return i }
        }
        return last
    }

    /// Where a paragraph is drawn, in the text view.
    func rect(of p: Paragraph) -> NSRect {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return .zero }
        let range = p.enclosing.length > 0 ? p.enclosing : NSRange(location: p.enclosing.location, length: 0)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var r = glyphs.length > 0 ? layout.boundingRect(forGlyphRange: glyphs, in: container) : layout.extraLineFragmentRect
        r.origin.x += textView.textContainerOrigin.x
        r.origin.y += textView.textContainerOrigin.y
        return r
    }

    func showDropLine(at target: Int?) {
        let all = paragraphs()
        guard let target, !all.isEmpty else { dropLine.isHidden = true; return }
        let y = target < all.count ? rect(of: all[target]).minY : rect(of: all[all.count - 1]).maxY
        dropLine.layer?.backgroundColor = palette.link.cgColor
        dropLine.layer?.cornerRadius = 1
        dropLine.frame = NSRect(x: PageEmbedDrawing.writingStart, y: y - 1, width: textView.bounds.width - PageEmbedDrawing.writingStart - 4, height: 2)
        dropLine.isHidden = false
    }

    /// Moves a block (its line) to before paragraph `target` (the paragraph
    /// count: the end). It keeps its id, so the page writes a move: someone
    /// else's words typed into it stay in it.
    func moveBlock(_ blockID: String, before target: Int, caret offset: Int? = nil) {
        let all = paragraphs()
        guard let from = all.firstIndex(where: { $0.blockID == blockID && $0.isBlock }) else { return }
        // The empty last line (nothing on it yet) stays last.
        let emptyLast = all.count > 1 && all[all.count - 1].enclosing.length == 0
        let target = min(target, emptyLast ? all.count - 1 : all.count)
        guard target != from, target != from + 1 else { return select(blockID) }
        var order = Array(all.indices)
        order.remove(at: from)
        order.insert(from, at: target > from ? target - 1 : target)
        let out = NSMutableAttributedString()
        for (n, i) in order.enumerated() {
            let p = all[i]
            out.append(storage.attributedSubstring(from: p.range))
            guard n < order.count - 1 else { continue }
            if p.enclosing.length > p.range.length {
                out.append(storage.attributedSubstring(from: NSRange(location: NSMaxRange(p.range), length: 1)))
            } else {
                let attrs = p.attachment != nil ? attachmentAttributes.merging([.pageBlock: p.blockID ?? ""]) { a, _ in a } : (p.info.map(attributes) ?? attachmentAttributes)
                out.append(NSAttributedString(string: "\n", attributes: attrs))
            }
        }
        replace(NSRange(location: 0, length: storage.length), with: out, caret: nil)
        if let offset, let p = paragraphs().first(where: { $0.blockID == blockID && $0.isBlock }) {
            textView.setSelectedRange(NSRange(location: p.range.location + min(offset, p.range.length), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        } else {
            select(blockID)
        }
    }

    /// ⌥⌘↑ and ⌥⌘↓: the subtask (or file, or link) at the caret goes up or down a line, the
    /// caret with it. False on writing, or with no block there, so the keys do what they did.
    func stepLine(up: Bool) -> Bool {
        let all = paragraphs()
        let at = selectedBlock.flatMap { id in all.firstIndex { $0.blockID == id && $0.isBlock } }
            ?? paragraph(at: textView.selectedRange().location, in: all)?.0
        guard let from = at, all[from].isBlock, let blockID = all[from].blockID else { return false }
        let blank = all.map { $0.attachment == nil && (storage.string as NSString).substring(with: $0.range).trimmingCharacters(in: .whitespaces).isEmpty }
        // A subtask's line is never blank, even before its title: it shows its box.
        let shown = zip(all, blank).map { $0.isBlock ? false : $1 }
        guard let target = PageText.lineStep(from: from, up: up, blank: shown) else { return true }
        let offset = all[from].attachment == nil ? textView.selectedRange().location - all[from].range.location : nil
        moveBlock(blockID, before: target, caret: offset.map { max(0, $0) })
        return true
    }

    /// Moves the block titled `title` to before the line titled `before` (empty: to the end). For the snapshot automation.
    func moveBlock(titled title: String, before: String) {
        guard let id = blockID(titled: title) else { return }
        let all = paragraphs()
        let target = before.isEmpty ? all.count : (all.firstIndex { self.title(of: $0) == before } ?? all.count)
        moveBlock(id, before: target)
    }

    // MARK: - Clicks and menus

    /// The block under a point in the page: an attachment, or a subtask's line.
    func block(at event: NSEvent, in view: PageTextView) -> (blockID: String?, key: String?, kind: PageBlock.Kind, x: CGFloat, rect: NSRect)? {
        block(at: view.convert(event.locationInWindow, from: nil), in: view)
    }

    /// The same for a point in the text view's coordinates.
    func block(at point: NSPoint, in view: PageTextView) -> (blockID: String?, key: String?, kind: PageBlock.Kind, x: CGFloat, rect: NSRect)? {
        guard let layout = view.layoutManager, let container = view.textContainer, let s = view.textStorage, s.length > 0 else { return nil }
        let origin = view.textContainerOrigin
        let hit = layout.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: container)
        var index = layout.characterIndexForGlyph(at: hit)
        guard index < s.length else { return nil }
        // Two tiles share a row: the point may be on the other one of the pair (TextKit can
        // answer either for a point at their height).
        if let slot = tileSlot(s, at: index), slot.columns == 2 {
            let string = s.string as NSString
            let paragraph = string.paragraphRange(for: NSRange(location: index, length: 0))
            let other = slot.column == 0 ? paragraph.upperBound : string.paragraphRange(for: NSRange(location: max(0, paragraph.location - 1), length: 0)).location
            if other < s.length, other != index {
                let otherGlyph = layout.glyphIndexForCharacter(at: other)
                let otherRect = layout.boundingRect(forGlyphRange: NSRange(location: otherGlyph, length: 1), in: container).offsetBy(dx: origin.x, dy: origin.y)
                if otherRect.contains(point) { index = other }
            }
        }
        let glyph = layout.glyphIndexForCharacter(at: index)
        let lineRect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        guard point.y >= lineRect.minY, point.y <= lineRect.maxY else { return nil }
        if let a = s.attribute(.attachment, at: index, effectiveRange: nil) as? PageAttachment {
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).offsetBy(dx: origin.x, dy: origin.y)
            guard rect.contains(point) else { return nil }
            return (a.blockID, a.key, a.kind, point.x - rect.minX, rect)
        }
        let attrs = s.attributes(at: index, effectiveRange: nil)
        if let info = info(attrs), info.kind == .subtask, let ref = info.ref {
            return (info.block, "subtask:\(ref.lowercased())", .subtask, point.x - lineRect.minX, lineRect)
        }
        return nil
    }

    /// The attached thing (a file or link) under the pointer: it shows its remove (×).
    var hoveredBlock: String? {
        didSet { if hoveredBlock != oldValue { textView.needsDisplay = true } }
    }

    /// Which attached thing the pointer is over (only on the page's own blocks).
    func hover(_ event: NSEvent?, in view: PageTextView) {
        guard let event, view === textView, let hit = block(at: event, in: view), [.file, .link].contains(hit.kind) else { hoveredBlock = nil; return }
        hoveredBlock = hit.blockID
    }

    /// Whether the pointer is on a subtask's box (where a click ticks it): the arrow there, not the text cursor.
    func isOnSubtaskBox(_ event: NSEvent, in view: PageTextView) -> Bool {
        guard let hit = block(at: event, in: view), hit.kind == .subtask else { return false }
        return DetailDesign.isOnSubtaskBox(x: Double(hit.x))
    }

    /// Whether it's on a subtask, past its box.
    func isOnSubtaskWords(_ event: NSEvent, in view: PageTextView) -> Bool {
        guard let hit = block(at: event, in: view), hit.kind == .subtask else { return false }
        return !DetailDesign.isOnSubtaskBox(x: Double(hit.x))
    }

    /// The × of an attached thing, 24 round: in the top-right corner, 8 in from the top and the right.
    /// A one-line row is too short for that, so there it's in the middle of the row's height.
    static func removeRect(in row: NSRect) -> NSRect {
        let inset: CGFloat = 8, side: CGFloat = 24
        return NSRect(x: row.maxX - inset - side, y: row.minY + min(inset, max(0, (row.height - side) / 2)), width: side, height: side)
    }

    /// A press on the × of the attached thing under the pointer removes it (as Delete does).
    func removeIfOnX(_ event: NSEvent, in view: PageTextView) -> Bool {
        guard let id = hoveredBlock, view === textView, let hit = block(at: event, in: view), hit.blockID == id, [.file, .link].contains(hit.kind),
              Self.removeRect(in: hit.rect).insetBy(dx: -2, dy: -2).contains(view.convert(event.locationInWindow, from: nil)) else { return false }
        hoveredBlock = nil
        deleteBlock(id)
        return true
    }

    /// A click on a block: a subtask's box ticks it; a link's title opens it;
    /// a file's title shows it in Quick Look; elsewhere on an attachment selects it.
    func click(_ event: NSEvent, in view: PageTextView) -> Bool {
        guard let hit = block(at: event, in: view), let key = hit.key ?? (hit.kind == .divider ? "divider" : nil) else { return false }
        if hit.kind == .subtask {
            if DetailDesign.isOnSubtaskBox(x: Double(hit.x)) { toggle(key); return true }
            return false  // the title is typed in
        }
        let look = hit.kind == .divider ? PageDraft.dividerLook : look(key: key)
        if let look {
            let point = view.convert(event.locationInWindow, from: nil)
            let playable = look.video && key != playingVideo && picture(key) != nil
            switch Self.clickAction(look, at: point, x: hit.x, rect: hit.rect, playable: playable, palette: palette) {
            case .play: playVideo(key); return true
            case .open: open(key); return true
            case .quickLook: quickLook(key); return true
            case .select: break
            }
        }
        guard view === textView else { return true }
        window?.makeFirstResponder(textView)
        select(hit.blockID)
        return true
    }

    enum ClickAction: Equatable { case play, open, quickLook, select }

    /// What a click on an attached thing does. A video's picture plays it (`playable`); a link
    /// tile's whole picture opens it, with a preview or without (the globe and its address); a
    /// link's or file's name opens it or shows it in Quick Look; anywhere else selects it.
    /// `x` is across from the block's left (`rect`), `point` in the same coordinates as `rect`.
    static func clickAction(_ look: EmbedLook, at point: NSPoint, x: CGFloat, rect: NSRect, playable: Bool, palette: Palette) -> ClickAction {
        // First: the name's test only looks across, so the middle of a picture would count as the name.
        if look.tile, isOnPicture(point, tile: rect) {
            if look.kind == .file, playable { return .play }
            if look.kind == .link { return .open }
        }
        let onTitle = x < PageEmbedDrawing.textStart + PageEmbedDrawing.titleWidth(look, palette: palette, width: rect.width) + 4
        if look.kind == .link, onTitle { return .open }
        if look.kind == .file, onTitle { return .quickLook }
        return .select
    }

    func menu(for event: NSEvent, in view: PageTextView) -> NSMenu? {
        guard let hit = block(at: event, in: view) else { return nil }
        if view === textView, hit.kind != .subtask { window?.makeFirstResponder(textView); select(hit.blockID) }
        return menu(blockID: view === textView ? hit.blockID : nil, key: hit.key, kind: hit.kind)
    }

    /// A block's actions: subtask Complete or Reopen, Rename, Make a To-Do;
    /// file Open, Quick Look, Download; link Open, Copy Address, Edit Address, Rename; and Delete.
    func menu(blockID: String?, key: String?, kind: PageBlock.Kind) -> NSMenu {
        let menu = NSMenu()
        let target = MenuTarget(blockID: blockID, key: key, kind: kind)
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = target
        }
        switch kind {
        case .subtask:
            let done = key.flatMap { k in children.subtasks.first { "subtask:\($0.id.lowercased())" == k } }?.completed ?? false
            add(done ? String(localized: "Reopen") : String(localized: "Complete"), #selector(toggleItem(_:)))
            add(String(localized: "Rename…"), #selector(renameItem(_:)))
            add(String(localized: "Make a To-Do"), #selector(promoteItem(_:)))
        case .link:
            add(String(localized: "Open"), #selector(openItem(_:)))
            add(String(localized: "Copy Address"), #selector(copyItem(_:)))
            add(String(localized: "Edit Address…"), #selector(editAddressItem(_:)))
            add(String(localized: "Rename…"), #selector(renameItem(_:)))
        case .file:
            add(String(localized: "Open"), #selector(openItem(_:)))
            add(String(localized: "Quick Look"), #selector(quickLookItem(_:)))
            add(String(localized: "Download"), #selector(downloadItem(_:)))
        case .note, .divider, .text:
            break
        }
        add(String(localized: "Write Above"), #selector(writeAboveItem(_:)))
        if blockID == nil, key != nil { add(String(localized: "Place on the Page"), #selector(placeItem(_:))) }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        add(String(localized: "Delete"), #selector(deleteItem(_:)))
        return menu
    }

    final class MenuTarget: NSObject {
        let blockID: String?
        let key: String?
        let kind: PageBlock.Kind
        init(blockID: String?, key: String?, kind: PageBlock.Kind) { self.blockID = blockID; self.key = key; self.kind = kind }
    }

    func target(_ sender: NSMenuItem) -> MenuTarget? { sender.representedObject as? MenuTarget }

    @objc func toggleItem(_ sender: NSMenuItem) { if let k = target(sender)?.key { toggle(k) } }
    @objc func renameItem(_ sender: NSMenuItem) { if let k = target(sender)?.key { rename(k) } }
    @objc func editAddressItem(_ sender: NSMenuItem) {
        guard let k = target(sender)?.key, let link = children.links.first(where: { "link:\($0.id.lowercased())" == k }),
              let url = Prompt.text(String(localized: "Edit Address"), message: "", initial: link.url), url != link.url else { return }
        let id = link.id
        model.perform { engine in
            try await engine.editLinkAddress(id, url: url)
            await engine.describeFromPage(id)
        }
    }
    @objc func openItem(_ sender: NSMenuItem) {
        guard let t = target(sender), let key = t.key else { return }
        if t.kind == .file {
            guard let file = children.files.first(where: { "file:\($0.id.lowercased())" == key }) else { return }
            let engine = model.engine
            Task { @MainActor in if let url = try? await FileCache.shared.file(file, engine: engine) { NSWorkspace.shared.open(url) } }
        } else {
            open(key)
        }
    }
    @objc func downloadItem(_ sender: NSMenuItem) {
        guard let key = target(sender)?.key, let file = children.files.first(where: { "file:\($0.id.lowercased())" == key }) else { return }
        Downloads.save([file], model: model)
    }
    @objc func quickLookItem(_ sender: NSMenuItem) { if let k = target(sender)?.key { quickLook(k) } }
    @objc func copyItem(_ sender: NSMenuItem) {
        guard let k = target(sender)?.key, let link = children.links.first(where: { "link:\($0.id.lowercased())" == k }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url, forType: .string)
    }
    @objc func promoteItem(_ sender: NSMenuItem) {
        guard let k = target(sender)?.key else { return }
        let id = rowID(k)
        model.perform { _ = try await $0.promoteSubtask(id) }
    }
    /// A leftover placed at the end of the page (its block is written).
    @objc func placeItem(_ sender: NSMenuItem) {
        guard let k = target(sender)?.key, let child = children.ordered.first(where: { $0.key == k }) else { return }
        if case .subtask(let row) = child {
            let info = ParagraphInfo.subtask(ref: row.id)
            let out = NSMutableAttributedString()
            if storage.length > 0 { out.append(NSAttributedString(string: "\n", attributes: paragraphs().last?.info.map(attributes) ?? attachmentAttributes)) }
            out.append(NSAttributedString(string: row.title, attributes: attributes(info)))
            replace(NSRange(location: storage.length, length: 0), with: out, caret: nil)
        } else {
            insertAttachment(PageAttachment(blockID: UUIDv7.generate(), kind: child.kind, ref: child.id), at: storage.length)
        }
    }
    @objc func deleteItem(_ sender: NSMenuItem) {
        guard let t = target(sender) else { return }
        if let id = t.blockID { deleteBlock(id) } else if let key = t.key { deleteRow(key); drawLeftovers(); fit() }
    }

    func checkFrame(_ key: String?) -> ActionMotion {
        guard let key, !Motion.reduced else { return .settled }
        return ActionMotion(since: model.actionStarts.start(.check(key.lowercased())))
    }

    private func tickSubtask(_ key: String) {
        Sounds.play(.complete)
        let action = ActionMotion.Action.check(key.lowercased())
        model.feedback([action])
        Motion.playback(from: model.actionStarts.start(action)) { [weak self] _ in
            self?.textView.needsDisplay = true
            self?.leftovers.needsDisplay = true
        }
    }

    func toggle(_ key: String) {
        guard let subtask = children.subtasks.first(where: { "subtask:\($0.id.lowercased())" == key }) else {
            // Made here, not saved yet: its box flips on the line.
            if case .subtask(let title, let done)? = drafts[key] {
                if !done { tickSubtask(key) }
                drafts[key] = .subtask(title: title, completed: !done)
                textView.needsDisplay = true
            }
            return
        }
        let (id, value) = (subtask.id, !subtask.completed)
        if value { tickSubtask(key) }
        model.perform { try await $0.setSubtask(id, completed: value) }
    }

    func rename(_ key: String) {
        if let subtask = children.subtasks.first(where: { "subtask:\($0.id.lowercased())" == key }) {
            guard let title = Prompt.text(String(localized: "Rename Subtask"), message: "", initial: subtask.title),
                  !title.trimmingCharacters(in: .whitespaces).isEmpty, title != subtask.title else { return }
            let id = subtask.id
            model.perform { try await $0.renameSubtask(id, title: title) }
        } else if let link = children.links.first(where: { "link:\($0.id.lowercased())" == key }) {
            guard let title = Prompt.text(String(localized: "Rename Link"), message: "", initial: link.title ?? ""),
                  !title.trimmingCharacters(in: .whitespaces).isEmpty, title != link.title else { return }
            let id = link.id
            model.perform { try await $0.renameLink(id, title: title) }
        }
    }

    func open(_ key: String) {
        guard let link = children.links.first(where: { "link:\($0.id.lowercased())" == key }) else { return }
        WrittenLink.open(link.url)
    }

    func quickLook(_ key: String) {
        guard let file = children.files.first(where: { "file:\($0.id.lowercased())" == key }) else { return }
        QuickLooker.shared.show([file], model: model)
    }

    // MARK: - Paste and drop

    /// Paste: a lone address becomes a link block; lines of Markdown with more than plain writing
    /// in them become blocks (PageKeys); other text goes in as plain text.
    func paste(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lone = !trimmed.contains(where: \.isWhitespace) && PageText.linkLine(trimmed) != nil
        if lone || text.contains(where: \.isNewline) {
            let selection = textView.selectedRange()
            if selection.length > 0 { replace(selection, with: NSAttributedString(), caret: selection.location) }
            if press(.paste(lone ? trimmed : text)) { return }
        }
        textView.insertText(text.replacingOccurrences(of: "\u{FFFC}", with: ""), replacementRange: textView.selectedRange())
    }

    // MARK: - By title (the snapshot automation)

    /// The title a paragraph's block shows (an attachment's look, a subtask's title, a line).
    func title(of p: Paragraph) -> String {
        if let a = p.attachment { return look(a)?.title ?? "" }
        return (storage.string as NSString).substring(with: p.range)
    }

    /// A block on the page by what it shows.
    func blockID(titled title: String) -> String? {
        paragraphs().first { $0.isBlock && self.title(of: $0) == title }?.blockID
    }

    /// A point on a block's title (in the text view), by its title: where a click opens it.
    func titlePoint(of title: String) -> NSPoint? {
        guard let p = paragraphs().first(where: { $0.isBlock && self.title(of: $0) == title }) else { return leftoverTitlePoint(of: title) }
        let r = rect(of: p)
        return NSPoint(x: r.minX + PageEmbedDrawing.textStart + 8, y: r.midY)
    }

    /// The middle of a tile's picture on the page, by its title.
    func picturePoint(of title: String) -> NSPoint? {
        guard let p = paragraphs().first(where: { $0.isBlock && self.title(of: $0) == title }), let key = p.attachment?.key,
              let (view, box) = tileBox(key), view === textView else { return nil }
        return NSPoint(x: box.midX, y: box.midY)
    }

    /// The title of the attached thing the pointer is over ("" for none).
    var hoveredTitle: String {
        hoveredBlock.flatMap { id in paragraphs().first { $0.blockID == id } }.map(title(of:)) ?? ""
    }

    /// The same for a subtask drawn after the page (added elsewhere), in the page's text view's coordinates.
    private func leftoverTitlePoint(of title: String) -> NSPoint? {
        guard !leftovers.isHidden, let layout = leftovers.layoutManager, let container = leftovers.textContainer,
              let p = paragraphs(leftoverStorage).first(where: { $0.info?.kind == .subtask && (leftoverStorage.string as NSString).substring(with: $0.range) == title }) else { return nil }
        let r = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: p.range, actualCharacterRange: nil), in: container)
        let o = leftovers.textContainerOrigin
        return textView.convert(NSPoint(x: o.x + r.minX + 8, y: o.y + r.midY), from: leftovers)
    }

    /// The middle of a subtask's box on the page (the marks' column, its line's middle), by its title.
    func subtaskBoxPoint(of title: String) -> NSPoint? {
        guard let p = paragraphs().first(where: { $0.isBlock && $0.info?.kind == .subtask && self.title(of: $0) == title }),
              let layout = textView.layoutManager, p.range.length > 0 else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: p.range.location)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = textView.textContainerOrigin
        return NSPoint(x: origin.x + line.minX + PageEmbedDrawing.markCentre, y: origin.y + line.midY)
    }

    /// The row ("kind:id") on the page or after it, by its title.
    func childKey(titled title: String) -> String? {
        if let p = paragraphs().first(where: { $0.isBlock && self.title(of: $0) == title }) {
            if let key = p.attachment?.key { return key }
            if let ref = p.info?.ref { return "subtask:\(ref.lowercased())" }
        }
        return shownLeftovers.first { look(key: $0)?.title == title }
    }

    /// The cursor at the start of the line after a block (or of a line of writing) by its title.
    func placeCaret(atStartOfLineAfter title: String) {
        let all = paragraphs()
        if let i = all.firstIndex(where: { $0.isBlock && self.title(of: $0) == title }), i + 1 < all.count {
            textView.setSelectedRange(NSRange(location: all[i + 1].range.location, length: 0))
        } else if let p = all.first(where: { !$0.isBlock && self.title(of: $0) == title }) {
            textView.setSelectedRange(NSRange(location: p.range.location, length: 0))
        }
    }

    /// The cursor at the end of a line of writing or a subtask's title, by its words.
    func placeCaret(atEndOf title: String) {
        if let p = paragraphs().first(where: { $0.attachment == nil && self.title(of: $0) == title }) {
            textView.setSelectedRange(NSRange(location: NSMaxRange(p.range), length: 0))
        }
    }

    /// A block's right-click menu, by its title (on the page or after it).
    func menu(titled title: String) -> NSMenu? {
        if let p = paragraphs().first(where: { $0.isBlock && self.title(of: $0) == title }) {
            let kind = p.attachment?.kind ?? .subtask
            let key = p.attachment?.key ?? p.info?.ref.map { "subtask:\($0.lowercased())" }
            return menu(blockID: p.blockID, key: key, kind: kind)
        }
        guard let key = shownLeftovers.first(where: { look(key: $0)?.title == title }), let kind = look(key: key)?.kind else { return nil }
        return menu(blockID: nil, key: key, kind: kind)
    }

    // MARK: - What it shows (the report, the view dump)

    /// One line per thing drawn, in order: "text:…" (a line of writing),
    /// "heading:…", "bullet:…" (and the other styles), "subtask:[ ] …",
    /// "link:…", "file:…", "divider".
    func lines(of view: PageTextView) -> [String] {
        let s = view === textView ? storage : view === leftovers ? leftoverStorage : endStorage
        var out: [String] = []
        for p in paragraphs(s) {
            if let a = p.attachment {
                if let look = look(a) { out.append(look.summary) }
                continue
            }
            let line = (s.string as NSString).substring(with: p.range)
            if p.info?.kind == .subtask {
                let done = isDone(ref: p.info?.ref, draft: nil)
                out.append("subtask:" + (done ? "[x] " : "[ ] ") + line)
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append((p.info?.style?.rawValue ?? "text") + ":" + line)
            }
        }
        return out
    }
}

/// The page's text views: clicks and menus on blocks, plain-text paste (a lone
/// address becomes a link), and files dropped where they land.
final class PageTextView: NSTextView, DumpDescribed {
    /// `rowOut` either side: the page (and its views) reach that far past the content (rows draw
    /// there), the writing's container starts at the content's edge.
    static let inset = NSSize(width: PageEmbedDrawing.rowOut, height: 4)

    /// TextKit 1 puts no paragraph spacing before the text's first line, so a subtask's row on the
    /// first line (its box `rowPad` above its words) would be cut off at the view's top: the text
    /// moves down by that much, and the row's box starts where the inset ends, as a first line of
    /// writing does. The empty page waiting for a subtask's title too.
    var topExtra: CGFloat {
        guard let storage = textStorage else { return 0 }
        let first = storage.length > 0 ? storage.attribute(.pageKind, at: 0, effectiveRange: nil) as? String
            : (isEnd || isLeftovers ? nil : editor?.lastLineInfo?.kind.rawValue)
        return first == PageBlock.Kind.subtask.rawValue ? PageLayoutManager.rowPad : 0
    }

    override var textContainerOrigin: NSPoint {
        var origin = super.textContainerOrigin
        origin.y += topExtra
        return origin
    }

    /// The rows behind subtasks are drawn here, before TextKit draws the selection and the text.
    /// Not in the layout manager's drawBackground(forGlyphRange:): the text view clips that to
    /// the text container, so rows (which reach `rowOut` past it, and `rowPad` above its first
    /// line) would be cut off at its left and top; and with no text there are no glyphs, so it isn't
    /// called at all: a subtask waiting for its title on an empty page (/ ▸ Subtask, "[] ",
    /// + ▸ Subtask) would draw nothing until its first letter.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layout = layoutManager as? PageLayoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        layout.drawRows(glyphs, origin)
    }
    weak var editor: PageEditor?
    var isLeftovers = false
    var isEnd = false

    /// ⌥⌘↑ and ⌥⌘↓ move the subtask at the caret (PageEditor.stepLine).
    override func keyDown(with event: NSEvent) {
        let arrow = event.charactersIgnoringModifiers.flatMap(\.unicodeScalars.first).map { Int($0.value) }
        if !isEnd, !isLeftovers, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == [.command, .option],
           arrow == NSUpArrowFunctionKey || arrow == NSDownArrowFunctionKey,
           editor?.stepLine(up: arrow == NSUpArrowFunctionKey) == true {
            return
        }
        super.keyDown(with: event)
    }

    var dumpDescription: String {
        let lines = editor?.lines(of: self) ?? []
        return (isLeftovers ? "page leftovers " : isEnd ? "page end " : "page ") + lines.map { "\"" + $0.replacingOccurrences(of: "\n", with: "\\n") + "\"" }.joined(separator: " ")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["hover"] != nil }.forEach(removeTrackingArea)
        if !isEnd, !isLeftovers {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["hover": true]))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        editor?.hover(event, in: self)
        // A subtask's box is clicked, not typed in: the hand there. Off it again, the text
        // cursor the text view showed before (it doesn't pick it again as the pointer moves).
        // Not super.cursorUpdate: it reads the event's tracking area, which a move hasn't got.
        if editor?.isOnSubtaskBox(event, in: self) == true {
            NSCursor.pointingHand.set()
            showsHand = true
        } else if showsHand {
            showsHand = false
            NSCursor.iBeam.set()
        }
    }
    /// The hand shows over a subtask's box (mouseMoved).
    private var showsHand = false

    /// As the pointer comes in: the hand over a subtask's box, elsewhere the text view's own cursor.
    override func cursorUpdate(with event: NSEvent) {
        if editor?.isOnSubtaskBox(event, in: self) == true { NSCursor.pointingHand.set() }
        else if isLeftovers, editor?.isOnLeftoverTitle(event) == true { NSCursor.iBeam.set() }
        else { super.cursorUpdate(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        editor?.hover(nil, in: self)
    }

    /// After the page, a click types in a subtask's title even when the window wasn't key (as on the page).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isLeftovers || super.acceptsFirstMouse(for: event) }
    override func mouseDown(with event: NSEvent) {
        // The × of an attached thing removes it (before a press on it could pick it up).
        if let editor, !isEnd, !isLeftovers, editor.removeIfOnX(event, in: self) { return }
        if let editor, !isEnd, !isLeftovers, editor.dragBlock(event, in: self) { return }
        if let editor, !isEnd, editor.click(event, in: self) { return }
        if let editor, isLeftovers { if !editor.editLeftover(event) { editor.focusEnd() }; return }
        super.mouseDown(with: event)
    }

    // A text view controls the Quick Look panel with its own selection (none here: "No items
    // selected"). While the panel shows a file from the page, the text view keeps it.
    // (The panel asks on the main thread.)
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { QuickLooker.shared.owns(panel) } || super.acceptsPreviewPanelControl(panel)
    }
    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if MainActor.assumeIsolated({ QuickLooker.shared.owns(panel) }) { panel.reloadData() } else { super.beginPreviewPanelControl(panel) }
    }
    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if !MainActor.assumeIsolated({ QuickLooker.shared.owns(panel) }) { super.endPreviewPanelControl(panel) }
    }

    /// ⌘B, ⌘I, ⌘U: bold, italic, underline over the selected writing.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor, !isLeftovers, !isEnd, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let name = PageEditor.markKeys[event.charactersIgnoringModifiers?.lowercased() ?? ""] {
            editor.toggleMark(name)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.editor?.formatBar.update(); self?.editor?.focusChanged() } }
        return ok
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, !isLeftovers { DispatchQueue.main.async { [weak self] in self?.editor?.focusChanged() } }
        return ok
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if isEnd { return super.menu(for: event) }
        guard let own = editor?.menu(for: event, in: self) else { return isLeftovers ? nil : super.menu(for: event) }
        // A subtask's words are writing too: spelling, Cut, Copy and Paste, and what the subtask can do.
        guard !isLeftovers, editor?.isOnSubtaskWords(event, in: self) == true, let menu = super.menu(for: event) else { return own }
        return Self.adding(own, to: menu)
    }

    /// The text's menu with `own`'s items in a group of their own after Paste (at the end without one).
    static func adding(_ own: NSMenu, to menu: NSMenu) -> NSMenu {
        let paste = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }
        var at = paste.flatMap { from in menu.items[from...].firstIndex(where: \.isSeparatorItem) } ?? menu.numberOfItems
        menu.insertItem(.separator(), at: at)
        for item in own.items {
            own.removeItem(item)
            at += 1
            menu.insertItem(item, at: at)
        }
        return menu
    }

    /// Check Spelling While Typing, from the right-click menu: kept for every page (on until it's turned off).
    static let spellingKey = "page_check_spelling"
    static var checksSpelling: Bool { UserDefaults.standard.object(forKey: spellingKey) as? Bool ?? true }
    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        UserDefaults.standard.set(isContinuousSpellCheckingEnabled, forKey: Self.spellingKey)
    }

    override func paste(_ sender: Any?) {
        guard !isLeftovers, !isEnd, let editor else { return super.paste(sender) }
        // Files and pictures go in at the cursor, like a drop; only text is typed.
        switch PageDrop.paste(NSPasteboard.general) {
        case .files(let urls): editor.embedFiles(urls)
        case .picture(let data, let name): if let url = PageDrop.keep(data, name: name) { editor.embedFiles([url]) }
        case .text(let text): editor.paste(text)
        case .nothing: super.paste(sender)
        }
    }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    /// Blocks aren't dragged around as text (a plain-text drag would lose them).
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool { false }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { isLeftovers || isEnd ? [] : PageDrop.types + [.string] }

    // Files, promised files and addresses go on the page as blocks (PageDrop); text is typed in.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = PageDrop.operation(sender.draggingPasteboard)
        return operation.isEmpty ? super.draggingUpdated(sender) : operation
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let editor, !PageDrop.read(sender.draggingPasteboard).isEmpty else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        return PageDrop.perform(sender.draggingPasteboard, on: editor, at: index)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        // Blocks are as wide as the page: lay them out again.
        if widthChanged, let storage = textStorage {
            layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
            DispatchQueue.main.async { [weak self] in self?.editor?.fit() }
        }
    }
}

/// A view that describes itself in the state oracle's view dump.
protocol DumpDescribed {
    var dumpDescription: String { get }
}

/// A label that takes no clicks: they go to what's under it (the page's hint).
final class ClickThroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
