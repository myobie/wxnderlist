import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The detail as the design measures it (`bin/mac-check shots:<prefix>` draws it), proven without a
/// window: the star's ribbon, text set at the design's line heights (in the middle of each line,
/// as on the web), and the page's paragraphs and subtask rows as TextKit lays them out.
/// Where the pieces land in the pane is bin/mac-check's check_detail_matches_latest.
@MainActor @Suite struct DetailLatestTests {
    // MARK: The star

    /// What `image` draws at `scale` pixels a point: for each pixel row (top first) the columns with ink.
    func ink(_ image: NSImage, scale: Int = 4) throws -> (width: Int, height: Int, at: (Int, Int) -> Bool) {
        let w = Int(image.size.width) * scale, h = Int(image.size.height) * scale
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        // colorAt's y is from the top.
        return (w, h, { x, y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 })
    }

    @Test func unfurlHangsFromTheTopAndKeepsEachStarsOwnCentre() throws {
        for detail in [false, true] {
            func ribbon(_ ms: Double, _ cloth: NSColor, _ star: NSColor) -> NSImage {
                let frame = ActionMotion(milliseconds: ms)
                return detail ? StarImage.detailRibbon(cloth, star: star, motion: frame)
                              : StarImage.ribbon(cloth, star: star, motion: frame)
            }
            let x = detail ? 13 : 18, y = detail ? 27 : 20
            let (_, h, early) = try ink(ribbon(49, .black, .clear))
            #expect(early(x * 4, 0))
            #expect(!early(x * 4, h - 40))
            let (_, _, delayed) = try ink(ribbon(71, .clear, .black))
            #expect(!delayed(x * 4, y * 4))
            for ms in [105.0, 143, 240] {
                let (_, _, star) = try ink(ribbon(ms, .clear, .black))
                #expect(star(x * 4, y * 4))
                #expect(!star(x * 4, (y + 8) * 4))
            }
        }
    }

    @Test func onlyAnIsolatedUpwardStarMoveWaits() throws {
        let old = ["header", "a", "b", "c", "footer"]
        let moved = ["header", "c", "a", "b", "footer"]
        let move = try #require(Motion.starMove(from: old, to: moved, key: "c"))
        #expect(move.source == 3 && move.destination == 1)
        #expect(Motion.starMove(from: old, to: old, key: "c") == nil)
        #expect(Motion.starMove(from: moved, to: old, key: "c") == nil)
        #expect(Motion.starMove(from: old, to: moved + ["d"], key: "c") == nil)
        #expect(Motion.starMove(from: old, to: ["header", "c", "b", "a", "footer"], key: "c") == nil)
    }

    @Test func compositorGetsAFullSequenceAtDisplayResolution() throws {
        guard !Motion.reduced else { return }
        let button = StarButton(frame: NSRect(origin: .zero, size: StarImage.rowColumn))
        button.image = StarImage.ribbon(.red, star: .white)
        let start = Date()
        button.animate(from: start, now: start) { StarImage.ribbon(.red, star: .white, motion: $0) }
        let animation = try #require(button.layer?.animation(forKey: "ribbon") as? CAKeyframeAnimation)
        let frames = try #require(animation.values as? [CGImage])
        try #require(frames.count == 20)
        let scale = Int(NSScreen.main?.backingScaleFactor ?? 2)
        #expect(frames.allSatisfy { $0.width == 38 * scale && $0.height == 44 * scale })
        func depth(_ frame: CGImage) throws -> Int {
            let bitmap = NSBitmapImageRep(cgImage: frame)
            return try #require((0..<frame.height).last { (bitmap.colorAt(x: 18 * scale, y: $0)?.alphaComponent ?? 0) > 0.5 })
        }
        let early = try depth(frames[3])
        // The 20 frames span ActionMotion.duration (320 ms, the checkbox's too); the star's cloth is
        // longest at 128 ms: frame 8.
        let landed = try depth(frames[8])
        #expect(early > 0 && early < 25 * scale)
        #expect(landed > 34 * scale)
        #expect(try depth(frames.last!) < landed)
    }

