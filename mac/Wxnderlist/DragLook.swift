import AppKit

/// How dragged to-dos look over each place they can go.
///
/// - Over the list (reordering): each row's own picture, card and all, held where it was
///   grabbed. Several rows keep their places around the pointer.
/// - Over the sidebar (moving to a list): a compact card per to-do, its checkbox and title on
///   one line, about a sidebar row's height, hanging from the pointer; several are a neat
///   stack, a step apart, the pointer's count badge saying how many.
///
/// One object the whole way: the list (the drag's source) owns the look, and sets it on every
/// move (left alone, AppKit shrinks the items to nothing between the list and the sidebar,
/// where neither takes the drag). Each to-do keeps one frame for the whole drag, big enough for
/// both looks (`Morph`). Crossing into the sidebar or back morphs each row into its card (or
/// back) over `morphDuration`, its box easing in size and place, row and card fading across. The look changes
/// only once the pointer is clearly over the other side (`nextPlace`). The sidebar and the list never restyle these items themselves (left to
/// AppKit, the sidebar draws each from a sidebar cell, a thin strip with the title tiny in it).
enum DragLook {
    enum Place: Equatable { case list, sidebar }

    /// How far past the sidebar's edge the pointer goes before the look changes (either way).
    static let crossing: CGFloat = 14

    /// The look after the pointer moves to `pointerX` (window coordinates), with the sidebar's
    /// right edge at `sidebarEdge` (nil: no sidebar showing). Within `crossing` of the edge the
    /// look stays as it was, so wobbling along the edge doesn't flip it.
    static func nextPlace(_ current: Place, pointerX: CGFloat, sidebarEdge: CGFloat?) -> Place {
        guard let edge = sidebarEdge else { return .list }
        if pointerX < edge - crossing { return .sidebar }
        if pointerX > edge + crossing { return .list }
        return current
    }

    /// How long lifted rows take to catch up with the pointer.
    static let liftDuration: TimeInterval = 0.2
    /// How long they're drawn both ways as the drag's own pictures take over.
    static let liftOverlap: TimeInterval = 0.03

    /// How far the rows are from their place, `elapsed` seconds after the drag began, when the
    /// pointer is `moved` from where it was pressed. A drag begins only once the pointer has moved
    /// a little, and shows a few frames later: drawn at the pointer at once, the rows would jump
    /// there. They leave their place softly instead, and are at the pointer after `liftDuration`.
    static func lifted(_ moved: CGVector, elapsed: TimeInterval) -> CGVector {
        let share = eased(CGFloat(elapsed / liftDuration))
        return CGVector(dx: moved.dx * share, dy: moved.dy * share)
    }

    /// Whether the pointer, `step` points on after `elapsed` seconds, moves too fast for something
    /// drawn a frame later to stay hidden under the drag's picture (a few points a frame).
    static func isQuick(step: CGFloat, elapsed: TimeInterval) -> Bool {
        step > 1 && step / CGFloat(max(elapsed, 1.0 / 240)) > 240
    }

    /// Whether AppKit draws a drag's pictures where they're put. macOS 26 hangs them from the pointer by
    /// their left edge instead, so the rows would show twice: there, the window draws them the whole way.
    /// (WX_DRAG_IN_WINDOW=1 tries that on a newer macOS.)
    static let systemPlacesPictures: Bool = {
        if ProcessInfo.processInfo.environment["WX_DRAG_IN_WINDOW"] == "1" { return false }
        if #available(macOS 27, *) { return true }
        return false
    }()

    /// Who draws the dragged rows, `elapsed` seconds after the drag began: the drag's own pictures
    /// (empty otherwise), the list's window, or both. Lifting, the window; then the drag, with the
    /// window's right under them unless the pointer is `quick`. Where AppKit doesn't put its pictures
    /// where they belong (`systemPlaces`), always and only the window.
    static func drawnBy(elapsed: TimeInterval, quick: Bool, systemPlaces: Bool) -> (drag: Bool, window: Bool) {
        guard systemPlaces else { return (false, true) }
        if elapsed < liftDuration { return (false, true) }
        return (true, elapsed < liftDuration + liftOverlap || !quick)
    }

