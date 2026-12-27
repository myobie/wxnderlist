import Foundation

// Items under items, in bullet and number lists (docs/architecture.md, "Writing on the page";
// fixtures/pages.json `keys`, `markdown` and `writes`). How deep an item is, is how many tabs
// its line starts with: they're part of the block's text, so they merge with it, and a client
// that doesn't know about levels shows them as room before the words. The caret never goes
// among them (`PageFlat.pastTabs`).

extension PageText {
    /// How deep Tab goes (0 is an item of the list itself).
    public static let deepest = 4

    /// Styles whose lines can be under one another.
    public static func nests(_ style: PageBlock.Style?) -> Bool { style == .bullet || style == .number }

    /// How deep a line of `style` is: the tabs it starts with.
    public static func level(_ text: String, _ style: PageBlock.Style?) -> Int {
        nests(style) ? tabs(text) : 0
    }

    /// The tabs a line starts with.
    static func tabs(_ text: String) -> Int { text.utf16.prefix { $0 == 9 }.count }

    /// What's drawn before an item: "•", "◦" or "▪" by its level, or its number.
    /// (▪ is an emoji too: the character after it asks for the plain one, in the text's colour.)
    public static func marker(_ style: PageBlock.Style, level: Int, number: Int) -> String {
        style == .number ? "\(number)." : ["•", "◦", "▪\u{FE0E}"][level % 3]
    }

    /// Numbers a list's items as they're drawn, in order: each level counts by itself, and starts
    /// again under each item above it. Another block starts from 1.
    public struct Numbering {
        private var block: String?
        private var counts: [Int] = []
        public init() {}

        public mutating func next(block: String?, level: Int) -> Int {
            if block != self.block { counts = [] }
            self.block = block
            if counts.count > level + 1 { counts.removeLast(counts.count - level - 1) }
            while counts.count <= level { counts.append(0) }
            counts[level] += 1
            return counts[level]
        }
    }
}

extension PageKeys {
    /// The line without the tabs that say how deep it is (for a style that has no levels).
    public static func flattened(_ line: Line) -> Line {
        replacing(line, NSRange(location: 0, length: PageText.tabs(line.text)), with: "")
    }

    /// Tab (`by` 1) or ⇧Tab (-1): the items from `a` to `b` (the caret's own line when they're the
    /// same) one level deeper, or one less, with the two ends where they were in the words. Other
    /// lines among them stay. Nil: there's no list item there, so the key is the text view's. An
    /// item as deep as it goes, or not under anything, stays as it is.
    public static func indenting(by: Int, from a: Caret, to b: Caret, _ state: State) -> (state: State, from: Caret, to: Caret)? {
        guard !state.lines.isEmpty else { return nil }
        var a = clamped(a, state.lines), b = clamped(b, state.lines)
        // A line the selection only touches with its end isn't in it.
        let last = b.line > a.line && b.offset <= PageText.level(state.lines[b.line].text, state.lines[b.line].style) ? b.line - 1 : b.line
        let items = (a.line...last).filter { state.lines[$0].isWriting && PageText.nests(state.lines[$0].style) }
        guard !items.isEmpty else { return nil }
        var out = state
        out.selected = nil
        out.shortcut = nil
        for i in items {
            let level = PageText.level(out.lines[i].text, out.lines[i].style)
            guard by > 0 ? level < PageText.deepest : level > 0 else { continue }
            out.lines[i] = by > 0 ? inserting("\t", into: out.lines[i], at: 0)
                : replacing(out.lines[i], NSRange(location: 0, length: 1), with: "")
            let step = by > 0 ? 1 : -1
            if a.line == i { a.offset = max(level + step, a.offset + step) }
            if b.line == i { b.offset = max(level + step, b.offset + step) }
        }
        out.caret = a
        return (out, a, b)
    }
}

extension PageFlat {
    /// Where the caret goes when it's put at `at`, among the tabs before an item's words: to the
    /// words, or (← from the words) to the end of the line above. Nil: `at` is fine as it is.
    public static func pastTabs(_ at: Int, from old: Int, in text: String) -> Int? {
        let ns = text as NSString
        guard at >= 0, at < ns.length, ns.character(at: at) == 9 else { return nil }
        var start = at
        while start > 0, ns.character(at: start - 1) == 9 { start -= 1 }
        guard start == 0 || ns.character(at: start - 1) == 10 else { return nil }
        var words = at
        while words < ns.length, ns.character(at: words) == 9 { words += 1 }
        return at == old - 1 && words == old && start > 0 ? start - 1 : words
    }

    /// Tab or ⇧Tab on a range of the run (`PageKeys.indenting`): the page, and the range after it.
    /// Nil: no list item there.
    public static func indent(_ range: NSRange, by: Int, in state: PageKeys.State) -> (edit: Edit, range: NSRange)? {
        let a = caret(at: range.location, in: state.lines), b = caret(at: NSMaxRange(range), in: state.lines)
        guard let done = PageKeys.indenting(by: by, from: a, to: b, state) else { return nil }
        let from = index(of: done.from, in: done.state.lines), to = index(of: done.to, in: done.state.lines)
        return (Edit(state: done.state), NSRange(location: from, length: max(0, to - from)))
    }
}
