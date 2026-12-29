import AppKit
import QuickLookThumbnailing
import WxCore

// The detail pane as the design measures it: one place for
// its numbers, and the pieces it draws that the rest of the app doesn't
// (the item preview, related rows, comments, the latest comment's bubble,
// the Assign popover). `bin/mac-check shots:<prefix>` draws it into .build/screenshots/detail-latest/mac.

/// The design's measures for the detail, in points. The card is the pane's
/// rounded panel; "content" is inside its 12 padding.
enum DetailLayout {
    /// Around the card: 12 top, right and bottom; 0 left (it follows the list).
    static let paneInset: CGFloat = 12
    static let cardRadius: CGFloat = 16
    /// The corners where a list and its open to-do face each other (lists side by side): half as round.
    static let cutRadius: CGFloat = cardRadius / 2
    /// Inside the card, all round.
    static let cardPadding: CGFloat = 12

    // The title block: its text 18/24 bold, padded 4 above and below, 38 left (the checkbox's room), 40 right (the star's).
    static let titleSize: CGFloat = 18
    static let titleLine: CGFloat = 24
    static let titlePad: CGFloat = 4
    static let titleLeft: CGFloat = 38
    static let titleRight: CGFloat = 40
    /// The checkbox (or an item's icon): 20 square, at 6, 6 in the title block, so its centre is level with the first line's.
    static let checkSide: CGFloat = 20
    static let checkInset: CGFloat = 6

    // The star: a 24 × 51 button 16 from the card's right edge, from the card's top edge.
    static let starHeight: CGFloat = DetailDesign.ribbonHeight
    static let starRight: CGFloat = DetailDesign.starRight
    /// A starred item's ribbon, hanging from the card's top edge, its right edge 16 from the card's
    /// (2 wider than the button, to the left). Its shape is WxCore's `RibbonPath`, as the iPhone and the web draw it.
    static let ribbonWidth: CGFloat = DetailDesign.ribbonWidth
    static let ribbonRight: CGFloat = DetailDesign.ribbonRight
    /// Not starred: a 24 star, 16 below the card's top.
    static let plainStar: CGFloat = 24
    static let plainStarTop: CGFloat = 16
    // When and Who: 4 under the title, 20 above what follows, 8 apart, starting where the title's text does.
    static let pillsTop: CGFloat = 4
    static let pillsBottom: CGFloat = 20
    static let pillsGap: CGFloat = 8
    static let pillHeight: CGFloat = 28
    static let pillRadius: CGFloat = 8

    // A file's, photo's or link's preview under the title.
    // It spans the content, as every block does (one left edge).
    static let previewHeight: CGFloat = 170
    static let previewRadius: CGFloat = 10
    static let previewBelow: CGFloat = 10
    /// Its line under it (a file's name and size, a link's site): 12/16, 6 above.
    static let previewMetaGap: CGFloat = 6

    // Related items are drawn as subtask rows: 38 tall, 2 apart, at the content's edges (every block
    // shares one left edge); an 18 mark 7 in (a subtask's box), its title at 38 in the page's 14; 8 below them.
    static let relatedRow: CGFloat = 38
    static let relatedGap: CGFloat = 2
    static let relatedLeft: CGFloat = DetailDesign.rowMarkInset
    static let relatedRight: CGFloat = 6
    static let relatedMark: CGFloat = DetailDesign.rowMark
    static let relatedMarkGap: CGFloat = DetailDesign.textInset - DetailDesign.rowMarkInset - DetailDesign.rowMark
    static let relatedLabel: CGFloat = DetailDesign.pageText
    static let relatedBelow: CGFloat = 8
    static let unlinkSide: CGFloat = 26

    // The page: at least 96 tall, 24 below it.
    static let pageMinHeight: CGFloat = 96
    static let pageBelow: CGFloat = 24

    // Comments: 12 above a 0.5 rule, 16 below it, 18 between; a 20 avatar 8 from the text.
    static let commentsTop: CGFloat = 12
    static let commentsRulePad: CGFloat = 16
    static let commentGap: CGFloat = 18
    static let commentAvatar: CGFloat = 20
    static let commentAvatarGap: CGFloat = 8
    static let commentSize: CGFloat = 13.5
    static let commentLine: CGFloat = 19
    static let commentMetaSize: CGFloat = 11
    static let commentMetaLine: CGFloat = 14
    /// The latest comment's bubble over the controls (while the comments are out of view).
    static let bubbleHeight: CGFloat = 46
    static let bubbleRadius: CGFloat = 11

    // The controls row, pinned 12 from the card's bottom and sides, 10 under the scroll.
    static let controls: CGFloat = 36
    static let controlsRadius: CGFloat = 10
    static let controlsGap: CGFloat = 12
    static let controlsAbove: CGFloat = 10
    static let commentFieldLeft: CGFloat = 16
    static let commentFieldRight: CGFloat = 6

