import UIKit
import XCTest
import WxCore
@testable import Wxnderlist

/// Where the page draws its caret, measured on the editor's own layout (no keyboard, no
/// simulator taps). Two checks that don't trust the code that places the caret:
/// - an empty line's caret is where it is once a letter is typed (it doesn't jump);
/// - a subtask's caret is level with its box.
/// (TestFlight feedback, Dec 22: in a subtask the caret was a line too high, then, in an empty
/// one, too low.)
@MainActor final class PageCaretTests: XCTestCase {
    static let kinds: [(String, (String, String) -> PageKeys.Line)] = [
        ("writing", { .text($0, block: $1) }),
        ("subtask", { .subtask($0, ref: "ref-" + $1, block: $1) }),
        ("heading", { .text($0, style: .heading, block: $1) }),
        ("subheading", { .text($0, style: .subheading, block: $1) }),
        ("bullet", { .text($0, style: .bullet, block: $1) }),
        ("number", { .text($0, style: .number, block: $1) }),
        ("quote", { .text($0, style: .quote, block: $1) }),
    ]

    /// Every kind of line, empty and with a letter, first on the page, after writing, after a
    /// subtask, last or with writing after it.
    func testTheCaretIsOnItsLine() {
        var failures: [String] = []
        for (kind, make) in Self.kinds {
            for (before, after) in [([], []), (["writing"], []), (["writing"], ["writing"]), (["subtask"], []), (["subtask"], ["subtask"])] as [([String], [String])] {
                func page(_ text: String) -> [PageKeys.Line] {
                    let line = { (k: String, i: String) in Self.kinds.first { $0.0 == k }!.1(k == "subtask" ? "Pack" : "Words", i) }
                    return before.enumerated().map { line($1, "b\($0)") } + [make(text, "it")] + after.enumerated().map { line($1, "a\($0)") }
                }
                let name = "\(kind) after [\(before.joined(separator: ","))] before [\(after.joined(separator: ","))]"
                let empty = Page(page("")), typed = Page(page("x"))
                let a = empty.caret(endOf: "it"), b = typed.caret(endOf: "it")
                if abs(a.minY - b.minY) > 1 || abs(a.height - b.height) > 1 {
                    failures.append("\(name): empty \(a.minY)…\(a.maxY), with a letter \(b.minY)…\(b.maxY)")
                }
                if kind == "subtask" {
                    for (what, p, c) in [("empty", empty, a), ("with a letter", typed, b)] {
                        let box = p.box("it")
                        // (The box's frame holds the room under the letters too: within 3 points.)
                        if abs(c.midY - box.midY) > 3 { failures.append("\(name), \(what): caret \(c.minY)…\(c.maxY), box \(box.minY)…\(box.maxY)") }
                    }
                }
            }
        }
        XCTAssert(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    /// A page made narrower while nothing lays its view out (scrolled away as an iPad's to-do got
    /// narrower again after a comment): its boxes are still beside their lines.
    func testTheBoxesFollowANewWidth() async {
        let page = Page([.text("Two coats on the long wall and one on the ceiling, white", block: "words"), .subtask("Pack", ref: "ref", block: "it")])
        page.editor.textView.removeFromSuperview()
        var tops: [CGFloat] = []
        for width in [800, 200, 800] as [CGFloat] {
            _ = page.editor.height(for: width)
            await withCheckedContinuation { done in DispatchQueue.main.async { DispatchQueue.main.async { done.resume() } } }
            let line = page.editor.firstLineRect(at: PageFlat.starts(page.editor.lines)[1])
            XCTAssertEqual(page.box("it").minY, line.minY, accuracy: 0.5, "at \(width) wide")
            tops.append(line.minY)
        }
        XCTAssertGreaterThan(tops[1], tops[0] + 20, "the words didn't wrap, so this checks nothing")
    }

    /// A page editor laid out at an iPhone's width, in a window.
    @MainActor final class Page {
        let editor: PageOneEditor
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 1000))
        init(_ lines: [PageKeys.Line]) {
            editor = PageOneEditor(editing: PageEditing(), layout: PageOneLayout(), swatch: Swatch(appearance: .default, systemDark: false))
            editor.textView.frame = window.bounds
            window.addSubview(editor.textView)
            editor.show(lines, force: true)
            editor.textView.layoutIfNeeded()
            editor.textView.layoutManager.ensureLayout(for: editor.textView.textContainer)
            editor.publishLayout()
        }
        /// The caret at the end of a line's words, in the text view.
        func caret(endOf block: String) -> CGRect {
            let i = editor.lines.firstIndex { $0.block == block }!
            let end = PageFlat.starts(editor.lines)[i] + (editor.lines[i].text as NSString).length
            // Put there as a tap does (the editor picks the typing style from the caret's line).
            let view = editor.textView
            view.selectedRange = NSRange(location: end, length: 0)
            editor.textViewDidChangeSelection(view)
            view.layoutManager.ensureLayout(for: view.textContainer)
            return view.caretRect(for: view.position(from: view.beginningOfDocument, offset: end)!)
        }
        func box(_ block: String) -> CGRect { editor.layout.boxes[block] ?? .null }
    }
}
