import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Dragged to-dos over the sidebar are compact cards sized for it, stacked under the pointer;
/// back over the list, each row's own picture where the pointer took it (by default AppKit draws
/// each from a sidebar cell: a thin strip with a tiny title).
@MainActor @Suite struct DragLookTests {
    let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)

    @Test func aCompactCardFitsItsTitleWithinBounds() {
        // A short title still makes a card you can see; a long one stops at the most and is cut short.
        #expect(DragLook.compactSize(titleWidth: 10) == NSSize(width: DragLook.compactMinWidth, height: DragLook.compactHeight))
        #expect(DragLook.compactSize(titleWidth: 2000) == NSSize(width: DragLook.compactMaxWidth, height: DragLook.compactHeight))
        let middle = DragLook.compactSize(titleWidth: 120)
        #expect(middle.width == DragLook.leading + DragLook.checkboxSide + DragLook.gap + 120 + DragLook.trailing)
        // About a sidebar row's height, never the list row's thin sliver or its full card.
        #expect(DragLook.compactHeight >= 28 && DragLook.compactHeight <= 40)
    }

    @Test func aStackIsOneWidthTheWidestTitles() {
        #expect(DragLook.stackWidth(titleWidths: [40, 120, 80]) == DragLook.compactSize(titleWidth: 120).width)
        #expect(DragLook.stackWidth(titleWidths: []) == DragLook.compactMinWidth)
        #expect(DragLook.stackWidth(titleWidths: [5000]) == DragLook.compactMaxWidth)
    }

    @Test func thePointerHoldsTheCardOnItsCheckbox() {
        let card = NSSize(width: 200, height: DragLook.compactHeight)
        let pointer = NSPoint(x: 100, y: 300)
        for flipped in [true, false] {
            let frame = DragLook.compactFrame(index: 0, cardSize: card, pointer: pointer, flipped: flipped)
            // The picture is the card and room for its shadow all round.
            #expect(frame.size == NSSize(width: 200 + 2 * DragLook.shadowRoom, height: DragLook.compactHeight + 2 * DragLook.shadowRoom))
            let cardRect = frame.insetBy(dx: DragLook.shadowRoom, dy: DragLook.shadowRoom)
            #expect(cardRect.minX + DragLook.hold == pointer.x)
            #expect(cardRect.midY == pointer.y)
        }
    }

    @Test func severalToDosStackAStepApartUpToThree() {
        let card = NSSize(width: 200, height: DragLook.compactHeight)
        let pointer = NSPoint(x: 100, y: 300)
        let frames = (0..<6).map { DragLook.compactFrame(index: $0, cardSize: card, pointer: pointer, flipped: true) }
        // Each further one a step right and down (down is +y in the flipped sidebar)…
        #expect(frames[1].minX - frames[0].minX == DragLook.stackStep && frames[1].minY - frames[0].minY == DragLook.stackStep)
        #expect(frames[2].minX - frames[1].minX == DragLook.stackStep)
        // …and past the third, behind the third (the pointer's badge counts them).
        #expect(frames[3] == frames[2] && frames[5] == frames[2])
        // Down is -y where the view isn't flipped.
        let unflipped = DragLook.compactFrame(index: 1, cardSize: card, pointer: pointer, flipped: false)
        #expect(unflipped.minY - DragLook.compactFrame(index: 0, cardSize: card, pointer: pointer, flipped: false).minY == -DragLook.stackStep)
    }

    @Test func theCompactPictureIsDrawnAtItsSize() throws {
        let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)
        let picture = DragLook.compactPicture(title: "In-app purchase for the tip jar #ios", palette: palette)
        let card = DragLook.compactSize(titleWidth: NSAttributedString(string: "In-app purchase for the tip jar #ios", attributes: [.font: palette.font(13)]).size().width)
        #expect(picture.size == NSSize(width: card.width + 2 * DragLook.shadowRoom, height: card.height + 2 * DragLook.shadowRoom))
        // Drawn: the card fills most of the picture (not a blank or a sliver).
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(picture.size.width), pixelsHigh: Int(picture.size.height),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        picture.draw(in: NSRect(origin: .zero, size: picture.size))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: picture.size)
        image.addRepresentation(rep)
        let cardShare = (card.width * card.height) / (picture.size.width * picture.size.height)
        #expect(TaskListViewController.drawnShare(image) >= cardShare * 0.95)
    }

    // MARK: Crossing between the list and the sidebar: one object, morphing

    /// The look changes only once the pointer is clearly over the other side: wobbling along
    /// the sidebar's edge doesn't flip it back and forth.
    @Test func theLookChangesOnlyClearlyPastTheEdge() {
        let edge: CGFloat = 248, c = DragLook.crossing
        #expect(DragLook.nextPlace(.list, pointerX: edge - c + 1, sidebarEdge: edge) == .list)
        #expect(DragLook.nextPlace(.list, pointerX: edge - c - 1, sidebarEdge: edge) == .sidebar)
        #expect(DragLook.nextPlace(.sidebar, pointerX: edge + c - 1, sidebarEdge: edge) == .sidebar)
        #expect(DragLook.nextPlace(.sidebar, pointerX: edge + c + 1, sidebarEdge: edge) == .list)
        // Back and forth across the edge itself: it holds whichever look it had.
        var place = DragLook.Place.list
        for x: CGFloat in [edge - 4, edge + 4, edge - 8, edge + 8, edge] { place = DragLook.nextPlace(place, pointerX: x, sidebarEdge: edge) }
        #expect(place == .list)
        // No sidebar showing: always the rows.
        #expect(DragLook.nextPlace(.sidebar, pointerX: 0, sidebarEdge: nil) == .list)
    }

    /// A slim row (red) landing as a wider, taller one (blue): from the one to the other, no gap in between.
    @Test func aRowTurnsIntoTheOneItLandsIn() throws {
        let m = morph()
        let blue = NSImage(size: NSSize(width: 640, height: 60), flipped: false) { r in NSColor.blue.setFill(); r.fill(); return true }
        func at(_ share: CGFloat) throws -> (NSPoint) -> NSColor { try pixels(m.picture(0, turning: .init(row: blue, share: share), palette: palette)) }
        let middle = NSPoint(x: m.row.minX + 280, y: m.row.minY + 22), farRight = NSPoint(x: m.row.minX + 630, y: m.row.minY + 30)
        #expect(isRed(try at(0)(middle)))
        #expect(try at(0)(farRight).alphaComponent < 0.05)
        for share in stride(from: 0.0, through: 1, by: 0.1) { #expect(try at(share)(middle).alphaComponent > 0.95, "\(share)") }
        let end = try at(1)
        for point in [middle, farRight] { #expect((end(point).usingColorSpace(.deviceRGB)?.blueComponent ?? 0) > 0.9) }
    }

    /// The morph takes `morphDuration` either way, stops at its ends, eases in and out, and
    /// turns back from wherever it is.
    @Test func theMorphTakesItsTimeAndTurnsBackMidway() {
        let d = DragLook.morphDuration
        #expect(DragLook.step(0, toward: .sidebar, elapsed: d / 2) == 0.5)
        #expect(DragLook.step(0.5, toward: .sidebar, elapsed: d) == 1)
        #expect(DragLook.step(0.5, toward: .list, elapsed: d / 4) == 0.25)
        #expect(DragLook.step(0.25, toward: .list, elapsed: d) == 0)
        #expect(DragLook.eased(0) == 0 && DragLook.eased(1) == 1 && DragLook.eased(0.5) == 0.5)
        #expect(DragLook.eased(0.1) < 0.1 && DragLook.eased(0.9) > 0.9)
        #expect(d >= 0.1 && d <= 0.25)
    }

    /// A to-do two rows below the one grabbed, morphing: the row and the stacked card share one
    /// frame for the whole drag (AppKit stretched a picture whose frame changed), and the box
    /// eases from one to the other.
    func morph(rowColor: NSColor = .red) -> DragLook.Morph {
        let rowFrame = NSRect(x: 0, y: 300, width: 560, height: 44)
        let row = NSImage(size: rowFrame.size, flipped: false) { r in rowColor.setFill(); r.fill(); return true }
        let card = NSSize(width: 200, height: DragLook.compactHeight)
        let cardFrame = DragLook.compactFrame(index: 1, cardSize: card, pointer: NSPoint(x: 60, y: 222), flipped: true)
        return DragLook.Morph(rowFrame: rowFrame, rowImage: row, cardFrame: cardFrame, cardImage: DragLook.compactPicture(title: "Eggs", palette: palette, width: card.width))
    }

    @Test func rowAndCardShareOneFrameAndTheBoxEasesBetween() {
        let m = morph()
        let cardFrame = DragLook.compactFrame(index: 1, cardSize: NSSize(width: 200, height: DragLook.compactHeight), pointer: NSPoint(x: 60, y: 222), flipped: true)
        #expect(m.frame == NSRect(x: 0, y: 300, width: 560, height: 44).union(cardFrame))
        #expect(m.box(0) == m.row)
        #expect(m.box(1) == m.card)
        #expect(m.card.size == NSSize(width: 200, height: DragLook.compactHeight))
        let half = m.box(0.5)
        #expect(abs(half.width - (m.row.width + m.card.width) / 2) < 0.001)
        #expect(abs(half.midY - (m.row.midY + m.card.midY) / 2) < 0.001)
        // Wherever the pointer goes, both looks are in the same place: moved with it.
        #expect(m.frame(moved: CGVector(dx: -300, dy: 40)) == m.frame.offsetBy(dx: -300, dy: 40))
    }

    /// The picture is the frame's size at every step: at 0 the row where it was, nothing else;
    /// at 1 the card where it goes, the row gone; midway, a box between with neither stretched.
    @Test func eachStepOfTheMorphIsDrawnInTheSameFrame() throws {
        let m = morph()
        for progress: CGFloat in [0, 0.3, 0.5, 0.7, 1] { #expect(m.picture(progress, palette: palette).size == m.frame.size) }
        let start = try pixels(m.picture(0, palette: palette))
        let end = try pixels(m.picture(1, palette: palette))
        let farRight = NSPoint(x: m.row.maxX - 10, y: m.row.midY)
        let cardMiddle = NSPoint(x: m.card.midX, y: m.card.midY)
        #expect(isRed(start(farRight)))
        #expect(!m.row.contains(cardMiddle))
        #expect(start(cardMiddle).alphaComponent < 0.05)
        #expect(end(farRight).alphaComponent < 0.05)
        #expect(end(cardMiddle).alphaComponent > 0.95 && !isRed(end(cardMiddle)))
        // Midway the box is narrower than the row: the row's far end is already gone.
        let middle = try pixels(m.picture(0.5, palette: palette))
        #expect(middle(farRight).alphaComponent < 0.05)
    }

    /// A drag shows once the pointer is well away from where it was pressed. The row leaves its
    /// place softly and catches up, never in one step: less than a third of the way in any frame.
    @Test func aLiftedRowCatchesUpWithThePointer() {
        let moved = CGVector(dx: 30, dy: -20)
        #expect(DragLook.lifted(moved, elapsed: 0) == .zero)
        #expect(DragLook.lifted(moved, elapsed: DragLook.liftDuration) == moved)
        #expect(DragLook.lifted(moved, elapsed: 5) == moved)
        var last = CGVector.zero
        for frame in 1...12 {
            let at = DragLook.lifted(moved, elapsed: Double(frame) / 60)
            #expect(at.dx >= last.dx && at.dy <= last.dy)
            #expect(at.dx - last.dx < moved.dx / 3)
            last = at
        }
        #expect(last == moved)
    }

    /// A dropped row goes from where it was let go to its place, never past it, and slows down on
    /// the way. With Reduce Motion it's there at once.
    @Test func aDroppedRowTravelsToItsPlace() {
        let from = CGVector(dx: 12, dy: -60), to = CGVector(dx: 0, dy: -46)
        func at(_ frame: Int, reduced: Bool = false) -> CGVector { DragLook.landed(from: from, to: to, elapsed: Double(frame) / 60, reduced: reduced) }
        #expect(at(0) == from)
        #expect(at(10) == to && at(300) == to)
        var last = from, step = CGFloat.infinity
        for frame in 1...10 {
            let now = at(frame)
            #expect(now.dx >= 0 && now.dy <= -46)
            let moved = hypot(now.dx - last.dx, now.dy - last.dy)
            #expect(moved <= step + 0.001)
            (last, step) = (now, moved)
        }
        #expect(at(0, reduced: true) == to)
        #expect(DragLook.landDuration <= 0.2 && DragLook.landHold < DragLook.landDuration)
    }

    /// Nothing is drawn under the drag's pictures while the pointer is quick: it would trail them.
    @Test func whatIsDrawnUnderneathHidesFromAQuickPointer() {
        #expect(!DragLook.isQuick(step: 0, elapsed: 1.0 / 120))
        #expect(!DragLook.isQuick(step: 1, elapsed: 1.0 / 120))
        #expect(DragLook.isQuick(step: 6, elapsed: 1.0 / 120))
        #expect(!DragLook.isQuick(step: 3, elapsed: 1.0 / 60) && DragLook.isQuick(step: 3, elapsed: 0))
    }

    /// On macOS 26 the drag's own pictures hang from the pointer by their left edge: they stay empty the whole
    /// way, however quick the pointer, and the window draws the rows. Never both, or a row shows twice.
    @Test func onlyTheWindowDrawsTheRowsWhereAppKitMisplacesThem() {
        for elapsed in [0, 0.1, DragLook.liftDuration, 1, 60] {
            for quick in [false, true] {
                #expect(DragLook.drawnBy(elapsed: elapsed, quick: quick, systemPlaces: false) == (false, true))
            }
        }
    }

    /// Elsewhere the window lifts them, then the drag has them; never neither.
    @Test func theDragTakesOverOnceTheRowsAreLifted() {
        let lift = DragLook.liftDuration
        #expect(DragLook.drawnBy(elapsed: 0, quick: true, systemPlaces: true) == (false, true))
        #expect(DragLook.drawnBy(elapsed: lift, quick: true, systemPlaces: true) == (true, true))
        #expect(DragLook.drawnBy(elapsed: lift + 1, quick: false, systemPlaces: true) == (true, true))
        #expect(DragLook.drawnBy(elapsed: lift + 1, quick: true, systemPlaces: true) == (true, false))
    }

    /// The picture's colour at a point (in the frame's flipped coordinates, top left first).
    func pixels(_ image: NSImage) throws -> (NSPoint) -> NSColor {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return { p in rep.colorAt(x: Int(p.x), y: Int(p.y)) ?? .clear }
    }

    func isRed(_ c: NSColor) -> Bool {
        guard let c = c.usingColorSpace(.deviceRGB) else { return false }
        return c.alphaComponent > 0.95 && c.redComponent > 0.9 && c.greenComponent < 0.1 && c.blueComponent < 0.1
    }
}