    /// How far to raise text set in a fixed line height so it sits in the middle of the line, as
    /// on the web (CSS splits the extra height above and below; TextKit puts it all above).
    /// Measured with TextKit, once per font and line height.
    @MainActor static func baselineOffset(_ font: NSFont, line: CGFloat) -> CGFloat {
        let key = "\(font.fontName)/\(font.pointSize)/\(line)"
        if let known = offsets[key] { return known }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        let storage = NSTextStorage(string: "X", attributes: [.font: font, .paragraphStyle: style])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 1000, height: 1000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let baseline = layout.location(forGlyphAt: 0).y
        // Where CSS puts the baseline: half the extra above the ascender.
        let css = (line - (font.ascender - font.descender)) / 2 + font.ascender
        let offset = max(0, baseline - css)
        offsets[key] = offset
        return offset
    }
    @MainActor private static var offsets: [String: CGFloat] = [:]

    /// A paragraph style with one fixed line height.
    static func lineStyle(_ line: CGFloat, wraps: Bool = true) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = line
        p.maximumLineHeight = line
        p.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        return p
    }

    /// Text in a font at a fixed line height, in the middle of each line.
    @MainActor static func attributes(_ font: NSFont, line: CGFloat, color: NSColor, wraps: Bool = true) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: lineStyle(line, wraps: wraps), .baselineOffset: baselineOffset(font, line: line)]
    }
}

// MARK: - The star

extension StarImage {
    /// A path from WxCore's points in a `box` (y down; the detail's is 26 × 51) drawn in `rect` (y up,
    /// as AppKit draws, unless the view is flipped).
    static func ribbonPath(_ segments: [RibbonPath.Segment], box: NSSize = NSSize(width: DetailLayout.ribbonWidth, height: DetailLayout.starHeight),
                           flipped: Bool = false, in rect: NSRect) -> NSBezierPath {
        let sx = rect.width / box.width, sy = rect.height / box.height
        func p(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: rect.minX + x * sx, y: flipped ? rect.minY + y * sy : rect.maxY - y * sy) }
        let path = NSBezierPath()
        var at = NSPoint.zero
        for segment in segments {
            switch segment {
            case .move(let x, let y): at = p(x, y); path.move(to: at)
            case .line(let x, let y): at = p(x, y); path.line(to: at)
            case .quad(let cx, let cy, let x, let y):
                // A quadratic curve as AppKit's cubic: its controls two thirds of the way to the quadratic's.
                let c = p(cx, cy), end = p(x, y)
                path.curve(to: end, controlPoint1: NSPoint(x: at.x + 2 / 3 * (c.x - at.x), y: at.y + 2 / 3 * (c.y - at.y)),
                           controlPoint2: NSPoint(x: end.x + 2 / 3 * (c.x - end.x), y: end.y + 2 / 3 * (c.y - end.y)))
                at = end
            case .cubic(let ax, let ay, let bx, let by, let x, let y):
                at = p(x, y)
                path.curve(to: at, controlPoint1: p(ax, ay), controlPoint2: p(bx, by))
            case .close: path.close()
            }
        }
        return path
    }

    /// The ribbon's cloth (no star): rounded top corners and the notch.
    static func ribbonPath(in rect: NSRect) -> NSBezierPath { ribbonPath(RibbonPath.outline, in: rect) }

    /// The ribbon's star, where the design puts it in the ribbon (about 12 wide, centred 27 down).
    static func ribbonStarPath(in rect: NSRect) -> NSBezierPath {
        let points = RibbonPath.star
        let path = ribbonPath([.move(points[0].0, points[0].1)] + points.dropFirst().map { .line($0.0, $0.1) } + [.close], in: rect)
        path.lineJoinStyle = .round
        path.lineWidth = RibbonPath.starStroke * rect.width / DetailLayout.ribbonWidth
        return path
    }

    /// The detail's ribbon: `canvas` wide, the ribbon at its right edge (the ribbon's right edge is the button's).
    static func detailRibbon(_ color: NSColor, star: NSColor?, motion: ActionMotion = .settled, canvasWidth: CGFloat = DetailLayout.ribbonWidth) -> NSImage {
        let size = NSSize(width: max(canvasWidth, DetailLayout.ribbonWidth), height: DetailLayout.starHeight)
        let image = NSImage(size: size, flipped: false) { rect in
            let box = NSRect(x: rect.maxX - DetailLayout.ribbonWidth, y: 0, width: DetailLayout.ribbonWidth, height: rect.height)
            drawRibbon(ribbonPath(in: box), top: box.maxY, color: color, room: rect.height - box.height, motion: motion)
            if let star { drawRibbonStar(ribbonStarPath(in: box), color: star, motion: motion) }
            return true
        }
        image.accessibilityDescription = "Starred"
        return image
    }

    /// The ribbon's star alone, on a ribbon-sized canvas (its own layer while it pops in).
    static func detailRibbonStar(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: DetailLayout.ribbonWidth, height: DetailLayout.starHeight), flipped: false) { r in
            let s = ribbonStarPath(in: r)
            color.setFill(); color.setStroke()
            s.fill(); s.stroke()
            return true
        }
        return image
    }

    /// Not starred: a 24 star (fill and 1.5 stroke, round joins) 16 below the top of a 51-tall canvas,
    /// at the canvas's right edge (the 24 button's place: 16 from the card's right edge).
    static func detailPlain(_ color: NSColor, canvasWidth: CGFloat = DetailLayout.ribbonWidth) -> NSImage {
        let size = NSSize(width: max(canvasWidth, DetailLayout.plainStar), height: DetailLayout.starHeight)
        let image = NSImage(size: size, flipped: false) { rect in
            let side = DetailLayout.plainStar
            let box = NSRect(x: rect.maxX - side, y: rect.maxY - DetailLayout.plainStarTop - side, width: side, height: side)
            let path = starPath24(in: box)
            color.setFill(); color.setStroke()
            path.lineWidth = 1.5
            path.fill(); path.stroke()
            return true
        }
        image.accessibilityDescription = "Star"
        return image
    }

    /// The design's star on its 24 grid, in `rect` (y up).
    static func starPath24(in rect: NSRect) -> NSBezierPath {
        let pts: [(CGFloat, CGFloat)] = [(12, 2.8), (14.8, 8.6), (21.1, 9.5), (16.5, 13.9), (17.6, 20.2), (12, 17.2), (6.4, 20.2), (7.5, 13.9), (2.9, 9.5), (9.2, 8.6)]
        let s = rect.width / 24
        let path = NSBezierPath()
        for (i, (x, y)) in pts.enumerated() {
            let pt = NSPoint(x: rect.minX + x * s, y: rect.maxY - y * s)
            i == 0 ? path.move(to: pt) : path.line(to: pt)
        }
        path.close()
        path.lineJoinStyle = .round
        return path
    }
}