    /// How long dropped rows take from where they were let go to their place in the list.
    static let landDuration: TimeInterval = 0.16
    /// With Reduce Motion they're at their place at once, and there this long: until the list has drawn its rows.
    static let landHold: TimeInterval = 0.05

    /// How far a dropped row is from where its drag began, `elapsed` seconds after it was let go
    /// `from` there, on its way to `to`. It sets off at the pace of the hand and slows into its
    /// place, never past it.
    static func landed(from: CGVector, to: CGVector, elapsed: TimeInterval, reduced: Bool) -> CGVector {
        let left = reduced ? 0 : 1 - min(max(CGFloat(elapsed / landDuration), 0), 1)
        return CGVector(dx: to.dx + (from.dx - to.dx) * left * left, dy: to.dy + (from.dy - to.dy) * left * left)
    }

    /// How long the row takes to become its card, or back.
    static let morphDuration: TimeInterval = 0.16

    /// The morph's progress (0: the row, 1: the card) after `elapsed` seconds heading for `place`.
    static func step(_ progress: CGFloat, toward place: Place, elapsed: TimeInterval) -> CGFloat {
        let delta = CGFloat(elapsed / morphDuration)
        return place == .sidebar ? min(1, progress + delta) : max(0, progress - delta)
    }

    /// Eased in and out (smoothstep), so the morph starts and lands softly.
    static func eased(_ t: CGFloat) -> CGFloat {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One dragged to-do's two looks within one frame. Rects are in the list's (flipped)
    /// coordinates as the drag began: `frame` holds both, `row` and `card` are inside it
    /// (relative to its top left). `card` is the card itself, without its shadow's room.
    struct Morph {
        let frame: NSRect
        let row: NSRect
        let card: NSRect
        let rowImage: NSImage
        let cardImage: NSImage

        /// The frame for both looks: `rowFrame` (the row as the drag began) and the card's
        /// picture at `cardFrame` (card and shadow room, `compactFrame` at the start).
        init(rowFrame: NSRect, rowImage: NSImage, cardFrame: NSRect, cardImage: NSImage) {
            let union = rowFrame.union(cardFrame)
            frame = union
            row = rowFrame.offsetBy(dx: -union.minX, dy: -union.minY)
            card = cardFrame.offsetBy(dx: -union.minX, dy: -union.minY).insetBy(dx: shadowRoom, dy: shadowRoom)
            self.rowImage = rowImage
            self.cardImage = cardImage
        }

        /// The box at `progress`: the row's, easing to the card's.
        func box(_ progress: CGFloat) -> NSRect {
            let e = eased(progress)
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
            return NSRect(x: mix(row.minX, card.minX), y: mix(row.minY, card.minY),
                          width: mix(row.width, card.width), height: mix(row.height, card.height))
        }

        /// Where the item goes once the pointer has moved this far from where the drag began:
        /// one frame for every step of the morph. (AppKit eases each change of an item's frame
        /// over a few frames, stretching the picture meanwhile: a box that changed size with
        /// every step would show its row and card stretched.)
        func frame(moved: CGVector) -> NSRect { frame.offsetBy(dx: moved.dx, dy: moved.dy) }

        /// The room a turn needs: both looks from the frame's top left, the new row where the old one was.
        func room(_ turn: Turn) -> NSSize {
            NSSize(width: max(frame.width, row.minX + turn.row.size.width), height: max(frame.height, row.minY + turn.row.size.height))
        }

        /// The picture at `progress` on its way to being another row: its box eases to that row's size,
        /// the new look comes in over the old one, which goes once it's covered. Nothing is stretched,
        /// and there's always one of the two in full.
        func picture(_ progress: CGFloat, turning turn: Turn, palette: Palette) -> NSImage {
            let e = eased(turn.share), from = box(progress), old = picture(progress, palette: palette)
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
            let to = NSRect(origin: row.origin, size: turn.row.size), size = frame.size
            let box = NSRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY), width: mix(from.width, to.width), height: mix(from.height, to.height))
            return NSImage(size: room(turn), flipped: true) { _ in
                NSBezierPath(roundedRect: box, xRadius: compactRadius, yRadius: compactRadius).addClip()
                if e < 1 {
                    old.draw(in: NSRect(x: box.minX - from.minX, y: box.midY - from.midY, width: size.width, height: size.height),
                             from: .zero, operation: .sourceOver, fraction: min(1, 2 - 2 * e), respectFlipped: true, hints: nil)
                }
                turn.row.draw(in: NSRect(x: box.minX, y: box.midY - to.height / 2, width: to.width, height: to.height),
                              from: .zero, operation: .sourceOver, fraction: min(1, 2 * e), respectFlipped: true, hints: nil)
                return true
            }
        }

