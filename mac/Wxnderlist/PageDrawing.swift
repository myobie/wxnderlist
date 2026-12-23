import AppKit
import WxCore

// How the detail page draws its blocks: the attachment cells (files, links,
// notes, dividers, and every child after the writing), and the layout
// manager that draws subtask rows, list markers and quote bars behind the
// text. See PageEditor.

extension NSAttributedString.Key {
    /// The block a paragraph belongs to (its id).
    static let pageBlock = NSAttributedString.Key("wxPageBlock")
    /// "text" or "subtask" (a subtask's title is a paragraph of its own).
    static let pageKind = NSAttributedString.Key("wxPageKind")
    /// A text block's style (heading, subheading, bullet, number, quote).
    static let pageStyle = NSAttributedString.Key("wxPageStyle")
    /// A subtask paragraph's row id.
    static let pageRef = NSAttributedString.Key("wxPageRef")
    /// A subtask paragraph made here and not saved yet: whether it's done.
    static let pageDone = NSAttributedString.Key("wxPageDone")
    /// Marks: bold, italic, code, underline (Bool).
    static let pageBold = NSAttributedString.Key("wxPageBold")
    static let pageItalic = NSAttributedString.Key("wxPageItalic")
    static let pageCode = NSAttributedString.Key("wxPageCode")
    static let pageUnderline = NSAttributedString.Key("wxPageUnderline")

    static func pageMark(_ name: PageMark.Name) -> NSAttributedString.Key {
        switch name {
        case .bold: .pageBold
        case .italic: .pageItalic
        case .code: .pageCode
        case .underline: .pageUnderline
        }
    }
}

/// What a block shows, worked out from its row (or a row made a moment ago).
struct EmbedLook: Equatable {
    var kind: PageBlock.Kind
    var title: String
    var detail: String?
    var completed: Bool
    var symbol: String
    /// Drawn as a tile, as on the iPhone: a file, or a web page (its picture across the page, its name under it).
    var tile = false
    /// A video file: its tile shows a frame from it, a play button and its length, and plays in place.
    var video = false

    /// How it reads in the report and the view dump.
    var summary: String {
        switch kind {
        case .subtask: "subtask:" + (completed ? "[x] " : "[ ] ") + title
        case .link: "link:" + title
        case .file: "file:" + title
        case .note: "note:" + title
        case .divider: "divider"
        case .text: "text:" + title
        }
    }
}

/// Enough of a row to draw it, and to make it again (undo after a delete).
enum PageDraft: Equatable {
    case subtask(title: String, completed: Bool)
    case link(url: String, title: String?)
    case file(FileRecord?, name: String)

    init(_ child: PageChild) {
        switch child {
        case .subtask(let r): self = .subtask(title: r.title, completed: r.completed)
        case .link(let r): self = .link(url: r.url, title: r.title)
        case .file(let r): self = .file(r, name: r.name)
        }
    }

    var kind: PageBlock.Kind {
        switch self {
        case .subtask: .subtask
        case .link: .link
        case .file: .file
        }
    }

    var look: EmbedLook {
        switch self {
        case .subtask(let title, let completed):
            return EmbedLook(kind: .subtask, title: title, detail: nil, completed: completed, symbol: "checklist")
        case .link(let url, let title):
            let link = LinkRecord(id: "", revision: 0, taskID: "", listID: "", url: url, title: title, description: nil, imageURL: nil,
                                  siteName: nil, snapshotFileID: nil, position: "", createdByID: nil)
            return EmbedLook(kind: .link, title: link.label, detail: title == nil ? nil : LinkRecord.shortAddress(url), completed: false, symbol: link.symbol, tile: link.isWeb)
        case .file(let file, let name):
            let size = file.map { ByteCountFormatter.string(fromByteCount: Int64($0.byteSize), countStyle: .file) }
            let state = file?.state == "ready" ? nil : String(localized: "uploading")
            let video = file.map { Videos.isVideo($0) } ?? Videos.isVideo(contentType: "", name: name)
            return EmbedLook(kind: .file, title: name, detail: [size, state].compactMap { $0 }.joined(separator: " · "), completed: false,
                             symbol: video ? "play.rectangle" : "doc.text", tile: true, video: video)
        }
    }

    static let dividerLook = EmbedLook(kind: .divider, title: "", detail: nil, completed: false, symbol: "")
}