// MARK: - The title

/// The title's cell: its writing at the design's fixed line height (24), while
/// shown and while edited (the field editor gets the same paragraph style).
/// (No stored properties of its own: AppKit copies cells bit by bit, which a Swift property
/// doesn't survive. Every title is drawn in one theme at a time, so its attributes are shared.)
final class TitleFieldCell: NSTextFieldCell {
    @MainActor static var lineAttributes: [NSAttributedString.Key: Any] = [:]
    var lineAttributes: [NSAttributedString.Key: Any] {
        get { Self.lineAttributes }
        set { Self.lineAttributes = newValue }
    }

    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let text = super.setUpFieldEditorAttributes(textObj)
        if let view = text as? NSTextView, let style = lineAttributes[.paragraphStyle] as? NSParagraphStyle {
            view.defaultParagraphStyle = style
            for (key, value) in lineAttributes { view.typingAttributes[key] = value }
        }
        return text
    }

    // The editor gets the title as plain text (the field's font and the default paragraph style,
    // without the baseline offset that puts it in the middle of its line), which it would draw 2
    // higher than shown until the first key. Set as shown from the start.
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        setLineAttributes(textObj)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, event: event)
        setLineAttributes(textObj)
    }

    /// The shown attributes on the editor's writing and on what's typed next.
    func setLineAttributes(_ text: NSText) {
        guard let view = text as? NSTextView, let storage = view.textStorage, !lineAttributes.isEmpty else { return }
        storage.addAttributes(lineAttributes, range: NSRange(location: 0, length: storage.length))
        for (key, value) in lineAttributes { view.typingAttributes[key] = value }
    }
}

// MARK: - The item preview

/// An image drawn to fill its view (cropped, centred), on the view's background.
final class FillImageView: NSImageView {
    /// No size of its own: it fills what it's given. (An image view's own size is its picture's,
    /// so a link's 1200-wide picture would hold the detail pane at its widest.)
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        NSBezierPath(rect: bounds).addClip()
        image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }
}

