import UIKit
import XCTest
import WxCore
@testable import Wxnderlist

/// The page editor driven as the keyboard drives it (insertText, deleteBackward, the keyboard's
/// bar, taps that move the caret), inside the app, in milliseconds. Each case ends with "^"
/// typed, which shows where the caret was left.
@MainActor final class PageEditorTests: XCTestCase {
    /// (name, what's typed: "⌫" a Backspace, "@start:<words>"/"@end:<words>" the caret put at
    /// a line's start or end, "bar:<item>" the keyboard's bar; the lines; the block selected)
    static let rules: [(String, [String], [String], String)] = [
        ("backspace-under-subtask", ["[ ] ", "Buy milk", "\n", "\n", "⌫", "^"], ["subtask:[ ] Buy milk^"], ""),
        ("backspace-joins-subtask", ["[ ] ", "Buy milk", "\n", "\n", "Oat", "@start:Oat", "⌫", "^"], ["subtask:[ ] Buy milk^Oat"], ""),
        ("backspace-empty-bullet", ["- ", "One", "\n", "⌫", "^"], ["bullet:One", "text:^"], ""),
        ("backspace-bullet-start", ["- ", "One\nTwo", "@start:Two", "⌫", "^"], ["bullet:One", "text:^Two"], ""),
        ("return-empty-middle-item", ["- ", "One\nTwo", "@end:One", "\n", "\n", "^"], ["bullet:One", "text:^", "bullet:Two"], ""),
        ("return-empty-middle-quote", ["> ", "One\nTwo", "@end:One", "\n", "\n", "^"], ["quote:One", "text:^", "quote:Two"], ""),
        ("dashes-make-a-divider", ["Intro\n--", "-", "^"], ["text:Intro", "divider", "text:^"], ""),
        ("backspace-undoes-divider", ["Intro\n--", "-", "⌫", "^"], ["text:Intro", "text:---^"], ""),
        ("backspace-undoes-bullet", ["Intro\n- ", "⌫", "^"], ["text:Intro", "text:- ^"], ""),
        ("backspace-undoes-subtask", ["Intro\n[ ] ", "⌫", "^"], ["text:Intro", "text:[ ] ^"], ""),
        ("backspace-undoes-bold", ["Say **so*", "*", "⌫", "^"], ["text:Say **so**^"], ""),
        ("another-key-keeps-bullet", ["- ", "x", "⌫", "⌫", "^"], ["text:^"], ""),
        ("backspace-joins-heading", ["# ", "Title\nBody", "@start:Body", "⌫", "^"], ["heading:Title^Body"], ""),
        ("backspace-after-divider-selects", ["Intro\n--", "-", "After", "@start:After", "⌫"], ["text:Intro", "divider", "text:After"], "divider"),
        ("backspace-after-divider-deletes", ["Intro\n--", "-", "After", "@start:After", "⌫", "⌫", "^"], ["text:Intro", "text:^After"], ""),
        ("return-after-subtask-title", ["[ ] ", "Pack", "\n", "^"], ["subtask:[ ] Pack", "subtask:[ ] ^"], ""),
        ("return-on-empty-subtask", ["[ ] ", "Pack", "\n", "\n", "^"], ["subtask:[ ] Pack", "text:^"], ""),
        ("return-in-a-heading", ["# ", "Title", "\n", "^"], ["heading:Title", "text:^"], ""),
        ("bar-heading", ["Plans", "bar:heading", "^"], ["heading:Plans^"], ""),
        ("bar-bullet-then-return", ["One", "bar:bullet", "\n", "Two", "^"], ["bullet:One", "bullet:Two^"], ""),
        ("bar-quote", ["Said", "bar:quote", "^"], ["quote:Said^"], ""),
        ("bar-number", ["First", "bar:number", "\n", "^"], ["number:First", "number:^"], ""),
        ("bar-subtask", ["Milk", "bar:subtask", "^"], ["subtask:[ ] Milk^"], ""),
        ("tab-indents-a-bullet", ["- ", "One\nTwo", "\t", "^"], ["bullet:One", "bullet:\tTwo^"], ""),
        ("tab-on-a-new-empty-bullet", ["- ", "One\n", "\t", "Two\nThree", "^"], ["bullet:One", "bullet:\tTwo", "bullet:\tThree^"], ""),
        ("tab-on-a-number", ["1. ", "One\nTwo", "\t", "^"], ["number:One", "number:\tTwo^"], ""),
        ("tab-in-writing-types-one", ["One", "\t", "^"], ["text:One\t^"], ""),
        ("outdent", ["- ", "One\nTwo", "\t", "outdent", "^"], ["bullet:One", "bullet:Two^"], ""),
        ("return-on-an-empty-indented-bullet", ["- ", "One\nTwo", "\t", "\n", "\n", "^"], ["bullet:One", "bullet:\tTwo", "bullet:^"], ""),
        ("backspace-at-an-indented-bullets-start", ["- ", "One\nTwo", "\t", "@start:\tTwo", "⌫", "^"], ["bullet:One", "bullet:^Two"], ""),
        ("bar-heading-on-an-indented-bullet", ["- ", "One\nTwo", "\t", "bar:heading", "^"], ["bullet:One", "heading:Two^"], ""),
        ("return-after-backspace-joined-a-bullet", ["- ", "One\nA", "⌫", "⌫", "⌫", "\n", "^"], ["bullet:One", "bullet:^"], ""),
        ("slash-divider", ["Intro", "\n", "/div", "\n", "^"], ["text:Intro", "divider", "text:^"], ""),
        ("slash-heading", ["Plans", "\n", "/head", "\n", "Soon", "^"], ["text:Plans", "heading:Soon^"], ""),
    ]