/// A block in the editor that isn't writing: one character, drawn as a row
/// (a file, link, divider; in the list after the writing, subtasks too).
nonisolated final class PageAttachment: NSTextAttachment {
    /// The page block it draws (nil: a child no block places yet).
    nonisolated(unsafe) var blockID: String?
    nonisolated(unsafe) var kind: PageBlock.Kind
    /// The row's id (nil for a divider).
    nonisolated(unsafe) var ref: String?

    init(blockID: String?, kind: PageBlock.Kind, ref: String?) {
        self.blockID = blockID
        self.kind = kind
        self.ref = ref
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// "kind:id" of the row it draws.
    var key: String? { ref.map { "\(kind.rawValue):\($0.lowercased())" } }
}

/// Draws a block across the page's width.
final class PageEmbedCell: NSTextAttachmentCell {
    weak var editor: PageEditor?

    var look: EmbedLook? { (attachment as? PageAttachment).flatMap { editor?.look($0) } }

    // Layout calls these on the main thread (the text views live there).
    nonisolated override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let available = textContainer.size.width - textContainer.lineFragmentPadding * 2
        nonisolated(unsafe) let container = textContainer
        return MainActor.assumeIsolated {
            guard let editor, let look else { return NSRect(x: 0, y: 0, width: 1, height: 1) }
            // Tiles next to each other go two to a row, as on the iPhone (AttachmentGrid).
            let paired = look.tile && editor.tileSlot(container.layoutManager?.textStorage, at: charIndex)?.columns == 2
            let width = paired ? PageEmbedDrawing.pairedWidth(available) : max(60, available)
            return NSRect(x: 0, y: -4, width: width, height: PageEmbedDrawing.height(look, width: width, palette: editor.palette, paired: paired))
        }
    }

    nonisolated override func cellSize() -> NSSize { NSSize(width: 60, height: 38) }
    nonisolated override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -4) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView, characterIndex: NSNotFound)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {
        guard let editor, let look else { return }
        let id = (attachment as? PageAttachment)?.blockID
        let selected = id != nil && editor.selectedBlock == id && (controlView as? NSTextView) === editor.textView
        let key = (attachment as? PageAttachment)?.key
        // TextKit clips what it draws to the text container: a subtask's row reaches `rowOut` past
        // it, into the text view's inset, so the clip is the view's own for it.
        let widen = look.kind == .subtask && !look.tile
        if widen, let view = controlView {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: view.bounds).setClip()
        }
        defer { if widen, controlView != nil { NSGraphicsContext.restoreGraphicsState() } }
        let picture = look.tile ? key.flatMap { editor.picture($0) } : nil
        // A video's play button and length, over its picture (not while it plays there).
        let badge = look.video && picture != nil && key != editor.playingVideo
        PageEmbedDrawing.draw(look, in: cellFrame, selected: selected, palette: editor.palette,
                              motion: editor.checkFrame(key), picture: picture,
                              video: badge ? .some(key.flatMap { editor.videoLength($0) }) : nil)
        if id != nil, editor.hoveredBlock == id, (controlView as? NSTextView) === editor.textView {
            PageEmbedDrawing.drawRemove(in: PageEditor.removeRect(in: cellFrame.insetBy(dx: 0, dy: 1)), palette: editor.palette)
        }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) {
        draw(withFrame: cellFrame, in: controlView, characterIndex: charIndex)
    }
}

/// How blocks look on the page (in the text container: x 0 is the content's
/// left edge, and every block starts there, as the related rows, the bubble and the controls do):
/// a subtask's 18 box 7 into its row (its centre on the detail's checkbox's), its title 38 in
/// (the title's words); writing 7 in (the paragraphs' padding, the boxes' left edge).
enum PageEmbedDrawing {
    /// How far a subtask's row reaches past the writing's container on each side: 3, as the
    /// web's `ul.wx-checks { margin: 6px -3px }`. Its 18 box stays on the marks' column (centre 16)
    /// and is then 10 from the row's left edge, as from its top and bottom.
    static let rowOut: CGFloat = 3
    /// Where a row's title starts: 38, where the detail's title starts.
    static let textStart: CGFloat = DetailDesign.textInset
    /// Where writing starts: 7 in (the design's paragraph padding), the boxes' left edge.
    static let writingStart: CGFloat = DetailDesign.paragraphInset
    /// The centre of a row's mark (a subtask's 18 box at 7 in its row; a file's or link's icon): 16, the checkbox's.
    static let markCentre: CGFloat = DetailDesign.markCentre
    static let rowHeight: CGFloat = 38
    /// A subtask's line: 22.
    nonisolated static let subtaskLine: CGFloat = 22
    /// Attached things' corners.
    static let blockRadius: CGFloat = 12