/// A file's, photo's or link's preview under the title: 170 tall, rounded 10, on the sub-row
/// colour; a photo fills it, a document shows its first page (190 wide, 18 from the top), a link
/// its page's picture. A line under it says what it is. A click shows a file in Quick Look (a
/// magnifier) or opens a link (a pointing hand).
final class ItemPreview: NSView {
    let box = NSView()
    /// A photo or a link's picture, filling the box.
    let picture = FillImageView()
    /// A document's first page (or its icon), 190 wide from 18 below the top.
    let document = NSImageView()
    let meta = NSTextField(labelWithString: "")
    /// A link with no picture: its site, in the middle of the box.
    let mark = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?
    var opensLink = false
    private var metaGap: NSLayoutConstraint!
    /// A video's play button and length, over its picture.
    let videoBadge = VideoBadgeView()
    /// A video playing in the box (its file id), over the picture.
    private(set) var playing: String?
    private var player: InlineVideoView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        box.wantsLayer = true
        box.layer?.cornerRadius = DetailLayout.previewRadius
        box.layer?.masksToBounds = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        document.imageScaling = .scaleProportionallyUpOrDown
        meta.lineBreakMode = .byTruncatingTail
        meta.maximumNumberOfLines = 1
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mark.lineBreakMode = .byTruncatingTail
        mark.alignment = .center
        // A long site name truncates rather than widening the pane.
        mark.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        videoBadge.isHidden = true
        for v in [picture, document, mark, videoBadge] {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
        }
        for v in [box, meta] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        metaGap = meta.topAnchor.constraint(equalTo: box.bottomAnchor, constant: DetailLayout.previewMetaGap)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.heightAnchor.constraint(equalToConstant: DetailLayout.previewHeight),
            picture.topAnchor.constraint(equalTo: box.topAnchor), picture.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            picture.leadingAnchor.constraint(equalTo: box.leadingAnchor), picture.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            videoBadge.topAnchor.constraint(equalTo: box.topAnchor), videoBadge.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            videoBadge.leadingAnchor.constraint(equalTo: box.leadingAnchor), videoBadge.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            document.topAnchor.constraint(equalTo: box.topAnchor, constant: 18),
            document.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            document.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            document.widthAnchor.constraint(equalToConstant: 190),
            mark.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            mark.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor, constant: 12),
            mark.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -12),
            metaGap,
            // Its words in the writing's column, 7 in.
            meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DetailDesign.paragraphInset),
            meta.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            meta.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Draws it: a picture (filling), a document's page, or neither (the box alone), and its line.
    /// `video`: the picture is a video's frame; it gets a play button and the length (`.some(nil)`:
    /// length unknown). The video playing here (`playing`) stays unless it's another file now.
    func draw(picture: NSImage?, document: NSImage?, mark: String?, meta text: String, palette: Palette, video: (file: String, length: String?)? = nil) {
        if let playing, playing != video?.file { stop() }
        videoBadge.length = video?.length
        videoBadge.isHidden = video == nil || picture == nil || playing != nil
        self.mark.isHidden = mark == nil
        // A link with no picture: an arrow and its address.
        let font = palette.font(14, .semibold), words = NSMutableAttributedString()
        if let mark {
            words.append(.icon("arrow.up.right", font: font, color: palette.buttons, side: 20))
            words.append(NSAttributedString(string: " " + mark))
            words.addAttributes([.font: font, .foregroundColor: palette.buttons], range: NSRange(location: 0, length: words.length))
        }
        self.mark.attributedStringValue = words
        box.layer?.backgroundColor = palette.bgBase.cgColor
        // A picture gets a faint inner edge (14% black) so a white one doesn't melt into the card.
        box.layer?.borderWidth = picture == nil ? 0 : 0.5
        box.layer?.borderColor = NSColor.black.withAlphaComponent(0.14).cgColor
        self.picture.image = picture
        self.picture.isHidden = picture == nil
        self.document.image = document
        self.document.isHidden = document == nil || picture != nil
        meta.attributedStringValue = NSAttributedString(string: text, attributes: DetailLayout.attributes(palette.font(12), line: 16, color: palette.fgSecondary, wraps: false))
        meta.isHidden = text.isEmpty
        metaGap.constant = text.isEmpty ? 0 : DetailLayout.previewMetaGap
        setAccessibilityLabel(text)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        guard player == nil else { return }
        addCursorRect(box.frame, cursor: opensLink || !videoBadge.isHidden ? .pointingHand : NSCursor.zoomIn)
    }

    /// Plays a video (`url`, file `id`) in the box, with AVKit's inline controls.
    func play(_ url: URL, id: String) {
        stop()
        let view = InlineVideoView(url: url, radius: DetailLayout.previewRadius)
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: box.topAnchor), view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor), view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        player = view
        playing = id
        videoBadge.isHidden = true
        view.play()
        window?.invalidateCursorRects(for: self)
    }

    /// Stops the video playing here (its frame and play button show again).
    func stop() {
        guard let player else { return }
        player.playerView.player?.pause()
        player.removeFromSuperview()
        self.player = nil
        playing = nil
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        // A playing video takes its own clicks (its controls).
        if let player, !isHiddenOrHasHiddenAncestor, box.frame.contains(local) { return player.hitTest(convert(local, to: box)) ?? self }
        return !isHiddenOrHasHiddenAncestor && box.frame.contains(local) ? self : nil
    }

    override func mouseUp(with event: NSEvent) {
        if box.frame.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    /// The click, without a mouse (checks).
    func click() { onClick?() }

    /// A document's first page from Quick Look, or its icon.
    static func documentImage(_ url: URL, done: @escaping @MainActor (NSImage) -> Void) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 190, height: 240), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let image = rep?.nsImage ?? NSWorkspace.shared.icon(forFile: url.path)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(image) } }
        }
    }
}

// MARK: - Controls