        /// The picture at `progress`, the size of `frame`, the box in its place inside. Nothing
        /// is stretched: the row and the card each slide with the box (their left edges and
        /// middles on its own), clipped to it, the row fading out over the first half and the
        /// card in over the second; the card's colour and shadow grow in with it. At 0 it is the
        /// row's picture; at 1, the card's.
        func picture(_ progress: CGFloat, palette: Palette) -> NSImage {
            let e = eased(progress)
            let box = box(progress)
            let rowImage = rowImage, cardImage = cardImage, row = row, card = card
            let fill = palette.bgRaised
            return NSImage(size: frame.size, flipped: true) { _ in
                if e == 0 {
                    rowImage.draw(in: row, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    return true
                }
                let path = NSBezierPath(roundedRect: box, xRadius: compactRadius, yRadius: compactRadius)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.28 * e)
                shadow.shadowBlurRadius = 8
                shadow.shadowOffset = NSSize(width: 0, height: -2)
                shadow.set()
                fill.withAlphaComponent(fill.alphaComponent * e).setFill()
                path.fill()
                NSGraphicsContext.restoreGraphicsState()
                let rowAlpha = max(0, 1 - 2 * e), cardAlpha = max(0, 2 * e - 1)
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                if rowAlpha > 0 {
                    let at = NSRect(x: box.minX, y: box.midY - row.height / 2, width: row.width, height: row.height)
                    rowImage.draw(in: at, from: .zero, operation: .sourceOver, fraction: rowAlpha, respectFlipped: true, hints: nil)
                }
                if cardAlpha > 0 {
                    // The card's picture has its shadow's room around the card.
                    let at = NSRect(x: box.minX - shadowRoom, y: box.midY - card.height / 2 - shadowRoom,
                                    width: card.width + 2 * shadowRoom, height: card.height + 2 * shadowRoom)
                    cardImage.draw(in: at, from: .zero, operation: .sourceOver, fraction: cardAlpha, respectFlipped: true, hints: nil)
                }
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
        }
    }

    /// A dropped to-do turning into the row it lands in, where that looks different from what was dragged:
    /// `share` of the way there (0 to 1).
    struct Turn {
        let row: NSImage
        let share: CGFloat
    }

    /// The compact card (without the room around it for its shadow).
    static let compactHeight: CGFloat = 34
    static let compactMinWidth: CGFloat = 140
    static let compactMaxWidth: CGFloat = 260
    static let compactRadius: CGFloat = 10
    static let checkboxSide: CGFloat = 14
    /// Inside the card: before the checkbox, between it and the title, after the title.
    static let leading: CGFloat = 12, gap: CGFloat = 9, trailing: CGFloat = 14
    /// Room around a compact card's picture for its shadow.
    static let shadowRoom: CGFloat = 10
    /// How far into the card the pointer holds it: on the checkbox, as a hand would.
    static let hold: CGFloat = leading + checkboxSide / 2
    /// Each further to-do in the stack sits this much behind (right and down); past the
    /// third, they're behind the third (the badge counts them).
    static let stackStep: CGFloat = 5
    static let stackShown = 3

    /// One width for every card in a stack: the widest title's, so the cards behind line up
    /// with the one in front (within the bounds).
    static func stackWidth(titleWidths: [CGFloat]) -> CGFloat {
        compactSize(titleWidth: titleWidths.max() ?? 0).width
    }

    /// The compact card's size for a title this wide, its width within the bounds.
    static func compactSize(titleWidth: CGFloat) -> NSSize {
        let width = leading + checkboxSide + gap + ceil(titleWidth) + trailing
        return NSSize(width: min(max(width, compactMinWidth), compactMaxWidth), height: compactHeight)
    }