    static func title(_ look: EmbedLook, palette: Palette) -> NSAttributedString {
        switch look.kind {
        case .subtask:
            return NSAttributedString(string: look.title, attributes: look.completed
                ? [.font: palette.font(14), .foregroundColor: palette.fgSecondary, .strikethroughStyle: NSUnderlineStyle.single.rawValue]
                : [.font: palette.font(14), .foregroundColor: palette.fgPrimary])
        case .link:
            return NSAttributedString(string: look.title, attributes: [.font: palette.font(14), .foregroundColor: palette.link])
        case .file, .note, .text, .divider:
            return NSAttributedString(string: look.title, attributes: [.font: palette.font(14), .foregroundColor: palette.fgPrimary])
        }
    }

    static func titleWidth(_ look: EmbedLook, palette: Palette, width: CGFloat) -> CGFloat {
        min(ceil(title(look, palette: palette).size().width), max(0, width - textStart - 12))
    }

    /// A tile's picture: as tall as the iPhone's (PhoneDetail.tileWide; two to a row: tilePaired), corners 12; its name 6 under it.
    static let tileHeight = CGFloat(PhoneDetail.tileWide)
    static let pairedTileHeight = CGFloat(PhoneDetail.tilePaired)
    /// Between two tiles in a row: the iPhone's 8.
    nonisolated static let tileColumnGap = CGFloat(PhoneDetail.tileGap)
    static let tileNameGap: CGFloat = 6
    static let tileNameLine: CGFloat = 18
    /// Space under a tile (as between the iPhone's tiles and the next row).
    static let tileBottom: CGFloat = 8

    static func height(_ look: EmbedLook, width: CGFloat, palette: Palette, paired: Bool = false) -> CGFloat {
        // A divider: its line with 12 above and below.
        if look.kind == .divider { return 25 }
        return look.tile ? (paired ? pairedTileHeight : tileHeight) + tileNameGap + tileNameLine + tileBottom : rowHeight
    }

    /// A tile's width when it shares its row: half the page, less half the gap.
    nonisolated static func pairedWidth(_ available: CGFloat) -> CGFloat { max(30, floor((available - tileColumnGap) / 2)) }

    /// The picture's height in a tile's frame: a paired tile's frame is shorter than one alone.
    static func pictureHeight(in frame: NSRect) -> CGFloat {
        frame.height < tileHeight + tileNameGap + tileNameLine ? pairedTileHeight : tileHeight
    }

    /// A tile: the picture filling a rounded box (a hairline round it), or the thing's icon (a web
    /// page's globe with its address) on the row colour; its name and size under it, in the writing's column.
    /// The picture's box in a tile's frame (flipped: the text view's coordinates).
    static func tileBox(in frame: NSRect, flipped: Bool = true) -> NSRect {
        let height = pictureHeight(in: frame)
        return NSRect(x: frame.minX, y: flipped ? frame.minY + 1 : frame.maxY - 1 - height, width: frame.width, height: height)
    }