/// A button that shows another picture while the pointer is over it (Unlink: a link in the
/// action colour, then a broken one in the danger colour), on a faint circle.
final class HoverSymbolButton: NSButton {
    var rest: NSImage? { didSet { redraw() } }
    var hover: NSImage? { didSet { redraw() } }
    var circle: NSColor = .clear { didSet { needsDisplay = true } }
    private(set) var hovering = false { didSet { if hovering != oldValue { redraw() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        focusRingType = .none
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func redraw() {
        image = hovering ? hover ?? rest : rest
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering {
            circle.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hovering = false
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    /// The link icon in a colour; `broken`: the broken one (unlinking).
    static func link(_ color: NSColor, broken: Bool, label: String) -> NSImage {
        NSImage.icon(broken ? "link.break" : "link", label, color: color) ?? NSImage()
    }
}

// MARK: - Comments

/// One comment: a 20 avatar, 8 from its text (13.5/19, wraps, keeps its new lines), then
/// "who · when" (11/14) 2 below. No highlight under the pointer.
final class CommentView: NSView {
    let avatar: AvatarView
    let text = CommentTextField(wrappingLabelWithString: "")
    let meta = NSTextField(labelWithString: "")
    let model: AppModel
    /// Report Comment… on someone else's comment (nil on your own).
    var report: ReportPrompt?
    /// Your own comment's Edit Comment… and Delete Comment (nil on someone else's).
    var edit: (@MainActor () -> Void)?
    var delete: (@MainActor () -> Void)?
    /// Told as the pointer comes and goes (a chat message shows its time meanwhile).
    var onPoint: ((Bool) -> Void)? { didSet { updateTrackingAreas() } }
    private(set) var isPointed = false { didSet { if isPointed != oldValue { onPoint?(isPointed) } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if onPoint != nil { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)) }
    }
    override func mouseEntered(with event: NSEvent) { isPointed = true }
    override func mouseExited(with event: NSEvent) { isPointed = false }

    init(model: AppModel) {
        self.model = model
        avatar = AvatarView(model: model, size: DetailLayout.commentAvatar)
        super.init(frame: .zero)
        text.isSelectable = true
        // Links in the text open on a click (a selectable field draws .link runs as links only with this).
        text.allowsEditingTextAttributes = true
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [text, meta] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        addSubview(avatar)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DetailLayout.checkInset),
            avatar.topAnchor.constraint(equalTo: topAnchor),
            // The text is nudged up 1, so its first line's middle is the avatar's.
            text.topAnchor.constraint(equalTo: topAnchor, constant: -1),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: DetailLayout.commentAvatarGap),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            meta.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 2),
            meta.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            meta.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            meta.bottomAnchor.constraint(equalTo: bottomAnchor),
            text.widthAnchor.constraint(equalTo: widthAnchor, constant: -(DetailLayout.checkInset + DetailLayout.commentAvatar + DetailLayout.commentAvatarGap)),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The right-click menu: Copy Text; your own: Edit Comment… and Delete Comment (in the danger
    /// colour), as the iPhone's long press and the web's menu; someone else's: Report Comment….
    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let text = text.stringValue
        menu.addItem(ClosureMenuItem(title: String(localized: "Copy Text")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        })
        if let edit { menu.addItem(ClosureMenuItem(title: String(localized: "Edit Comment…"), edit)) }
        if let delete { menu.addItem(ClosureMenuItem(title: String(localized: "Delete Comment"), delete).drawnAsDanger(model.palette)) }
        if let item = ReportDialog.item(report, model: model) {
            menu.addItem(.separator())
            menu.addItem(item)
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

    /// The line under a comment or message (11/14): who, an agent's owner after its name, dimmer still, and the rest.
    static func meta(_ who: String, owner: String?, _ rest: [String], palette: Palette) -> NSAttributedString {
        let words = ([who + (owner.map { " " + $0 } ?? "")] + rest.filter { !$0.isEmpty }).joined(separator: " · ")
        let out = NSMutableAttributedString(string: words, attributes: DetailLayout.attributes(
            palette.font(DetailLayout.commentMetaSize), line: DetailLayout.commentMetaLine, color: palette.fgTertiary, wraps: false))
        if let owner { out.addAttribute(.foregroundColor, value: palette.fgTertiary.withAlphaComponent(0.7), range: NSRange(location: (who as NSString).length + 1, length: (owner as NSString).length)) }
        return out
    }

    /// A comment's text as drawn (13.5/19): links and inline Markdown from WxCore's CommentText,
    /// the same on every client. Links in the theme's link colour; bold and italic as the
    /// theme font's traits; code monospaced.
    static func text(_ text: String, palette: Palette) -> NSAttributedString {
        let size = DetailLayout.commentSize
        let base = DetailLayout.attributes(palette.font(size), line: DetailLayout.commentLine, color: palette.fgPrimary)
        let out = NSMutableAttributedString()
        for span in CommentText.spans(text) {
            var attributes = base
            var font = span.code ? NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: span.bold ? .semibold : .regular)
                : palette.font(size, span.bold ? .semibold : .regular)
            if span.italic {
                let slanted = italic(font)
                font = slanted.font
                if slanted.obliqueness != 0 { attributes[.obliqueness] = slanted.obliqueness }
            }
            attributes[.font] = font
            if let link = span.link, let url = URL(string: link) {
                attributes[.link] = url
                attributes[.foregroundColor] = palette.link
                attributes[.cursor] = NSCursor.pointingHand
            }
            out.append(NSAttributedString(string: span.text, attributes: attributes))
        }
        return out
    }

    /// The italic of a theme font, keeping its design: the face's own italic where it has one
    /// (serif, grotesk, mono); SF Rounded has none, so it stays rounded and slants (obliqueness),
    /// where converting it would fall back to plain SF Italic or to upright.
    static func italic(_ font: NSFont) -> (font: NSFont, obliqueness: CGFloat) {
        let traits = font.fontDescriptor.symbolicTraits.union(.italic)
        if let italic = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize),
           italic.fontDescriptor.symbolicTraits.contains(.italic),
           italic.familyName == font.familyName {
            return (italic, 0)
        }
        return (font, 0.2)
    }
}

/// Draws links in the colour the text gives them: a text field's own drawing makes them the system's blue.
final class CommentTextCell: NSTextFieldCell {
    /// The text as drawn: the links' colours, without the links.
    var drawn: NSAttributedString {
        let text = NSMutableAttributedString(attributedString: attributedStringValue)
        text.removeAttribute(.link, range: NSRange(location: 0, length: text.length))
        return text
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let drawn = drawn
        guard !drawn.isEqual(to: attributedStringValue), let cell = copy() as? CommentTextCell else { return super.drawInterior(withFrame: cellFrame, in: controlView) }
        // On a copy that no view follows (changing this one's text would ask for another drawing).
        cell.controlView = nil
        cell.attributedStringValue = drawn
        cell.drawInterior(withFrame: cellFrame, in: controlView)
    }
}

/// A comment's text field. Selectable, so a click on a link goes to the field editor, which opens it
/// in the browser; the field editor draws links with its own attributes (system blue, underlined)
/// unless told otherwise, so it takes the colour the text was drawn with.
final class CommentTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { CommentTextCell.self }
        set {}
    }

