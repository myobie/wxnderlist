import Foundation

/// The page as one run of text, as a text view holding all of it has it: each
/// line's words (a divider, link or file is one object character), lines
/// joined by newlines. Places in it (UTF-16) map to carets on the lines and
/// back, and a change to a range of it (typing, pasting, deleting, over a
/// selection or not) goes by the page's rules (`PageKeys`).
public enum PageFlat {
    /// What a divider, link or file is in the text.
    public static let object = "\u{FFFC}"

    /// A line's text in the run: its words, or the object character.
    public static func text(of line: PageKeys.Line) -> String { line.isObject ? object : line.text }

    /// How long a line is in the run (UTF-16).
    public static func length(of line: PageKeys.Line) -> Int { line.isObject ? 1 : line.length }

    /// The whole page as one run of text.
    public static func string(_ lines: [PageKeys.Line]) -> String {
        lines.map(text(of:)).joined(separator: "\n")
    }

    /// Where each line starts in the run.
    public static func starts(_ lines: [PageKeys.Line]) -> [Int] {
        var out: [Int] = []
        var at = 0
        for line in lines {
            out.append(at)
            at += length(of: line) + 1
        }
        return out
    }

    /// A caret's place in the run.
    public static func index(of caret: PageKeys.Caret, in lines: [PageKeys.Line]) -> Int {
        guard !lines.isEmpty else { return 0 }
        let line = min(max(0, caret.line), lines.count - 1)
        return starts(lines)[line] + min(max(0, caret.offset), length(of: lines[line]))
    }

    /// The caret at a place in the run (a newline's place is the end of the line before it;
    /// on a divider, link or file, 0 is before it and 1 after).
    public static func caret(at index: Int, in lines: [PageKeys.Line]) -> PageKeys.Caret {
        guard !lines.isEmpty else { return PageKeys.Caret(line: 0, offset: 0) }
        var rest = max(0, index)
        for (i, line) in lines.enumerated() {
            let n = length(of: line)
            if rest <= n || i == lines.count - 1 { return PageKeys.Caret(line: i, offset: min(rest, n)) }
            rest -= n + 1
        }
        return PageKeys.Caret(line: lines.count - 1, offset: length(of: lines[lines.count - 1]))
    }