    /// `video`: a video's tile gets a play button and its length (`.some(nil)`: length unknown).
    static func drawTile(_ look: EmbedLook, in frame: NSRect, selected: Bool, palette: Palette, picture: NSImage?, video: String?? = nil) {
        let flipped = NSGraphicsContext.current?.isFlipped ?? true
        let box = tileBox(in: frame, flipped: flipped)
        let top = box.minY
        let shape = NSBezierPath(roundedRect: box, xRadius: blockRadius, yRadius: blockRadius)
        palette.bgBase.setFill()
        shape.fill()
        if let picture, picture.size.width > 0, picture.size.height > 0 {
            // Filling the box (cut to it), as the iPhone's scaledToFill.
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let scale = max(box.width / picture.size.width, box.height / picture.size.height)
            let size = NSSize(width: picture.size.width * scale, height: picture.size.height * scale)
            picture.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            if let video { VideoBadge.draw(in: box, length: video) }
        } else if let image = NSImage.icon(look.kind == .link ? "globe" : look.symbol, side: 24) {
            let tinted = tint(image, palette.fgTertiary)
            let address = look.kind == .link ? NSAttributedString(string: look.detail ?? look.title, attributes: [.font: palette.font(12, .medium), .foregroundColor: palette.fgTertiary]) : nil
            let gap: CGFloat = address == nil ? 0 : 6
            let total = tinted.size.height + gap + (address.map { ceil($0.size().height) } ?? 0)
            let iconTop = box.midY - total / 2
            let iconY = flipped ? iconTop : box.maxY - (iconTop - box.minY) - tinted.size.height
            tinted.draw(in: NSRect(x: box.midX - tinted.size.width / 2, y: iconY, width: tinted.size.width, height: tinted.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if let address {
                let h = ceil(address.size().height)
                let w = min(ceil(address.size().width), box.width - 24)
                let textTop = iconTop + tinted.size.height + gap
                let y = flipped ? textTop : box.maxY - (textTop - box.minY) - h
                address.draw(with: NSRect(x: box.midX - w / 2, y: y, width: w, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
        NSColor.black.withAlphaComponent(0.14).setStroke()
        let hairline = NSBezierPath(roundedRect: box.insetBy(dx: 0.25, dy: 0.25), xRadius: blockRadius, yRadius: blockRadius)
        hairline.lineWidth = 0.5
        hairline.stroke()
        if selected { ring(box, palette: palette) }
        // The name (and a file's size), as the iPhone's tile.
        let name = [look.title, look.kind == .file ? look.detail : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let text = NSAttributedString(string: name, attributes: [.font: palette.font(12), .foregroundColor: palette.fgSecondary])
        let nameTop = top + (flipped ? box.height + tileNameGap : -(tileNameGap + tileNameLine))
        text.draw(with: NSRect(x: box.minX + writingStart, y: nameTop, width: max(0, box.width - writingStart * 2), height: tileNameLine),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func ring(_ box: NSRect, palette: Palette) {
        palette.buttons.setStroke()
        let ring = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: blockRadius - 1, yRadius: blockRadius - 1)
        ring.lineWidth = 2
        ring.stroke()
    }

    static func draw(_ look: EmbedLook, in frame: NSRect, selected: Bool, palette: Palette, motion: ActionMotion = .settled, picture: NSImage? = nil, video: String?? = nil) {
        if look.tile {
            drawTile(look, in: frame, selected: selected, palette: palette, picture: picture, video: video)
            return
        }
        let flipped = NSGraphicsContext.current?.isFlipped ?? true
        var box = frame.insetBy(dx: 0, dy: 1)
        if look.kind == .divider {
            // A line across the writing: the colour system's pageRule (clear on every theme), as thick as on every client.
            let weight = DetailDesign.dividerWeight
            palette.pageRule.setFill()
            NSRect(x: box.minX + writingStart, y: box.midY - weight / 2, width: max(0, box.width - writingStart - 2), height: weight).fill()
            if selected { ring(box, palette: palette) }
            return
        }
        // A subtask's row (one not placed on the page, after it) reaches `rowOut` past the writing's
        // container, as a typed subtask's does, so its mark is as far from its left edge as from its top.
        // Links and files keep the content's edges.
        // A subtask has no background (set like a list item); links and files do.
        if look.kind == .subtask { box = box.insetBy(dx: -rowOut, dy: 0) } else {
            palette.bgBase.setFill()
            NSBezierPath(roundedRect: box, xRadius: blockRadius, yRadius: blockRadius).fill()
        }
        if selected { ring(box, palette: palette) }
        // The mark, on the detail's checkbox's axis, level with the first line.
        let markCentre = NSPoint(x: frame.minX + Self.markCentre, y: flipped ? box.minY + rowHeight / 2 - 1 : box.maxY - rowHeight / 2 + 1)
        if look.kind == .subtask {
            drawCheckbox(centre: markCentre, on: look.completed, palette: palette, flipped: flipped, motion: motion)
        } else if let image = NSImage.icon(look.symbol, pointSize: 13, weight: .regular) {
            let tinted = tint(image, look.kind == .link ? palette.link : palette.fgSecondary)
            let size = tinted.size
            tinted.draw(in: NSRect(x: markCentre.x - size.width / 2, y: markCentre.y - size.height / 2, width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = title(look, palette: palette)
        let room = max(0, frame.width - textStart - 12)
        let line = ceil(text.size().height)
        let titleRect = NSRect(x: frame.minX + textStart, y: box.midY - line / 2, width: room, height: line)
        text.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let detail = look.detail, !detail.isEmpty {
            let used = titleWidth(look, palette: palette, width: frame.width)
            let small = NSAttributedString(string: detail, attributes: [.font: palette.font(12), .foregroundColor: palette.fgSecondary])
            let h = ceil(small.size().height)
            let x = frame.minX + textStart + used + 8
            if frame.maxX - 12 - x > 20 {
                small.draw(with: NSRect(x: x, y: box.midY - h / 2, width: frame.maxX - 12 - x, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }

    /// An attached thing's remove: a 24 circle (white at 0.92) with an ×.
    static func drawRemove(in rect: NSRect, palette: Palette) {
        NSColor.white.withAlphaComponent(0.92).setFill()
        NSBezierPath(ovalIn: rect).fill()
        NSColor.black.withAlphaComponent(0.1).setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25))
        ring.lineWidth = 0.5
        ring.stroke()
        let x = NSBezierPath()
        let r = rect.insetBy(dx: 8, dy: 8)
        x.move(to: NSPoint(x: r.minX, y: r.minY)); x.line(to: NSPoint(x: r.maxX, y: r.maxY))
        x.move(to: NSPoint(x: r.minX, y: r.maxY)); x.line(to: NSPoint(x: r.maxX, y: r.minY))
        x.lineWidth = 1.6
        x.lineCapStyle = .round
        NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1).setStroke()
        x.stroke()
    }

    /// The theme's checkbox (as ThemeCheckbox draws it).
    static func drawCheckbox(centre: NSPoint, on: Bool, palette: Palette, flipped: Bool, motion: ActionMotion = .settled) {
        let side: CGFloat = 18
        let box = NSRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
        if on { return ThemeCheckbox.drawChecked(in: box, fill: palette.solidBase, tick: palette.onSolid, flipped: flipped, motion: motion) }
        palette.fillBase.setFill()
        NSBezierPath(roundedRect: box, xRadius: side * 7 / 24, yRadius: side * 7 / 24).fill()
    }

    static func tint(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

/// Draws what sits behind the writing: a subtask's row (its box, its
/// checkbox, the ring when it's selected), bullets and numbers, a quote's bar.
nonisolated final class PageLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    nonisolated(unsafe) weak var editor: PageEditor?

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Two tiles in a row (AttachmentGrid): each is a paragraph of its own, so TextKit puts the
    /// second under the first. Its line moves up beside the first (and the next line follows it),
    /// each line half the page wide; the cells are as wide (PageEmbedCell.cellFrame).
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                                   lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                                   in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0, let storage = textStorage else { return false }
        let index = characterIndexForGlyph(at: glyphRange.location)
        nonisolated(unsafe) let me = self
        nonisolated(unsafe) let s = storage
        guard let slot = MainActor.assumeIsolated({ me.editor?.tileSlot(s, at: index) }), slot.columns == 2 else { return false }
        let padding = textContainer.lineFragmentPadding
        let width = PageEmbedDrawing.pairedWidth(textContainer.size.width - padding * 2) + padding * 2
        var rect = lineFragmentRect.pointee
        var used = lineFragmentUsedRect.pointee
        if slot.column == 1 {
            // Beside the tile before it: that paragraph's line, already laid out. It takes that line's
            // place exactly (its top and height), so the line after follows the row; its tile sits as
            // far down in it as the first's (the page's first paragraph has no space above it, the
            // second has 8: the baseline moves by the difference).
            let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
            guard paragraph.location > 0 else { return false }
            let leftGlyph = glyphIndexForCharacter(at: paragraph.location - 1)
            let left = layoutManager.lineFragmentRect(forGlyphAt: leftGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let leftUsed = layoutManager.lineFragmentUsedRect(forGlyphAt: leftGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let x = textContainer.size.width - width
            baselineOffset.pointee += (leftUsed.minY - left.minY) - (used.minY - rect.minY)
            rect = NSRect(x: x, y: left.minY, width: rect.width, height: left.height)
            used = NSRect(x: x + (used.minX - lineFragmentRect.pointee.minX), y: leftUsed.minY, width: used.width, height: leftUsed.height)
        }
        rect.size.width = width
        used.size.width = min(used.width, width - (used.minX - rect.minX))
        lineFragmentRect.pointee = rect
        lineFragmentUsedRect.pointee = used
        return true
    }

    /// Inline code's background (the muted colour) with corners rounded 4; anything
    /// else (the selection) as TextKit draws it.
    nonisolated override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        nonisolated(unsafe) let me = self
        nonisolated(unsafe) let rects = rectArray
        let code = MainActor.assumeIsolated { me.editor.map { color == $0.palette.fillBase } ?? false }
        guard code else { return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color) }
        color.setFill()
        for i in 0..<rectCount {
            let r = rects[i].insetBy(dx: -1, dy: 1)
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }

    // The rows behind subtasks are drawn by the text view (PageTextView.drawBackground(in:)),
    // before this draws the selection, so a selection in a subtask's title shows on its row.

    /// How far a subtask row's box (no background: the selection ring) reaches
    /// above and below its text: the 2 a list item has above and below, so rows touch.
    static let rowPad: CGFloat = 2

    /// Where a subtask's box goes in its row (flipped, as the page draws): in the middle of the
    /// first line, as on the iPhone, so a title on several lines doesn't push it down between them.
    /// One line: the middle of the row.
    static func subtaskMarkY(_ row: NSRect) -> CGFloat {
        min(row.minY + rowPad + PageEmbedDrawing.subtaskLine / 2, row.midY)
    }

    /// A subtask row's box, in the container: its lines' text (the used part
    /// of each line: no paragraph spacing), `rowPad` above and below, the
    /// container's width. One rule for every row, typed in or not, and for
    /// the empty last line (`range` at the end of the text), so rows are one
    /// height and their text sits in the middle. Paragraph spacing is the gap
    /// between rows (`PageEditor.paragraphStyle`). nil: nothing laid out there.
    ///
    /// The empty last line has no characters, so TextKit sizes it from the
    /// caret's typing attributes, which change as the caret moves: its box is
    /// measured from the line above instead, one line of `font` high.
    @MainActor func subtaskRowBox(range: NSRange, enclosing: NSRange, font: NSFont = .systemFont(ofSize: 14)) -> NSRect? {
        guard let storage = textStorage, let container = textContainers.first else { return nil }
        var used = NSRect.null
        if range.length > 0 {
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, _, _ in used = used.union(usedRect) }
        } else if enclosing.location < storage.length {
            used = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: enclosing.location), effectiveRange: nil)
        } else {
            let top = numberOfGlyphs == 0 ? 0
                : lineFragmentRect(forGlyphAt: numberOfGlyphs - 1, effectiveRange: nil).maxY + PageEditor.paragraphStyle(.subtask(ref: "")).paragraphSpacingBefore
            used = NSRect(x: 0, y: top, width: container.size.width, height: max(defaultLineHeight(for: font), PageEmbedDrawing.subtaskLine))
        }
        guard !used.isNull, used.height > 0 else { return nil }
        let out = PageEmbedDrawing.rowOut
        return NSRect(x: -out, y: used.minY - Self.rowPad, width: container.size.width + 2 * out, height: used.height + Self.rowPad * 2)
    }

    @MainActor func drawRows(_ glyphsToShow: NSRange, _ origin: NSPoint) {
        guard let editor, let storage = textStorage, textContainers.first != nil else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let text = storage.string as NSString
        let palette = editor.palette
        var numbers: [String: Int] = [:]
        var lastBlock: String?
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, stop in
            if range.location > NSMaxRange(chars) + 1 { stop.pointee = true; return }
            let probe = range.length > 0 ? range.location : enclosing.location
            guard probe < storage.length || range.length == 0 else { return }
            let attrs = probe < storage.length ? storage.attributes(at: probe, effectiveRange: nil) : [:]
            let block = attrs[.pageBlock] as? String
            let kind = attrs[.pageKind] as? String
            let style = (attrs[.pageStyle] as? String).flatMap(PageBlock.Style.init(rawValue:))
            defer { lastBlock = block }
            guard kind != nil, range.length > 0 || enclosing.length > 0 else { return }
            let glyphs = self.glyphRange(forCharacterRange: range.length > 0 ? range : NSRange(location: enclosing.location, length: 0), actualCharacterRange: nil)
            var rect = NSRect.null
            if glyphs.length > 0 {
                self.enumerateLineFragments(forGlyphRange: glyphs) { r, _, _, _, _ in rect = rect.union(r) }
            } else if enclosing.location < storage.length {
                rect = self.lineFragmentRect(forGlyphAt: self.glyphIndexForCharacter(at: enclosing.location), effectiveRange: nil)
            }
            guard !rect.isNull else { return }
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            if kind == "subtask" {
                guard let row = self.subtaskRowBox(range: range, enclosing: enclosing, font: (attrs[.font] as? NSFont) ?? palette.font(14)) else { return }
                let box = row.offsetBy(dx: origin.x, dy: origin.y)
                if let block, editor.selectedBlock == block { PageEmbedDrawing.ring(box, palette: palette) }
                let done = editor.isDone(ref: attrs[.pageRef] as? String, draft: attrs[.pageDone] as? Bool)
                PageEmbedDrawing.drawCheckbox(centre: NSPoint(x: origin.x + PageEmbedDrawing.markCentre, y: Self.subtaskMarkY(box)), on: done, palette: palette, flipped: true,
                                               motion: editor.checkFrame((attrs[.pageRef] as? String).map { "subtask:" + $0 }))
                return
            }
            guard let style else { return }
            let font = palette.font(14)
            let first = self.lineFragmentUsedRect(forGlyphAt: max(glyphs.location, 0), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
            switch style {
            case .bullet, .number:
                let n = (block == lastBlock ? numbers[block ?? ""] ?? 0 : 0) + 1
                if let block { numbers[block] = n }
                let marker = style == .bullet ? "•" : "\(n)."
                let s = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: palette.fgSecondary])
                let size = s.size()
                s.draw(at: NSPoint(x: origin.x + PageEditor.listIndent - 6 - size.width, y: first.minY + (first.height - size.height) / 2))
            case .quote:
                // A quote: a 3 bar in the muted colour.
                palette.fillBase.setFill()
                NSRect(x: origin.x + PageEmbedDrawing.writingStart, y: rect.minY + 1, width: 3, height: rect.height - 2).fill()
            case .heading, .subheading:
                break
            }
        }
        // The empty last line has no characters (its block is kept aside): an
        // empty list item still shows its bullet or number, an empty subtask its box.
        guard let last = editor.lastLineInfo, storage.length == 0 || text.hasSuffix("\n") else { return }
        var rect = extraLineFragmentRect
        if rect.isEmpty, storage.length == 0 { rect = NSRect(x: 0, y: 0, width: textContainers.first?.size.width ?? 0, height: 21) }
        guard !rect.isEmpty else { return }
        rect = rect.offsetBy(dx: origin.x, dy: origin.y)
        let font = palette.font(14)
        if last.kind == .subtask {
            let end = NSRange(location: storage.length, length: 0)
            guard let row = subtaskRowBox(range: end, enclosing: end, font: editor.font(last)) else { return }
            let box = row.offsetBy(dx: origin.x, dy: origin.y)
            PageEmbedDrawing.drawCheckbox(centre: NSPoint(x: origin.x + PageEmbedDrawing.markCentre, y: Self.subtaskMarkY(box)), on: false, palette: palette, flipped: true)
            return
        }
        guard let mark = PageEditor.emptyLineMark(last) else { return }
        if mark == .quoteBar {
            palette.fillBase.setFill()
            NSRect(x: origin.x + PageEmbedDrawing.writingStart, y: rect.minY + 1, width: 3, height: rect.height - 2).fill()
            return
        }
        let n = (last.block == lastBlock ? numbers[last.block] ?? 0 : 0) + 1
        let s = NSAttributedString(string: mark == .bullet ? "•" : "\(n).", attributes: [.font: font, .foregroundColor: palette.fgSecondary])
        let size = s.size()
        s.draw(at: NSPoint(x: origin.x + PageEditor.listIndent - 6 - size.width, y: rect.minY + (rect.height - size.height) / 2))
    }
}