    /// The link attributes the field editor draws with while this field has it (the link's own colour).
    var linkAttributes: [NSAttributedString.Key: Any] {
        var colour: NSColor?
        attributedStringValue.enumerateAttribute(.link, in: NSRange(location: 0, length: attributedStringValue.length)) { value, range, stop in
            guard value != nil else { return }
            colour = attributedStringValue.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
            stop.pointee = true
        }
        var out: [NSAttributedString.Key: Any] = [.cursor: NSCursor.pointingHand]
        if let colour { out[.foregroundColor] = colour }
        return out
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let editor = currentEditor() as? NSTextView { editor.linkTextAttributes = linkAttributes }
        return ok
    }

    /// Right-click: the comment's menu (Copy Text; Edit and Delete, or Report Comment…).
    override func menu(for event: NSEvent) -> NSMenu? { (superview as? CommentView)?.contextMenu() ?? super.menu(for: event) }

    /// While the text is selected (the field editor has it): its own menu, then the comment's
    /// (Edit Comment… and Delete Comment, or Report Comment…).
    @objc(textView:menu:forEvent:atIndex:) func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let comment = superview as? CommentView else { return menu }
        let own = comment.contextMenu().items.dropFirst().filter { !$0.isSeparatorItem }
        if !own.isEmpty { menu.addItem(.separator()) }
        for item in own { item.menu?.removeItem(item); menu.addItem(item) }
        return menu
    }

    /// A link opens on the first click, even in a window in the background.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Told of a click on a link first: true when that was all (a chat's to-do links open here).
    var onLink: ((URL) -> Bool)?

    /// Links clicked under bin/mac-check (which records them instead of opening a browser).
    nonisolated(unsafe) static var clicked: [String] = []

    /// A click on a link: the browser opens it (the field editor's own handling), or under
    /// mac-check it's recorded instead.
    @objc(textView:clickedOnLink:atIndex:) func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL, onLink?(url) == true { return true }
        guard Checks.running else { return false }
        Self.clicked.append((link as? URL)?.absoluteString ?? "\(link)")
        return true
    }
}

/// The newest comment over the controls, while the comments are scrolled out of view: a 46
/// tall bubble (radius 11, `fill.area`) with its writer's 24 avatar, the comment (13/16)
/// and who (11/14), and how many more there are. A click scrolls to the comments. Above it the
/// page fades into the card (the design's blur, as a fade to the row colour).
final class LatestCommentBubble: NSView {
    let avatar: AvatarView
    let text = NSTextField(labelWithString: "")
    let who = NSTextField(labelWithString: "")
    let count = NSTextField(labelWithString: "")
    let countBox = NSView()
    let ground = NSView()
    let fade = FadeView()
    var onClick: (() -> Void)?
    var fill: NSColor = .clear
    var border: NSColor = .clear