    /// Where the run is bold, italic, code or underlined, and the addresses written in it (UTF-16),
    /// as "b:3-8,l:12-30": what Android's page field draws, and opens on a tap ("l").
    public static func looks(_ lines: [PageKeys.Line]) -> String {
        var out: [String] = []
        for (line, start) in zip(lines, starts(lines)) where line.isWriting || line.kind == .subtask {
            let scalars = line.text.unicodeScalars
            func utf16(_ at: Int) -> Int { scalars.prefix(max(0, at)).reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) } }
            for mark in line.marks {
                let letter = switch mark.name { case .bold: "b"; case .italic: "i"; case .code: "c"; case .underline: "u" }
                out.append("\(letter):\(start + utf16(mark.start))-\(start + utf16(mark.end))")
            }
            for link in TextLinks.find(in: line.text) {
                out.append("l:\(start + link.range.location)-\(start + NSMaxRange(link.range))")
            }
        }
        return out.joined(separator: ",")
    }

    /// The address written at a place in the run.
    public static func address(at index: Int, in lines: [PageKeys.Line]) -> URL? {
        for (line, start) in zip(lines, starts(lines)) where index >= start && index <= start + length(of: line) {
            return line.isObject ? nil : TextLinks.find(in: line.text).first { NSLocationInRange(index - start, $0.range) }?.url
        }
        return nil
    }

    /// A change to the run.
    public struct Edit: Equatable, Sendable {
        /// The page after it, the caret where it leaves it.
        public var state: PageKeys.State
        /// Links made from an address (row id → address): make these rows.
        public var links: [String: String]
        /// The text view can make it as it is: the same lines, only the words of one changed as
        /// the text view changes them (nothing made, styled or joined).
        public var plain: Bool

        public init(state: PageKeys.State, links: [String: String] = [:], plain: Bool = false) {
            self.state = state
            self.links = links
            self.plain = plain
        }
    }

    /// What replacing `range` of the run with `text` makes of the page. A selection goes first
    /// (as Backspace on it: `PageKeys.deleting`; writing only is deleted as text, the lines on
    /// either side joined in the first one's block), then `text` goes in at the caret: Return
    /// for a newline, a character typed, or a paste (lines of Markdown make their blocks).
    public static func replace(_ range: NSRange, with text: String, in state: PageKeys.State,
                               newID: () -> String = { UUIDv7.generate() }) -> Edit {
        let lines = state.lines
        guard !lines.isEmpty else { return Edit(state: state, links: [:], plain: false) }
        let before = string(lines) as NSString
        let safe = NSRange(location: min(max(0, range.location), before.length),
                           length: min(max(0, range.length), before.length - min(max(0, range.location), before.length)))
        var s = state
        var links: [String: String] = [:]
        if safe.length > 0 {
            let a = caret(at: safe.location, in: lines), b = caret(at: NSMaxRange(safe), in: lines)
            s = deleted(from: a, to: b, s)
        } else {
            s.caret = caret(at: safe.location, in: lines)
        }
        if !text.isEmpty {
            let key: PageKeys.Key = text == "\n" ? .return
                : text.count == 1 && !text.contains("\n") ? .type(text) : .paste(text)
            switch PageKeys.press(key, s, newID: newID) {
            case .plain: s = PageKeys.plainly(key, s)
            case .changed(let change):
                s = change.state
                links = change.links
            }
        }
        // The text view's own change: the same words in the same lines (or one of them).
        let native = before.replacingCharacters(in: safe, with: text)
        let plain = links.isEmpty && s.selected == state.selected && sameShape(lines, s.lines)
            && string(s.lines) == native && index(of: s.caret, in: s.lines) == safe.location + (text as NSString).length
        return Edit(state: s, links: links, plain: plain)
    }

    /// Backspace (no selection: `PageKeys`' rules; a selection: deleted).
    public static func backspace(_ range: NSRange, in state: PageKeys.State, newID: () -> String = { UUIDv7.generate() }) -> Edit {
        if range.length > 0 { return replace(range, with: "", in: state, newID: newID) }
        var s = state
        s.caret = caret(at: range.location, in: state.lines)
        let before = string(state.lines) as NSString
        switch PageKeys.press(.backspace, s, newID: newID) {
        case .plain:
            let after = PageKeys.plainly(.backspace, s)
            let i = index(of: s.caret, in: s.lines)
            let gone = i > 0 ? before.rangeOfComposedCharacterSequence(at: i - 1) : NSRange(location: 0, length: 0)
            let plain = sameShape(state.lines, after.lines) && string(after.lines) == before.replacingCharacters(in: gone, with: "")
            return Edit(state: after, links: [:], plain: plain && after.selected == state.selected)
        case .changed(let change):
            return Edit(state: change.state, links: change.links, plain: false)
        }
    }

    /// The page with everything from `a` to `b` taken out (`PageKeys.deleting`; writing only
    /// as text), the caret where it was.
    static func deleted(from a: PageKeys.Caret, to b: PageKeys.Caret, _ state: PageKeys.State) -> PageKeys.State {
        switch PageKeys.deleting(from: a, to: b, state) {
        case .changed(let change): return change.state
        case .plain:
            var s = state
            let first = s.lines[a.line], last = s.lines[b.line]
            let head = PageKeys.replacing(first, NSRange(location: a.offset, length: first.length - a.offset), with: "")
            let tail = PageKeys.replacing(last, NSRange(location: 0, length: b.offset), with: "")
            let kept = a.line == b.line
                ? PageKeys.replacing(first, NSRange(location: a.offset, length: b.offset - a.offset), with: "")
                : PageKeys.joined(head, tail)
            s.lines.replaceSubrange(a.line...b.line, with: [kept])
            s.caret = a
            s.selected = nil
            s.shortcut = nil
            return s
        }
    }

    /// The same lines, block for block (their words may differ).
    static func sameShape(_ a: [PageKeys.Line], _ b: [PageKeys.Line]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.block == y.block && x.kind == y.kind && x.style == y.style && x.ref == y.ref && x.done == y.done
        }
    }

    // MARK: Copying

    /// The lines a range of the run takes in: writing and subtask titles cut to it (a subtask
    /// only partly in it is its words, as writing), the dividers, links and files wholly in it.
    public static func slice(_ range: NSRange, of lines: [PageKeys.Line]) -> [PageKeys.Line] {
        guard !lines.isEmpty, range.length > 0 else { return [] }
        let a = caret(at: range.location, in: lines), b = caret(at: NSMaxRange(range), in: lines)
        var out: [PageKeys.Line] = []
        for i in a.line...b.line {
            let line = lines[i]
            let start = i == a.line ? a.offset : 0
            let end = i == b.line ? b.offset : length(of: line)
            if line.isObject {
                if start == 0, end >= 1 { out.append(line) }
                continue
            }
            let whole = start == 0 && end >= line.length
            var cut = PageKeys.replacing(line, NSRange(location: end, length: line.length - end), with: "")
            cut = PageKeys.replacing(cut, NSRange(location: 0, length: start), with: "")
            if line.kind == .subtask, !whole {
                cut = .text(cut.text, block: line.block)
            }
            // A line the range only touches at its edge (from the end of one, to the start of
            // the next) isn't in it.
            let edge = a.line != b.line && (i == a.line && start >= line.length || i == b.line && end == 0)
            if !edge { out.append(cut) }
        }
        return out
    }

    /// A range of the page as Markdown (as Copy Page as Markdown writes the whole page),
    /// subtasks with their titles as the lines have them.
    public static func markdown(_ range: NSRange, of lines: [PageKeys.Line], children: PageChildren) -> String {
        let cut = slice(range, of: lines)
        let blocks = PageKeys.blocks(cut)
        // Only the rows the range takes in (the others would be drawn after it), titles as drawn.
        let refs = Set(cut.compactMap { $0.ref?.lowercased() })
        var mine = children
        mine.subtasks = cut.compactMap { line -> SubtaskRecord? in
            guard line.kind == .subtask, let ref = line.ref else { return nil }
            return SubtaskRecord(id: ref, revision: 0, taskID: "", listID: "", title: line.text, completed: line.done, position: "", createdByID: nil)
        }
        mine.files = children.files.filter { refs.contains($0.id.lowercased()) }
        mine.links = children.links.filter { refs.contains($0.id.lowercased()) }
        return PageText.markdown(blocks, mine)
    }
}