    /// Where a compact card's picture (card and shadow room) goes, in the destination view's
    /// coordinates: the pointer on its checkbox, halfway down; the `index`th dragged to-do
    /// (0: the first) a step further behind for each before it, up to the third.
    static func compactFrame(index: Int, cardSize: NSSize, pointer: NSPoint, flipped: Bool) -> NSRect {
        let step = CGFloat(min(max(index, 0), stackShown - 1)) * stackStep
        let x = pointer.x - hold - shadowRoom + step
        // Down is +y in a flipped view (the sidebar), -y otherwise.
        let y = flipped ? pointer.y - cardSize.height / 2 - shadowRoom + step
                        : pointer.y - cardSize.height / 2 - shadowRoom - step
        return NSRect(x: x, y: y, width: cardSize.width + 2 * shadowRoom, height: cardSize.height + 2 * shadowRoom)
    }

    /// A title's width in the compact card.
    static func titleWidth(_ title: String, palette: Palette) -> CGFloat {
        NSAttributedString(string: title, attributes: [.font: palette.font(13)]).size().width
    }

    /// Gives each dragged to-do (`.wxTasks`) its compact card, stacked under the pointer
    /// (`pointer` in the coordinates of the view the items are enumerated for). `enumerate`
    /// walks the drag's items: a session's (from the list) or a dragging info's (the sidebar).
    @MainActor static func applyCompact(pointer: NSPoint, flipped: Bool, palette: Palette, cache: inout [String: NSImage],
                                        enumerate: (@escaping (NSDraggingItem) -> Void) -> Void) {
        var titles: [String: String] = [:]
        enumerate { item in
            guard let board = item.item as? NSPasteboardItem, let id = board.string(forType: .wxTasks) else { return }
            titles[id] = board.string(forType: .string) ?? ""
        }
        let width = stackWidth(titleWidths: titles.values.map { titleWidth($0, palette: palette) })
        for (id, title) in titles where cache[id] == nil || cache[id]!.size.width != width + 2 * shadowRoom {
            cache[id] = compactPicture(title: title, palette: palette, width: width)
        }
        let pictures = cache
        var index = 0
        enumerate { item in
            guard let id = (item.item as? NSPasteboardItem)?.string(forType: .wxTasks), let picture = pictures[id] else { return }
            item.setDraggingFrame(compactFrame(index: index, cardSize: NSSize(width: width, height: compactHeight), pointer: pointer, flipped: flipped), contents: picture)
            index += 1
        }
    }

    /// A to-do's compact card, drawn in the theme's colours: the row's card colour, an empty
    /// checkbox, the title on one line (cut short with … when it's long), a soft shadow.
    static func compactPicture(title: String, palette: Palette, width: CGFloat? = nil) -> NSImage {
        let font = palette.font(13)
        let text = NSAttributedString(string: title.isEmpty ? " " : title, attributes: [.font: font, .foregroundColor: palette.fgPrimary])
        let card = NSSize(width: width ?? compactSize(titleWidth: text.size().width).width, height: compactHeight)
        let size = NSSize(width: card.width + 2 * shadowRoom, height: card.height + 2 * shadowRoom)
        return NSImage(size: size, flipped: false) { _ in
            let rect = NSRect(x: shadowRoom, y: shadowRoom, width: card.width, height: card.height)
            let path = NSBezierPath(roundedRect: rect, xRadius: compactRadius, yRadius: compactRadius)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
            palette.bgRaised.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            let box = NSRect(x: rect.minX + leading, y: rect.midY - checkboxSide / 2, width: checkboxSide, height: checkboxSide)
            palette.fillBase.setFill()
            NSBezierPath(roundedRect: box, xRadius: checkboxSide * 7 / 24, yRadius: checkboxSide * 7 / 24).fill()
            let textX = box.maxX + gap
            let line = ceil(font.ascender - font.descender)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let shown = NSMutableAttributedString(attributedString: text)
            shown.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: shown.length))
            shown.draw(with: NSRect(x: textX, y: rect.midY - line / 2, width: rect.maxX - trailing - textX, height: line),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }
}