    @Test func reusingARowCancelsThePreviousItemsMotion() async throws {
        let title = TaskTitleLabel(labelWithString: "")
        let star = StarButton(frame: .zero)
        let plain = StarImage.plain(.gray)
        let start = Date()
        title.setTitle(NSAttributedString(string: "Done", attributes: [.strikethroughStyle: 1]), start: start)
        star.animate(from: start) { StarImage.ribbon(.red, star: .white, motion: $0) }
        title.setTitle(NSAttributedString(string: "Next"), start: nil)
        star.image = plain
        star.animate(from: nil) { StarImage.ribbon(.red, star: .white, motion: $0) }
        try await Task.sleep(for: .seconds(ActionMotion.duration + 0.05))
        #expect(title.stringValue == "Next")
        #expect(star.image === plain)
        #expect(star.layer?.animation(forKey: "ribbon") == nil)
    }

    @Test func theCheckboxLooksTheSameUnderThePointer() throws {
        for side in [18.0, 20.0] {
            let box = ThemeCheckbox(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
            box.side = side
            box.empty = .black
            box.fill = .red
            box.tick = .white
            let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
            func pixels() throws -> NSBitmapImageRep {
                let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 44, pixelsHigh: 44,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                box.draw(box.bounds)
                return bitmap
            }
            let empty = try pixels()
            box.mouseEntered(with: event)
            let hovered = try pixels()
            for x in 0..<44 {
                for y in 0..<44 { #expect(hovered.colorAt(x: x, y: y) == empty.colorAt(x: x, y: y)) }
            }
            box.state = .on
            let checked = try pixels()
            #expect(checked.colorAt(x: 22, y: 22)?.greenComponent == 1)
            #expect(checked.colorAt(x: 16, y: 22)?.greenComponent == 0)
            box.state = .off
            box.mouseExited(with: event)
            let idle = try pixels()
            #expect(idle.colorAt(x: 22, y: 22)?.redComponent == 0)
        }
    }

    @Test func theCrossAppearsAfterTheBoxAtEachSize() throws {
        for side in [18.0, 20.0] {
            let box = NSRect(x: 2, y: 2, width: side, height: side)
            for ms in [60.0, 175, 320] {
                let image = NSImage(size: NSSize(width: side + 4, height: side + 4), flipped: false) { _ in
                    ThemeCheckbox.drawChecked(in: box, fill: .clear, tick: .black, flipped: false, motion: ActionMotion(milliseconds: ms))
                    return true
                }
                let (w, h, at) = try ink(image)
                #expect(at(w / 2, h / 2) == (ms > 75))
                #expect(!at(0, 0))
            }
        }
    }

    @Test func theRibbonIsTheDesigns26By51WithItsNotchAt46() throws {
        // Drawn from WxCore's RibbonPath (the iPhone and the web draw the same outline).
        let image = StarImage.detailRibbon(.black, star: nil)
        #expect(image.size == NSSize(width: 26, height: 51))
        let (w, h, at) = try ink(image)
        let s = 4.0
        // It fills the 26 across and hangs from the top edge.
        #expect(at(w / 2, 0), "it starts at the top edge")
        #expect(at(1, Int(10 * s)) && at(w - 2, Int(10 * s)), "26 wide")
        // The bottom of the ink in a column, in points from the top.
        func bottom(_ x: Double) -> Double { Double((0..<h).last { at(Int(x * s), $0) } ?? 0) / s }
        #expect(abs(bottom(13) - 46.1) < 0.5, "the notch's apex at 46.1: \(bottom(13))")
        #expect(bottom(2) > 49 && bottom(24) > 49, "the tails reach past 49: \(bottom(2)) \(bottom(24))")
        #expect(bottom(2) < 51 && bottom(24) < 51)
        // Its top corners are rounded 1.6: the very corner pixel has no ink.
        #expect(!at(0, 0) && !at(w - 1, 0))
    }

    @Test func theRibbonsStarIsTheRowsCentred27Down() throws {
        let (w, h, at) = try ink(StarImage.detailRibbonStar(.black))
        let s = 4.0
        let columns = (0..<w).filter { x in (0..<h).contains { at(x, $0) } }
        let rows = (0..<h).filter { y in (0..<w).contains { at($0, y) } }
        let width = Double(columns.last! - columns.first! + 1) / s
        // Its points are 12 apart, and its line goes round the outside.
        #expect(abs(width - (12 + RibbonPath.starStroke)) < 0.6, "the star is \(width) wide")
        #expect(abs(Double(columns.first! + columns.last! + 1) / 2 / s - 13) < 0.3, "centred across the ribbon")
        #expect(abs(Double(rows.first! + rows.last! + 1) / 2 / s - 27) < 0.5, "centred 27 down")
    }

    @Test func thePlainStarIs24Square16FromTheTop() throws {
        let image = StarImage.detailPlain(.black)
        #expect(image.size == NSSize(width: 26, height: 51))
        // Drawn: rows with ink start at about 16 + the star's top point (2.8 of 24) and end above 16 + 24.
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 26, pixelsHigh: 51, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 26, height: 51))
        NSGraphicsContext.restoreGraphicsState()
        let inked = (0..<51).filter { y in (0..<26).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } }
        let top = try #require(inked.first), bottom = try #require(inked.last)
        #expect(abs(top - 18) <= 1, "the star's top at \(top)")
        #expect(abs(bottom - 36) <= 1, "the star's bottom at \(bottom)")
        // At the canvas's right edge (the 24 button's place): its 24 box from 2 to 26, the star's points 2.9 and 21.1 in.
        let columns = (0..<26).filter { x in (0..<51).contains { y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } }
        #expect(abs(Double(columns.first!) - 4.9) <= 1 && abs(Double(columns.last! + 1) - 23.1) <= 1, "the star's columns: \(columns)")
    }

    // MARK: Line heights

    /// One line of `attributes`' text: its line fragment, and the middle of its glyphs (between
    /// the baseline's ascender and descender, as CSS centres a line).
    func line(_ attributes: [NSAttributedString.Key: Any]) -> (fragment: NSRect, middle: CGFloat) {
        let storage = NSTextStorage(string: "Hxg", attributes: attributes)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 500, height: 500))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let fragment = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let font = attributes[.font] as! NSFont
        let baseline = layout.location(forGlyphAt: 0).y
        return (fragment, fragment.minY + baseline - (font.ascender + font.descender) / 2)
    }

    @Test(arguments: [(18.0, NSFont.Weight.bold, 24.0), (14, .regular, 21), (13.5, .regular, 19), (11, .regular, 14), (17, .bold, 22), (15, .bold, 20)])
    func textSitsInTheMiddleOfItsLine(size: Double, weight: NSFont.Weight, height: Double) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let (fragment, middle) = line(DetailLayout.attributes(font, line: height, color: .black))
        #expect(abs(Double(fragment.height) - height) < 0.01, "\(size)/\(height): line \(fragment)")
        #expect(abs(middle - fragment.midY) <= 0.75, "\(size)/\(height): middle \(middle), line \(fragment)")
    }

    // MARK: The page

    @Test func paragraphsAreTheDesigns() {
        typealias Info = PageEditor.ParagraphInfo
        let text = PageEditor.paragraphStyle(.text())
        #expect(text.minimumLineHeight == 21 && text.maximumLineHeight == 21)
        #expect(text.paragraphSpacingBefore == 4 && text.paragraphSpacing == 4)
        #expect(text.firstLineHeadIndent == 7 && text.tailIndent == -2)
        let heading = PageEditor.paragraphStyle(.text(.heading))
        #expect(heading.minimumLineHeight == 22 && heading.paragraphSpacingBefore == 12)
        let sub = PageEditor.paragraphStyle(.text(.subheading))
        #expect(sub.minimumLineHeight == 20 && sub.paragraphSpacingBefore == 10)
        for style in [PageBlock.Style.bullet, .number] {
            let list = PageEditor.paragraphStyle(.text(style))
            #expect(list.headIndent == 29 && list.paragraphSpacingBefore == 2 && list.paragraphSpacing == 2)
        }
        let quote = PageEditor.paragraphStyle(.text(.quote))
        #expect(quote.headIndent == CGFloat(22), "\(quote)")
        let row = PageEditor.paragraphStyle(Info.subtask(ref: "x"))
        #expect(row.minimumLineHeight == 22)
        // A row's title 41 into its row, which starts 3 left of the writing's container.
        #expect(row.headIndent == CGFloat(38), "\(row)")
    }

    /// The page's lines as the editor sets them.
    func page(_ lines: [(String, PageEditor.ParagraphInfo)]) -> (PageLayoutManager, NSTextStorage, NSTextContainer) {
        let storage = NSTextStorage()
        let layout = PageLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 300, height: 2000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        for (i, (text, info)) in lines.enumerated() {
            let font = NSFont.systemFont(ofSize: 14)
            let style = PageEditor.paragraphStyle(info)
            storage.append(NSAttributedString(string: text + (i == lines.count - 1 ? "" : "\n"), attributes: [
                .font: font, .paragraphStyle: style, .baselineOffset: DetailLayout.baselineOffset(font, line: PageEditor.lineHeight(info)),
            ]))
        }
        layout.ensureLayout(for: container)
        return (layout, storage, container)
    }

    func ranges(_ storage: NSTextStorage) -> [(NSRange, NSRange)] {
        var out: [(NSRange, NSRange)] = []
        (storage.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: storage.length), options: [.byParagraphs, .substringNotRequired]) { _, r, e, _ in out.append((r, e)) }
        return out
    }

    @Test func subtasksAreSetLikeListItems() throws {
        // Subtasks have no background and are spaced as a list is. Their lines are 22, 4 apart
        // (2 below one, 2 above the next), as two list items are; 6 from the writing around them.
        let (layout, storage, container) = page([("Intro", .text()), ("One", .subtask(ref: "a")), ("Two", .subtask(ref: "b")), ("After", .text())])
        let lines = ranges(storage)
        func used(_ i: Int) -> NSRect { layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: lines[i].0.location), effectiveRange: nil) }
        #expect(used(1).height == 22 && used(2).height == 22)
        #expect(used(2).minY - used(1).maxY == 4)
        #expect(used(1).minY - used(0).maxY == 6 && used(3).minY - used(2).maxY == 6)
        let (bullets, bulletStorage, _) = page([("Intro", .text()), ("One", .text(.bullet)), ("Two", .text(.bullet)), ("After", .text())])
        let b = ranges(bulletStorage).map { bullets.lineFragmentUsedRect(forGlyphAt: bullets.glyphIndexForCharacter(at: $0.0.location), effectiveRange: nil) }
        #expect(b[2].minY - b[1].maxY == 4 && b[1].minY - b[0].maxY == 6, "a list the same: \(b)")
        // Their rows (only the selection ring draws there) touch, 2 past the line.
        let one = try #require(layout.subtaskRowBox(range: lines[1].0, enclosing: lines[1].1))
        let two = try #require(layout.subtaskRowBox(range: lines[2].0, enclosing: lines[2].1))
        #expect(one.height == 26 && two.minY == one.maxY)
        #expect(one.minX == -3 && one.width == container.size.width + 6)
    }

    @Test func marksShareAColumnAndWordsAnother() {
        // The detail's checkbox is 6 + 10 into the content; the page's container starts at the content's edge.
        #expect(PageEmbedDrawing.markCentre == DetailLayout.checkInset + DetailLayout.checkSide / 2)
        // A subtask's 18 box is 7 into the container and 10 into its row, which starts 3 left of it; a related row's mark is 7 in.
        #expect(PageEmbedDrawing.rowOut == 3 && PageTextView.inset.width == 3)
        #expect(PageEmbedDrawing.markCentre - 9 == DetailLayout.relatedLeft && DetailLayout.relatedMark == 18)
        // Words at 38: a subtask's title, a link's or file's name, a related row's title, the title's own.
        #expect(PageEmbedDrawing.textStart == DetailLayout.titleLeft)
        #expect(DetailLayout.relatedLeft + DetailLayout.relatedMark + DetailLayout.relatedMarkGap == DetailLayout.titleLeft)
        // Writing at 7: the boxes' left edge.
        #expect(PageEmbedDrawing.writingStart == PageEmbedDrawing.markCentre - 9)
    }

    // MARK: Colours

    /// Every window draws its controls as the theme's colours are: the app's appearance for each
    /// Appearance setting, with the Mac in Light and in Dark, is light exactly when the palette is.
    @Test func windowsDrawInTheChosenAppearance() {
        for mode in WxCore.Appearance.Mode.allCases {
            for systemDark in [false, true] {
                let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: mode, fontChoice: "", soundOn: false), systemDark: systemDark)
                let drawn = Palette.appAppearance(mode) ?? (systemDark ? .darkAqua : .aqua)
                #expect((drawn == .darkAqua) == palette.dark, "\(mode) with the Mac \(systemDark ? "dark" : "light")")
            }
        }
        #expect(Palette.appAppearance(.system) == nil, "System leaves the app's own unset, to follow the Mac")
    }

    @Test func setPillsAreTheColourSystemsSetFill() {
        for theme in [Theme.named("Classic"), Theme.named("Everforest")] {
            for dark in [false, true] {
                let palette = Palette(WxCore.Appearance(theme: theme, mode: .system, fontChoice: "", soundOn: false), systemDark: dark)
                #expect(palette.dark == dark)
                // The colour system's setFill, parsed exactly.
                let want = theme.set(dark: dark).colors.setFill
                let got = palette.setFill.usingColorSpace(.sRGB)!
                let drawn: [Int] = [got.redComponent, got.greenComponent, got.blueComponent].map { Int((Double($0) * 255).rounded()) }
                #expect(drawn == ColorSystem.M.rgb(want).map { Int($0) })
            }
        }
    }

    // MARK: The title's height

    /// The title is as tall as the field editor shows it: a line break at its end is an empty line
    /// with its own room (without it the editor scrolled, every letter a line higher, until Return).
    @Test func titleHeightCountsTheEmptyLineAfterABreakAtTheEnd() {
        let attributes = DetailLayout.attributes(.systemFont(ofSize: DetailLayout.titleSize, weight: .bold), line: DetailLayout.titleLine, color: .black)
        func height(_ text: String) -> CGFloat { TaskDetailViewController.titleHeight(text, width: 1000, attributes: attributes) }
        #expect(height("") == 24)
        #expect(height("Milk") == 24)
        #expect(height("Milk\n") == 48)
        #expect(height("Milk\nOat") == 48)
        #expect(height("Milk\nOat\n") == 72)
        // Wrapping at a narrow width: two lines, and the break at the end a third.
        let wrapped = "Call the plumber about the kitchen sink"
        #expect(TaskDetailViewController.titleHeight(wrapped, width: 210, attributes: attributes) == 48)
        #expect(TaskDetailViewController.titleHeight(wrapped + "\n", width: 210, attributes: attributes) == 72)
    }

    // MARK: Comment text

    /// A comment's links are clickable runs in the theme's link colour (not system blue), with the
    /// pointing hand; the field editor (where a click goes) draws them in that same colour.
    @Test func commentLinksAreTheThemesLinkColour() throws {
        for theme in [Theme.named("Classic"), Theme.named("Everforest")] {
            let palette = Palette(WxCore.Appearance(theme: theme, mode: .light, fontChoice: "", soundOn: false), systemDark: false)
            let text = CommentView.text("see https://example.com/a, ok", palette: palette)
            #expect(text.string == "see https://example.com/a, ok")
            let at = (text.string as NSString).range(of: "example").location
            #expect(text.attribute(.link, at: at, effectiveRange: nil) as? URL == URL(string: "https://example.com/a"))
            #expect((text.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor) == palette.link)
            #expect(text.attribute(.link, at: 0, effectiveRange: nil) == nil)
            #expect((text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == palette.fgPrimary)
            let field = CommentTextField(wrappingLabelWithString: "")
            field.attributedStringValue = text
            #expect((field.linkAttributes[.foregroundColor] as? NSColor) == palette.link)
        }
    }

    /// *italic* slants in every theme font and keeps the font's design: serif and grotesk use their
    /// own italic; rounded (no italic face) stays rounded and slants.
    @Test func commentItalicKeepsTheThemeFont() throws {
        for font in Theme.Font.allCases {
            let upright = Palette.font(font, DetailLayout.commentSize)
            let (italic, obliqueness) = CommentView.italic(upright)
            #expect(italic.familyName == upright.familyName, "\(font): \(italic.familyName ?? "?") for \(upright.familyName ?? "?")")
            #expect(italic.fontDescriptor.symbolicTraits.contains(.italic) || obliqueness > 0, "\(font) doesn't slant")
        }
        // Bold and code runs, and the marks gone.
        let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)
        let text = CommentView.text("**big** and `x`", palette: palette)
        #expect(text.string == "big and x")
        let bold = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        let code = try #require(text.attribute(.font, at: 8, effectiveRange: nil) as? NSFont)
        #expect(code.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }
}