    init(model: AppModel) {
        avatar = AvatarView(model: model, size: 24)
        super.init(frame: .zero)
        wantsLayer = true
        ground.wantsLayer = true
        ground.layer?.cornerRadius = DetailLayout.bubbleRadius
        countBox.wantsLayer = true
        countBox.layer?.cornerRadius = 6
        for l in [text, who, count] { l.lineBreakMode = .byTruncatingTail; l.maximumNumberOfLines = 1 }
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        who.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [ground, avatar, text, who, countBox, count] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            ground.topAnchor.constraint(equalTo: topAnchor), ground.bottomAnchor.constraint(equalTo: bottomAnchor),
            ground.leadingAnchor.constraint(equalTo: leadingAnchor), ground.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: DetailLayout.bubbleHeight),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            text.trailingAnchor.constraint(lessThanOrEqualTo: countBox.leadingAnchor, constant: -8),
            who.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            who.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 1),
            who.trailingAnchor.constraint(lessThanOrEqualTo: countBox.leadingAnchor, constant: -8),
            countBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            countBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            countBox.heightAnchor.constraint(equalToConstant: 24),
            countBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
            countBox.widthAnchor.constraint(greaterThanOrEqualTo: count.widthAnchor, constant: 10),
            // Hugs its "+1".
            { let c = countBox.widthAnchor.constraint(equalTo: count.widthAnchor, constant: 10); c.priority = .defaultHigh; return c }(),
            count.centerXAnchor.constraint(equalTo: countBox.centerXAnchor),
            count.centerYAnchor.constraint(equalTo: countBox.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    func draw(_ comment: CommentContent, more: Int, palette: Palette) {
        avatar.userID = comment.comment.authorID
        // One line, without its marks ("**hi**" shows "hi").
        let plain = CommentText.plain(comment.comment.text)
        text.attributedStringValue = NSAttributedString(string: plain.replacingOccurrences(of: "\n", with: " "),
                                                        attributes: DetailLayout.attributes(palette.font(13), line: 16, color: palette.fgPrimary, wraps: false))
        let author = comment.isMine ? String(localized: "You") : comment.author
        let owner = comment.isMine ? nil : comment.authorOwner
        let whoText = NSMutableAttributedString(string: author + (owner.map { " " + $0 } ?? ""),
                                                attributes: DetailLayout.attributes(palette.font(11), line: 14, color: palette.fgSecondary, wraps: false))
        who.attributedStringValue = whoText
        count.attributedStringValue = NSAttributedString(string: "+\(more)", attributes: [.font: palette.font(11, .bold), .foregroundColor: palette.detailActions])
        countBox.isHidden = more == 0
        count.isHidden = more == 0
        countBox.layer?.backgroundColor = palette.bgBase.cgColor
        ground.layer?.backgroundColor = palette.fillArea.cgColor
        fade.color = palette.bgRaised
        setAccessibilityLabel(String(localized: "Latest comment: \(plain)"))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return !isHiddenOrHasHiddenAncestor && bounds.contains(local) ? self : nil
    }
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The row colour fading in from clear over its top `height` (what scrolls under the bubble
/// softens away), then solid down to its bottom: behind the bubble too, so its
/// rounded corners show the card, not a picture's square corners scrolled under it.
final class FadeView: NSView {
    static let height: CGFloat = 28
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    nonisolated override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let top = NSRect(x: 0, y: 0, width: bounds.width, height: min(Self.height, bounds.height))
        NSGradient(starting: color.withAlphaComponent(0), ending: color)?.draw(in: top, angle: 90)
        color.setFill()
        NSRect(x: 0, y: top.maxY, width: bounds.width, height: max(0, bounds.height - top.height)).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Assign to

/// Who a to-do is assigned to: a 240-wide popover under the pills,
/// a 38-tall row per person (a 24 avatar, the name, a check in the primary colour by the one
/// it's assigned to); with nobody else on the list, a pointer to sharing.
final class AssignPopover: NSViewController {
    static let width: CGFloat = 240
    static let rowHeight: CGFloat = 38
    nonisolated(unsafe) static weak var shown: NSPopover?
    let model: AppModel
    let taskID: String
    var rows: [(id: String?, button: NSButton)] = []
    var offers: [(offer: AgentOffer, button: NSButton)] = []

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func show(relativeTo view: NSView, model: AppModel, taskID: String) {
        let controller = AssignPopover(model: model, taskID: taskID)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.appearance = NSAppearance(named: model.palette.dark ? .darkAqua : .aqua)
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        shown = popover
    }

    override func loadView() {
        let palette = model.palette
        let task = model.task(taskID)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        let people = TaskDetailViewController.assignable(inList: task?.listID ?? "", model: model)
        var views: [NSView] = []
        for person in people {
            views.append(row(person.id, person.name, on: task?.assigneeID == person.id, palette: palette, member: person.member))
        }
        for offer in Agents.offers(inList: task?.listID ?? "", model: model)?.offers ?? [] {
            let button = AssignRow(model: model, userID: nil, name: offer.title, on: false, palette: palette, adds: true)
            button.target = self
            button.action = #selector(pickOffer(_:))
            offers.append((offer, button))
            views.append(button)
        }
        if task?.assigneeID != nil {
            views.append(row(nil, String(localized: "Unassign"), on: false, palette: palette))
        }
        if people.count == 1 {
            let hint = NSTextField(wrappingLabelWithString: String(localized: "Share the list to assign others"))
            hint.font = palette.font(12)
            hint.textColor = palette.fgSecondary
            let share = NSButton(title: String(localized: "Share…"), target: nil, action: Selector(("shareList:")))
            share.isBordered = false
            share.attributedTitle = NSAttributedString(string: share.title, attributes: [.font: palette.font(13, .semibold), .foregroundColor: palette.link])
            let box = NSStackView(views: [hint, share])
            box.orientation = .vertical
            box.alignment = .leading
            box.spacing = 4
            box.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 6, right: 8)
            views.append(box)
        }
        stack.setViews(views, in: .top)
        for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true }
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        stack.wantsLayer = true
        stack.layer?.backgroundColor = palette.bgRaised.cgColor
        view = stack
    }

    func row(_ id: String?, _ name: String, on: Bool, palette: Palette, member: MemberName? = nil) -> NSView {
        let button = AssignRow(model: model, userID: id, name: name, on: on, palette: palette, member: member)
        button.target = self
        button.action = #selector(pick(_:))
        rows.append((id, button))
        return button
    }

    @objc func pick(_ sender: NSButton) {
        guard let row = rows.first(where: { $0.button === sender }) else { return }
        let (id, assignee) = (taskID, row.id)
        model.perform { try await $0.updateTask(id) { $0.assigneeID = assignee } }
        Self.shown?.close()
    }
}

extension AssignPopover {
    /// Add Robin…, or Add an Agent…, in a list with no agents.
    @objc func pickOffer(_ sender: NSButton) {
        guard let offer = offers.first(where: { $0.button === sender })?.offer, let task = model.task(taskID) else { return }
        Self.shown?.close()
        Agents.pick(offer, inList: task.listID, then: .assign([taskID]), model: model)
    }
}

/// A person in the Assign popover: avatar, name, a check when it's them.
final class AssignRow: NSButton {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var hoverFill: NSColor = .clear

    /// `member`: the name as drawn (an agent's with whose it is after it, dimmer).
    init(model: AppModel, userID: String?, name: String, on: Bool, palette: Palette, member: MemberName? = nil, adds: Bool = false) {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        hoverFill = palette.bgBase
        let label = NSTextField(labelWithString: name)
        label.font = palette.font(13)
        label.textColor = adds ? palette.fgSecondary : userID == nil ? palette.fgDanger : palette.fgPrimary
        if let member { label.attributedStringValue = member.attributed(font: palette.font(13), color: palette.fgPrimary, ownerColor: palette.fgSecondary) }
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = []
        if let userID {
            let avatar = AvatarView(model: model, size: 24)
            avatar.userID = userID
            views.append(avatar)
        }
        if adds {
            // An agent to add: + where a picture would be.
            let plus = NSImageView(image: NSImage.icon("plus", side: 16) ?? NSImage())
            plus.contentTintColor = palette.fgSecondary
            plus.widthAnchor.constraint(equalToConstant: 24).isActive = true
            views.append(plus)
        }
        views.append(label)
        let check = NSImageView(image: NSImage.icon("checkmark", on ? "Assigned" : nil) ?? NSImage())
        check.contentTintColor = palette.buttons
        check.isHidden = !on
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: views + [spacer, check])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: AssignPopover.rowHeight),
        ])
        setAccessibilityLabel(member?.spoken ?? name)
        state = on ? .on : .off
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        hoverFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

extension NSMenuItem {
    /// A destructive item (Delete) in the theme's danger colour.
    func drawnAsDanger(_ palette: Palette) -> NSMenuItem {
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: palette.fgDanger, .font: NSFont.menuFont(ofSize: 0)])
        return self
    }
}

/// The detail pane's title: its #tags are links where they are (the theme's colour, a
/// pointing hand, a click searches the tag), as in the rows. Anywhere else a click edits.
/// No row of tags under it: tags live in the text they're in.
final class DetailTitleField: NSTextField {
    var onTag: ((String) -> Void)?

    /// Where the tags are, in this field's own coordinates (none while it's being edited).
    var tagRects: [(tag: String, rect: NSRect)] {
        guard currentEditor() == nil, let superview else { return [] }
        return Hashtags.rects(in: self).map { ($0.tag, convert($0.rect, from: superview)) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for t in tagRects { addCursorRect(t.rect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = tagRects.first(where: { $0.rect.contains(point) }) {
            onTag?(hit.tag)
            return
        }
        super.mouseDown(with: event)
    }

    override func layout() {
        super.layout()
        window?.invalidateCursorRects(for: self)
    }
}