    func testTheRules() async throws {
        let (session, list) = try await Self.offline()
        var failures: [String] = []
        for (name, typed, lines, selected) in Self.rules {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            await page.type(typed)
            let (got, sel) = page.described()
            if got != lines || sel != selected { failures.append("\(name): \(got) selected=\(sel), wanted \(lines) selected=\(selected)") }
        }
        XCTAssert(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    /// Selecting, copying, cutting, pasting, and moving and deleting blocks, from a page
    /// typed as a person would.
    func testSelectionsAndBlocks() async throws {
        let (session, list) = try await Self.offline()
        let pasteboard = UIPasteboard(name: .init("wx-unit-tests"), create: true)!
        Session.testPasteboard = pasteboard
        defer { Session.testPasteboard = nil; UIPasteboard.remove(withName: pasteboard.name) }
        func page(_ name: String) async throws -> Page {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            await page.type(["Intro", "\n", "[ ] ", "Pack", "\n", "\n", "Outro"])
            XCTAssertEqual(page.described().0, ["text:Intro", "subtask:[ ] Pack", "text:Outro"], name)
            return page
        }
        func from(_ page: Page, _ a: (String, Int), to b: (String, Int)) -> NSRange {
            let starts = PageFlat.starts(page.editor.lines)
            func at(_ p: (String, Int)) -> Int { starts[page.editor.lines.firstIndex { $0.text == p.0 }!] + p.1 }
            return NSRange(location: at(a), length: at(b) - at(a))
        }

        // Backspace on a selection from inside one line of writing to inside another: the
        // subtask between goes, row and all, and the two ends join.
        var p = try await page("backspace-across")
        p.select(from(p, ("Intro", 2), to: ("Outro", 2)))
        await p.type(["⌫", "^"])
        XCTAssertEqual(p.described().0, ["text:In^tro"])
        XCTAssertEqual(p.editor.editing.children.subtasks.count, 0, "the subtask's row stays")

        // Copy across lines: Markdown (blocks apart by a blank line), the subtask as "[ ] ".
        p = try await page("copy-across")
        p.select(from(p, ("Intro", 0), to: ("Outro", 5)))
        XCTAssertTrue(p.editor.copySelection())
        XCTAssertEqual(pasteboard.string?.components(separatedBy: "\n"), ["Intro", "", "[ ] Pack", "", "Outro"])
        // Within one line's words the text view copies (the page leaves it).
        p.select(from(p, ("Intro", 0), to: ("Intro", 3)))
        XCTAssertFalse(p.editor.copySelection())

        // Cut across lines: copied, and gone.
        p = try await page("cut-across")
        p.select(from(p, ("Pack", 0), to: ("Outro", 5)))
        XCTAssertTrue(p.editor.cutSelection())
        await p.type(["^"])
        XCTAssertEqual(p.described().0, ["text:Intro", "text:^"])
        XCTAssertTrue(pasteboard.string?.contains("[ ] Pack") == true)

        // Paste lines of Markdown: each makes its block.
        p = try await page("paste-markdown")
        p.select(from(p, ("Outro", 5), to: ("Outro", 5)))
        pasteboard.string = "\n# Plans\n- One\n[ ] Two"
        XCTAssertTrue(p.editor.paste(pasteboard))
        await p.type(["^"])
        XCTAssertEqual(p.described().0, ["text:Intro", "subtask:[ ] Pack", "text:Outro", "heading:Plans", "bullet:One", "subtask:[ ] Two^"])

        // Move Up, Move Down and Delete (the long-press menu).
        p = try await page("move-and-delete")
        let sub = p.editor.lines.first { $0.kind == .subtask }!.block
        p.editor.editing.stepBlock(sub, up: true)
        await p.settle()
        XCTAssertEqual(p.described().0, ["subtask:[ ] Pack", "text:Intro", "text:Outro"])
        p.editor.editing.stepBlock(sub, up: false)
        await p.settle()
        XCTAssertEqual(p.described().0, ["text:Intro", "subtask:[ ] Pack", "text:Outro"])
        p.editor.editing.deleteBlock(sub)
        await p.settle()
        XCTAssertEqual(p.described().0, ["text:Intro", "text:Outro"])
        XCTAssertEqual(p.editor.editing.children.subtasks.count, 0, "the subtask's row stays")
    }

    /// Typing draws only what changed: a letter typed in a line never sets the whole page again,
    /// and a subtask's box, once drawn, is in every drawing after it (TestFlight feedback, Dec
    /// 22: the first letter of a new subtask made its box go for a moment).
    func testTypingDrawsNothingAgain() async throws {
        let (session, list) = try await Self.offline()
        var failures: [String] = []
        // (what's typed first; then each key, which mustn't set the page again)
        let cases: [(String, [String], String)] = [
            ("a new subtask's title", ["Intro", "\n", "[ ] "], "Pack"),
            ("a subtask's title", ["[ ] ", "Pack"], "ing"),
            ("a subtask from the bar", ["Milk", "bar:subtask"], "s"),
            ("writing", ["Intro"], " more"),
            ("a new line of writing", ["Intro", "\n"], "Next"),
            ("a bullet", ["- ", "One"], " two"),
            ("a new bullet", ["- ", "One", "\n"], "Two"),
            ("a heading", ["# ", "Title"], "s"),
            ("a quote", ["> ", "Said"], " so"),
        ]
        for (name, setup, keys) in cases {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            await page.type(setup)
            let shown = Set(page.editor.layout.boxes.keys)
            if name.contains("subtask"), shown.isEmpty { failures.append("\(name): no box to begin with") }
            for key in keys.map(String.init) {
                let renders = page.editor.renders
                page.boxesDrawn = []
                await page.type([key])
                if page.editor.renders != renders { failures.append("\(name): \"\(key)\" set the page again (\(page.editor.renders - renders) times)") }
                for drawn in page.boxesDrawn where !shown.isSubset(of: drawn) {
                    failures.append("\(name): \"\(key)\" drew the page without a box for a moment (\(drawn.count) of \(shown.count))")
                }
            }
        }
        XCTAssert(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    /// A list's bullet, number or quote bar shows as soon as its line becomes one: live equals
    /// fresh in the column beside the lines, after every key (design feedback, Dec 22: "- " then
    /// space showed no bullet until the next letter).
    func testMarksShowAsSoonAsTheLineIsAList() async throws {
        let (session, list) = try await Self.offline()
        var failures: [String] = []
        let cases: [(String, [String])] = [
            ("a bullet on an empty page", ["-", " ", "One"]),
            ("a bullet taken back", ["-", " ", "⌫", "Plain"]),
            ("a number on an empty page", ["1", ".", " ", "One"]),
            ("a bullet after writing", ["Intro", "\n", "-", " ", "One"]),
            ("a number after writing", ["Intro", "\n", "1", ".", " ", "One"]),
            ("a quote after writing", ["Intro", "\n", ">", " ", "Said"]),
            ("a bullet in the middle", ["Intro", "\n", "Outro", "@end:Intro", "\n", "-", " ", "Mid"]),
            ("the next bullet", ["-", " ", "One", "\n", "Two"]),
        ]
        for (name, keys) in cases {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            var typed: [String] = []
            for key in keys {
                await page.type([key])
                typed.append(key == "\n" ? "⏎" : key)
                let fresh = Page(session: session, taskID: task.id, showing: page.editor.lines)
                let liveM = page.marks(), freshM = fresh.marks()
                if page.editor.lines.contains(where: { $0.style?.isList == true }), !Page.inked(liveM) {
                    failures.append("\(name): after \(typed.joined(separator: "·")) a list's line has no mark beside it")
                }
                if liveM != freshM {
                    failures.append("\(name): after \(typed.joined(separator: "·")) the marks beside the lines aren't what a fresh page draws")
                }
            }
        }
        XCTAssert(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    /// An iPad's to-do gets wider while you write in it, and narrower after: live equals fresh, "Write something
    /// here" and the marks beside the lines never stretched with it (seen in a full run's picture, Dec 31).
    func testANewWidthStretchesNothing() async throws {
        let (session, list) = try await Self.offline()
        for (name, keys) in [("an empty page", []), ("only a bullet", ["-", " "]), ("a bullet with words", ["-", " ", "One"])] as [(String, [String])] {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            await page.type(keys)
            page.display()
            for width in [534, 330] as [CGFloat] {
                page.view.frame.size.width = width
                page.view.layoutIfNeeded()
                let fresh = Page(session: session, taskID: task.id, showing: page.editor.lines)
                fresh.view.frame.size.width = width
                fresh.view.layoutIfNeeded()
                fresh.view.setNeedsDisplay()
                let part = CGRect(x: 0, y: 0, width: width, height: 60)
                XCTAssert(Page.inked(fresh.marks(in: part, width: Int(width))), "\(name): nothing drawn")
                XCTAssert(page.marks(in: part, width: Int(width)) == fresh.marks(in: part, width: Int(width)), "\(name), \(width) wide: not what a fresh page draws")
            }
        }
    }

    /// An item under another is set in by its level, its other lines under its words, its mark beside
    /// them; the bar has Outdent and Indent only in a list; ← from the words goes to the line above.
    func testAnItemUnderAnother() async throws {
        let (session, list) = try await Self.offline()
        let task = try await session.engine.createTask(listID: list, title: "levels")
        let page = Page(session: session, taskID: task.id)
        await page.type(["One"])
        XCTAssertFalse(page.view.inList)
        page.view.selectAll(nil)
        page.view.deleteBackward()
        await page.type(["- ", "One\n", "\t", String(repeating: "word ", count: 30)])
        XCTAssertTrue(page.view.inList)
        page.fit()
        let starts = PageFlat.starts(page.editor.lines)
        var used: [CGRect] = []
        let glyphs = page.editor.layoutManager.glyphRange(forCharacterRange: NSRange(location: starts[1] + 1, length: page.editor.lines[1].length - 1), actualCharacterRange: nil)
        page.editor.layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, r, _, range, _ in
            used.append(page.editor.layoutManager.boundingRect(forGlyphRange: NSIntersectionRange(range, glyphs), in: page.view.textContainer))
        }
        let words = D.paragraphInset + D.listIndent + D.nestIndent
        XCTAssertGreaterThan(used.count, 1)
        for r in used { XCTAssertEqual(r.minX, words, accuracy: 1) }
        // ← from the words: the end of "One", not the tab.
        page.select(NSRange(location: starts[1] + 1, length: 0))
        page.select(NSRange(location: starts[1], length: 0))
        XCTAssertEqual(page.view.selectedRange.location, starts[1] - 1)
        // Put among them another way (a tap at the line's edge): the words.
        page.select(NSRange(location: starts[1], length: 0))
        XCTAssertEqual(page.view.selectedRange.location, starts[1] + 1)
        // Several items at once, still selected.
        page.select(NSRange(location: 0, length: starts[1] + 5))
        XCTAssertTrue(page.editor.indent(by: 1))
        XCTAssertEqual(page.editor.lines.map { PageText.level($0.text, $0.style) }, [1, 2])
        XCTAssertEqual((page.editor.storage.string as NSString).substring(with: page.view.selectedRange), "One\n\t\tword")
    }

    /// ▪ is an emoji too, and an emoji keeps its own black in dark mode: the mark is the text font's.
    func testNoListMarkIsAnEmoji() {
        for level in 0..<3 {
            let mark = PageText.marker(.bullet, level: level, number: 1)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: mark, attributes: [.font: UIFont.systemFont(ofSize: 17)]))
            let fonts = (CTLineGetGlyphRuns(line) as! [CTRun]).map { run in
                CTFontCopyPostScriptName((CTRunGetAttributes(run) as! [CFString: Any])[kCTFontAttributeName] as! CTFont) as String
            }
            XCTAssertFalse(fonts.isEmpty || fonts.contains { $0.contains("Emoji") }, "level \(level): \(fonts)")
        }
    }

    /// A list's new empty line has its whole bullet, number or quote bar at once, however far
    /// down the page it is: a bullet or number is the same once the first letter is typed, and a
    /// quote's bar runs the whole line. (UIKit draws the text in strips 128 points tall, and an
    /// empty last line has no glyphs, so a strip with only that line in it drew no mark.)
    func testANewEmptyLineHasItsMarkFarDownThePage() async throws {
        let (session, list) = try await Self.offline()
        var failures: [String] = []
        func check(_ page: Page, _ name: String) async {
            page.fit()
            let empty = page.marks(), line = page.lastLine
            if !Page.inked(page.marks(in: line)) { failures.append("\(name): no mark beside the empty line at \(Int(line.minY))") }
            let quote = page.editor.lines.last?.style == .quote
            if quote, let y = page.gap(in: line) { failures.append("\(name): the bar of the empty line at \(Int(line.minY)) stops at \(y)") }
            await page.type(["x"])
            page.fit()
            // (A quote's bar is as tall as its line, which grows a little with a letter in it.)
            if !quote, page.marks() != empty { failures.append("\(name): the marks change when the empty line at \(Int(line.minY)) gets a letter") }
        }
        for (name, start) in [("bullets", "- "), ("numbers", "1. "), ("quotes", "> ")] {
            let task = try await session.engine.createTask(listID: list, title: name)
            let page = Page(session: session, taskID: task.id)
            await page.type([start, "x"])
            for n in 2...22 {
                await page.type(["\n"])
                await check(page, "\(name), line \(n)")
            }
            XCTAssertGreaterThan(page.view.bounds.height, 4 * 128, "the page is too short, so this checks nothing")
        }
        // Return twice ends the list; Bulleted List from the bar starts one again on that line.
        let task = try await session.engine.createTask(listID: list, title: "again")
        let page = Page(session: session, taskID: task.id)
        await page.type(["- ", "x"])
        for n in 2...14 {
            await page.type(["\n", "\n", "bar:bullet"])
            await check(page, "a list again, line \(n)")
        }
        XCTAssert(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    /// A session for a made-up person, with its store in a new folder and a list to put to-dos
    /// in. Its server is nowhere: what the page writes stays in the store, as when offline.
    static func offline() async throws -> (Session, String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("page-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let account = Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "test", userID: UUIDv7.generate())
        let session = try Session(account: account, storePath: folder.appendingPathComponent("store.sqlite").path)
        let list = try await session.engine.createList(title: "Errands")
        return (session, list.id)
    }

    /// A to-do's page editor in a window, as the detail view has it, starting empty.
    @MainActor final class Page {
        let editor: PageOneEditor
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 1000))
        init(session: Session, taskID: String) {
            let editing = PageEditing()
            editing.attach(taskID: taskID, session: session)
            editor = PageOneEditor(editing: editing, layout: PageOneLayout(), swatch: Swatch(appearance: .default, systemDark: false))
            editor.textView.frame = window.bounds
            editor.textView.tintColor = .clear   // (no caret in the pictures)
            window.addSubview(editor.textView)
            window.makeKeyAndVisible()
            editor.showsHint = true
            editor.show([], force: true)
            editor.textView.becomeFirstResponder()
        }
        var view: PageOneTextView { editor.textView }

        /// A page drawn fresh with these lines (nothing typed).
        convenience init(session: Session, taskID: String, showing lines: [PageKeys.Line]) {
            self.init(session: session, taskID: taskID)
            editor.showsHint = lines.allSatisfy { $0.isWriting && $0.text.isEmpty && $0.style == nil }
            editor.show(lines, force: true)
            view.layoutIfNeeded()
        }

        /// Whether anything is drawn in these pixels (RGBA): something seen, not white.
        static func inked(_ pixels: [UInt8]) -> Bool {
            stride(from: 0, to: pixels.count, by: 4).contains { i in pixels[i + 3] > 40 && min(pixels[i], pixels[i + 1], pixels[i + 2]) < 200 }
        }

        /// What the screen does at the end of a turn of the main queue: what changed is laid out and drawn.
        func display() {
            func display(_ layer: CALayer) { layer.displayIfNeeded(); layer.sublayers?.forEach(display) }
            view.layoutIfNeeded()
            display(view.layer)
        }

        /// The column beside the lines (bullets, numbers, quotes' bars) as it's on screen: what the
        /// view last drew, plus what it has marked to draw again, never a whole new drawing.
        func marks() -> [UInt8] { marks(in: CGRect(x: 0, y: 0, width: 26, height: min(view.bounds.height, 1000))) }

        /// The same, of one part of the column.
        func marks(in part: CGRect, width: Int = 26) -> [UInt8] {
            display()
            let height = Int(part.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            pixels.withUnsafeMutableBytes { raw in
                let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                context.translateBy(x: 0, y: -part.minY)
                view.layer.render(in: context)
            }
            return pixels
        }

        /// The view as tall as its page, as SwiftUI makes it (PageOneView.sizeThatFits).
        func fit() {
            view.frame.size.height = editor.height(for: view.bounds.width)
            display()
        }

        /// The last line's place, when it's empty.
        var lastLine: CGRect {
            editor.layoutManager.extraLineFragmentRect.offsetBy(dx: 0, dy: view.textContainerInset.top).integral
        }

        /// Where a quote's bar beside this line isn't drawn (its round ends left out); nil when it's whole.
        func gap(in line: CGRect) -> Int? {
            let row = 26 * 4, pixels = marks(in: line)
            return (2..<Int(line.height) - 2).first { !Self.inked(Array(pixels[$0 * row..<($0 + 1) * row])) }.map { Int(line.minY) + $0 }
        }

        /// What SwiftUI does after a change (PageOneView.updateUIView): the page drawn from the
        /// editing's lines and rows, the caret put where the editing asked. Then the main queue's work.
        func settle() async {
            try? await Task.sleep(for: .milliseconds(5))
            // SwiftUI draws as soon as what it watches changes, writes or no writes,
            redraw()
            // and again once they're done.
            let deadline = Date().addingTimeInterval(2)
            while editor.editing.unfinishedSaves > 0, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
            redraw()
            try? await Task.sleep(for: .milliseconds(5))
        }

        /// The subtasks' boxes drawn over the text at each drawing: the page's subtask lines (from the
        /// store and what's being written) that have a place (PageView's `over`).
        var boxesDrawn: [Set<String>] = []

        func redraw() {
            let lines = editor.editing.lines
            boxesDrawn.append(Set(lines.filter { $0.kind == .subtask }.map(\.block)).intersection(editor.layout.boxes.keys))
            editor.children = editor.editing.children
            // (PageView: "Write something here" while the page has nothing on it.)
            editor.showsHint = editor.editing.lines.allSatisfy { $0.isWriting && $0.text.isEmpty && $0.style == nil }
            editor.show(editor.editing.lines)
            editor.takeFocus()
            view.layoutIfNeeded()
            editor.publishLayout()
        }

        func type(_ pieces: [String]) async {
            for piece in pieces {
                if piece == "⌫" {
                    view.deleteBackward()
                } else if piece.hasPrefix("@start:") || piece.hasPrefix("@end:") {
                    let words = String(piece.split(separator: ":", maxSplits: 1)[1]), start = piece.hasPrefix("@start:")
                    guard let i = editor.lines.firstIndex(where: { $0.text == words }) else { XCTFail("no line \(words)"); continue }
                    let at = PageFlat.starts(editor.lines)[i] + (start ? 0 : (words as NSString).length)
                    view.selectedRange = NSRange(location: at, length: 0)
                    editor.textViewDidChangeSelection(view)
                } else if piece == "outdent" {
                    view.onIndent?(-1)
                } else if piece.hasPrefix("bar:") {
                    let name = String(piece.dropFirst(4))
                    guard let item = PageSlash.Item.allCases.first(where: { "\($0)" == name }) else { XCTFail("no item \(name)"); continue }
                    editor.chooseBlock(item)
                } else {
                    // A key at a time, as the keyboard sends them: UIKit asks the delegate first (code
                    // calling insertText skips that), and types the key only if it may.
                    for key in piece.map(String.init) {
                        if editor.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: key) { view.insertText(key) }
                        display()   // (the screen is drawn after the key,
                        redraw()   // and SwiftUI's next drawing comes before the store's write)
                        await settle()
                    }
                }
                await settle()
            }
        }

        /// A selection, made as a drag of the handles makes it.
        func select(_ range: NSRange) {
            view.selectedRange = range
            editor.textViewDidChangeSelection(view)
        }

        /// The lines as the touch tests read them, and the selected block.
        func described() -> ([String], String) {
            let children = PageChildren()
            let lines = editor.lines.compactMap { PageView.described($0, children) }
            let selected = editor.editing.selected.flatMap { id in editor.lines.first { $0.block == id } }.map { PageView.selectedName($0, children) } ?? ""
            return (lines, selected)
        }
    }
}
