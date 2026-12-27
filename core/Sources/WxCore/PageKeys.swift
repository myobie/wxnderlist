import Foundation

// MARK: - Keys on the page

/// What the keys do on a page (docs/architecture.md, "Writing on the page";
/// fixtures/pages.json, `keys`), the same on the Mac and the iPhone: given
/// the page as lines, the caret and a key, the page after it.
///
/// The page is a line per thing drawn: each line of writing (a text block of
/// three lines is three lines with its id), each subtask (its title), each
/// divider, link and file. Both editors draw lines: the Mac's text view has a
/// paragraph per line, the iPhone a field per text block (`lines(_:_:)`) and
/// a row per subtask. A key the page doesn't change (a letter, Return in the
/// middle of a paragraph, Backspace inside a line) is `.plain`: the text
/// view types it itself (`plainly` says how, for the tests).
public enum PageKeys {
    /// One line of the page.
    public struct Line: Equatable, Sendable {
        /// The block it's a line of (a text block's lines share it).
        public var block: String
        /// `text`, `subtask`, `divider`, `link` or `file`.
        public var kind: PageBlock.Kind
        /// Writing: heading, subheading, bullet, number, quote (nil: a paragraph).
        public var style: PageBlock.Style?
        /// A subtask's, link's or file's row.
        public var ref: String?
        /// The line's writing, or a subtask's title ("" for the others).
        public var text: String
        /// Writing: bold, italic, code and underline in this line (Unicode scalars from its start).
        public var marks: [PageMark]
        /// A subtask: ticked.
        public var done: Bool

        public init(block: String, kind: PageBlock.Kind, style: PageBlock.Style? = nil, ref: String? = nil, text: String = "",
                    marks: [PageMark] = [], done: Bool = false) {
            self.block = block
            self.kind = kind
            self.style = kind == .text ? style : nil
            self.ref = ref
            self.text = text
            self.marks = kind == .text ? PageMark.normalized(marks) ?? [] : []
            self.done = kind == .subtask && done
        }

        public static func text(_ text: String, style: PageBlock.Style? = nil, marks: [PageMark] = [], block: String) -> Line {
            Line(block: block, kind: .text, style: style, text: text, marks: marks)
        }

        public static func subtask(_ title: String, ref: String, done: Bool = false, block: String) -> Line {
            Line(block: block, kind: .subtask, ref: ref, text: title, done: done)
        }

        /// Writing (a paragraph or any style).
        public var isWriting: Bool { kind == .text }
        /// A divider, link or file: a block with no words of its own to type in.
        public var isObject: Bool { [.divider, .link, .file, .note].contains(kind) }
        public var length: Int { (text as NSString).length }
    }

    /// Where the caret is: a line, and an offset in its text (UTF-16).
    public struct Caret: Equatable, Sendable {
        public var line: Int
        public var offset: Int
        public init(line: Int, offset: Int) {
            self.line = line
            self.offset = offset
        }
    }

    /// The page as it was just before an automatic change (a shortcut made a
    /// heading, a subtask, a divider, a link or a mark), with what was typed
    /// in plainly: Backspace as the very next key puts it back.
    public struct Undo: Equatable, Sendable {
        public var lines: [Line]
        public var caret: Caret
    }

    /// The page and the caret, the block selected (its ring), and the shortcut just made.
    public struct State: Equatable, Sendable {
        public var lines: [Line]
        public var caret: Caret
        public var selected: String?
        public var shortcut: Undo?

        public init(lines: [Line], caret: Caret, selected: String? = nil, shortcut: Undo? = nil) {
            self.lines = lines
            self.caret = caret
            self.selected = selected
            self.shortcut = shortcut
        }
    }

    public enum Key: Equatable, Sendable {
        /// A character typed (a space, "-", "*" and "`" can make something).
        case type(String)
        /// Text pasted.
        case paste(String)
        /// Files pasted (their rows' ids): pictures, or files copied elsewhere.
        case files([String])
        case `return`
        /// Backspace.
        case backspace
        /// Forward delete (the Mac's fn-Delete).
        case delete
        /// Tab and ⇧Tab.
        case tab, backtab
    }

    /// What a key did.
    public enum Outcome: Equatable, Sendable {
        /// Nothing special: the text view types it as it would anywhere (and the
        /// selected block and the shortcut go).
        case plain
        /// The page after the key.
        case changed(Change)
    }

    public struct Change: Equatable, Sendable {
        public var state: State
        /// Links made from an address (row id → address): make these rows.
        public var links: [String: String]

        public init(state: State, links: [String: String] = [:]) {
            self.state = state
            self.links = links
        }
    }

    // MARK: The rules

    /// What `key` does on the page. New blocks' and rows' ids come from `newID`.
    public static func press(_ key: Key, _ state: State, newID: () -> String = { UUIDv7.generate() }) -> Outcome {
        var s = state
        guard !s.lines.isEmpty else { return .plain }
        s.caret = clamped(s.caret, s.lines)
        switch key {
        case .backspace: return backspace(s, newID)
        case .delete:
            s.shortcut = nil
            return forwardDelete(s, newID)
        case .return:
            s.shortcut = nil
            if let selected = s.selected { return .changed(Change(state: lineAbove(selected, s, newID))) }
            return pressedReturn(s, newID)
        case .type(let c):
            s.shortcut = nil
            s.selected = nil
            return typed(c, s, newID)
        case .paste(let text):
            s.shortcut = nil
            s.selected = nil
            return pasted(text, s, newID)
        case .files(let refs):
            s.shortcut = nil
            s.selected = nil
            return pastedFiles(refs, s, newID)
        case .tab, .backtab:
            guard let done = indenting(by: key == .tab ? 1 : -1, from: s.caret, to: s.caret, s) else { return .plain }
            return .changed(Change(state: done.state))
        }
    }

    /// What the text view does with a key the page leaves to it (`.plain`):
    /// a character goes in at the caret, Return breaks the line (the new line
    /// is the same block's), Backspace and Delete take one character (at a
    /// line's edge they join the lines, the second into the first's block).
    public static func plainly(_ key: Key, _ state: State) -> State {
        var s = state
        s.caret = clamped(s.caret, s.lines)
        s.selected = nil
        s.shortcut = nil
        let i = s.caret.line, at = s.caret.offset
        switch key {
        case .paste(let c) where c.contains("\n"):
            // Lines pasted: lines of the same block (and style), as the text view breaks them.
            let parts = c.components(separatedBy: "\n")
            var (a, b) = split(s.lines[i], at: at)
            a = inserting(parts[0], into: a, at: a.length)
            var middle = parts.dropFirst().dropLast().map { var l = a; l.text = $0; l.marks = []; return l }
            let caretOffset = (parts.last! as NSString).length
            b = inserting(parts.last!, into: b, at: 0)
            middle.append(b)
            s.lines.replaceSubrange(i...i, with: [a] + middle)
            s.caret = Caret(line: i + middle.count, offset: caretOffset)
        case .type(let c), .paste(let c):
            s.lines[i] = inserting(c, into: s.lines[i], at: at)
            s.caret.offset += (c as NSString).length
        case .return:
            let (a, b) = split(s.lines[i], at: at)
            s.lines[i] = a
            s.lines.insert(b, at: i + 1)
            s.caret = Caret(line: i + 1, offset: 0)
        case .backspace:
            if at > 0 {
                let ns = s.lines[i].text as NSString
                let r = ns.rangeOfComposedCharacterSequence(at: at - 1)
                s.lines[i] = replacing(s.lines[i], r, with: "")
                s.caret.offset = r.location
            } else if i > 0 {
                let offset = s.lines[i - 1].length
                s.lines[i - 1] = joined(s.lines[i - 1], s.lines[i])
                s.lines.remove(at: i)
                s.caret = Caret(line: i - 1, offset: offset)
            }
        case .delete:
            let ns = s.lines[i].text as NSString
            if at < ns.length {
                s.lines[i] = replacing(s.lines[i], ns.rangeOfComposedCharacterSequence(at: at), with: "")
            } else if i + 1 < s.lines.count {
                s.lines[i] = joined(s.lines[i], s.lines[i + 1])
                s.lines.remove(at: i + 1)
            }
        case .tab:
            s.lines[i] = inserting("\t", into: s.lines[i], at: at)
            s.caret.offset += 1
        case .files, .backtab:
            break
        }
        return s
    }

    // MARK: Typing

    static func typed(_ c: String, _ s: State, _ newID: () -> String) -> Outcome {
        let i = s.caret.line, at = s.caret.offset
        let line = s.lines[i]
        let before = (line.text as NSString).substring(to: at)
        let after = (line.text as NSString).substring(from: at)
        // What typing it plainly gives: Backspace right after a shortcut puts this back.
        let plain = plainly(.type(c), s)
        let undo = Undo(lines: plain.lines, caret: plain.caret)
        switch c {
        case " ":
            let typed = before + " "
            if line.kind == .subtask {
                // "[] " at the start of a subtask's title: it's one already; the prefix goes ("[x] " ticks it).
                guard isWholeSubtaskPrefix(typed), let (done, _) = PageText.subtaskPrefix(typed) else { return .plain }
                var out = s
                out.lines[i].text = after
                if done { out.lines[i].done = true }
                out.caret.offset = 0
                out.shortcut = undo
                return .changed(Change(state: out))
            }
            guard line.isWriting, line.style == nil || line.style?.isList == true else { return .plain }
            if isWholeSubtaskPrefix(typed), let (done, _) = PageText.subtaskPrefix(typed) {
                // "[] ", "[ ] ", "- [ ] ", "-[] " (and "[x] "): the line is a subtask at once, the rest of it its title.
                var out = s
                let sub = Line.subtask(after, ref: newID(), done: done, block: newID())
                out.lines = replacingLine(i, in: s.lines, with: [sub], newID)
                out.caret = Caret(line: i, offset: 0)
                out.shortcut = undo
                return .changed(Change(state: out))
            }
            if let (style, length) = PageText.stylePrefix(typed), length == (typed as NSString).length, style != line.style {
                // "# ", "## ", "- ", "* ", "1. ", "> ": the line takes the style, as a block of its own.
                var out = s
                var mine = line
                mine.text = after
                mine.marks = shifted(line.marks, from: line.text, to: after)
                mine.style = style
                mine.block = newID()
                out.lines = replacingLine(i, in: s.lines, with: [mine], newID, keepID: true)
                out.caret = Caret(line: i, offset: 0)
                out.shortcut = undo
                return .changed(Change(state: out))
            }
            return .plain
        case "-":
            // "---" (the line holds only that): a divider as the third "-" is typed.
            guard line.isWriting, line.style == nil || line.style?.isList == true, before == "--", after.isEmpty else { return .plain }
            var out = s
            let (lines, caret) = placing(Line(block: newID(), kind: .divider), for: i, in: s.lines, newID)
            out.lines = lines
            out.caret = caret
            out.shortcut = undo
            return .changed(Change(state: out))
        case "*", "`":
            guard line.isWriting, let (name, open, inner) = closingMark(before + c) else { return .plain }
            // The marks go, the words between get the mark (the caret after them). The closing
            // mark's last character is the one typed; for "**" the one before it is in the text.
            let ns = line.text as NSString
            let width = name == .bold ? 2 : 1
            let words = ns.substring(with: NSRange(location: open + width, length: inner))
            let newText = ns.substring(to: open) + words + ns.substring(from: at)
            var out = s
            var mine = line
            mine.marks = shifted(line.marks, from: line.text, to: newText)
            mine.text = newText
            let start = scalars(newText, upTo: open), end = scalars(newText, upTo: open + inner)
            mine.marks = PageMark.normalized(mine.marks + [PageMark(name, start, end)]) ?? []
            out.lines[i] = mine
            out.caret.offset = open + inner
            out.shortcut = undo
            return .changed(Change(state: out))
        default:
            return .plain
        }
    }

    /// "[] " and the rest are the whole of what's typed (not "a [] ").
    static func isWholeSubtaskPrefix(_ typed: String) -> Bool {
        PageText.subtaskPrefix(typed + "x")?.title == "x"
    }

    /// `**bold**`, `*italic*` or `` `code` `` closed at the end of `upto`: the mark, where its
    /// opening starts and how long the words inside are (UTF-16). A "*" right after a letter,
    /// a digit or another "*" doesn't open italic.
    static func closingMark(_ upto: String) -> (PageMark.Name, Int, Int)? {
        let patterns: [(Regex<(Substring, Substring)>, PageMark.Name)] = [
            (#/\*\*([^*\n]+)\*\*$/#, .bold), (#/\*([^*\s][^*\n]*)\*$/#, .italic), (#/`([^`\n]+)`$/#, .code),
        ]
        for (pattern, name) in patterns {
            guard let match = upto.firstMatch(of: pattern) else { continue }
            if name == .italic, match.range.lowerBound > upto.startIndex {
                let before = upto[upto.index(before: match.range.lowerBound)]
                if before == "*" || before.isLetter || before.isNumber { continue }
            }
            let open = NSRange(match.range, in: upto).location
            return (name, open, (String(match.output.1) as NSString).length)
        }
        return nil
    }

    // MARK: Paste

    static func pasted(_ text: String, _ s: State, _ newID: () -> String) -> Outcome {
        if let change = pastedMarkdown(text, s, newID) { return .changed(change) }
        let i = s.caret.line
        let line = s.lines[i]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An address alone on an empty line: a link block.
        guard line.isWriting, line.text.isEmpty, !trimmed.contains(where: \.isWhitespace), let url = PageText.linkLine(trimmed) else { return .plain }
        let plain = plainly(.paste(text), s)
        let ref = newID()
        var out = s
        let (lines, caret) = placing(Line(block: newID(), kind: .link, ref: ref), for: i, in: s.lines, newID)
        out.lines = lines
        out.caret = caret
        out.shortcut = Undo(lines: plain.lines, caret: plain.caret)
        return .changed(Change(state: out, links: [ref: url]))
    }

    /// Lines of Markdown pasted in writing (Copy Page as Markdown pasted back, say): when they're
    /// more than plain writing (a style, a mark, a subtask, a link, a divider, or several blocks),
    /// they're blocks (`PageText.written`) at the caret. The words before the caret stay in their
    /// block; those after it (and the block's lines below) go after the new blocks, a block of their
    /// own. The caret goes to the end of the last one (after a link or divider, a line to write on).
    static func pastedMarkdown(_ text: String, _ s: State, _ newID: () -> String) -> Change? {
        let i = s.caret.line
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard s.lines[i].isWriting, text.contains("\n") else { return nil }
        let pieces = PageText.written(text)
        let structured = pieces.count > 1 || pieces.contains {
            if case .text(_, let style, let marks) = $0 { return style != nil || !marks.isEmpty }
            return true
        }
        guard structured else { return nil }
        var made: [Line] = []
        var links: [String: String] = [:]
        for piece in pieces {
            switch piece {
            case .text(let t, let style, let marks):
                let block = newID()
                var start = 0
                for line in t.components(separatedBy: "\n") {
                    let count = line.unicodeScalars.count
                    let mine = marks.compactMap { m -> PageMark? in
                        let a = max(m.start, start), b = min(m.end, start + count)
                        return b > a ? PageMark(m.name, a - start, b - start) : nil
                    }
                    made.append(.text(line, style: style, marks: mine, block: block))
                    start += count + 1
                }
            case .subtask(let title, let completed):
                made.append(.subtask(title, ref: newID(), done: completed, block: newID()))
            case .link(let url):
                let ref = newID()
                made.append(Line(block: newID(), kind: .link, ref: ref))
                links[ref] = url
            case .divider:
                made.append(Line(block: newID(), kind: .divider))
            }
        }
        let line = s.lines[i]
        var end = i + 1
        while end < s.lines.count, s.lines[end].block == line.block { end += 1 }
        let (before, after) = split(line, at: s.caret.offset)
        let restID = newID()
        var rest = ([after] + s.lines[(i + 1)..<end]).map { l -> Line in var l = l; l.block = restID; return l }
        if rest.count == 1, rest[0].text.isEmpty { rest = [] }
        var lines = s.lines
        let head = before.text.isEmpty ? [] : [before]
        var caret = Caret(line: i + head.count + made.count - 1, offset: made.last.map { $0.isObject ? 0 : $0.length } ?? 0)
        if made.last?.isObject == true {
            if rest.first?.isWriting != true { rest.insert(.text("", block: newID()), at: 0) }
            caret = Caret(line: caret.line + 1, offset: 0)
        }
        lines.replaceSubrange(i..<end, with: head + made + rest)
        var out = s
        out.lines = lines
        out.caret = caret
        return Change(state: out, links: links)
    }

    /// Files go in where the caret is: in place of an empty line, else below the line (its words
    /// stay together). The caret goes to the line after them.
    static func pastedFiles(_ refs: [String], _ s: State, _ newID: () -> String) -> Outcome {
        let files = refs.map { Line(block: newID(), kind: .file, ref: $0) }
        guard let first = files.first else { return .plain }
        var lines = s.lines
        var i = s.caret.line
        if !(lines[i].isWriting && PageText.isBlank(lines[i].text)) {
            lines.insert(.text("", block: lines[i].isWriting ? lines[i].block : newID()), at: i + 1)
            i += 1
        }
        (lines, _) = placing(first, for: i, in: lines, newID)
        lines.insert(contentsOf: files.dropFirst(), at: i + 1)
        var out = s
        out.lines = lines
        out.caret = Caret(line: i + files.count, offset: 0)
        return .changed(Change(state: out))
    }

    // MARK: Return

    static func pressedReturn(_ s: State, _ newID: () -> String) -> Outcome {
        let i = s.caret.line, at = s.caret.offset
        let line = s.lines[i]
        var out = s
        switch line.kind {
        case .subtask:
            if PageText.isBlank(line.text) {
                // An empty subtask: a line of writing (the subtasks end here).
                (out.lines, out.caret) = toParagraph(i, s.lines, newID)
                return .changed(Change(state: out))
            }
            let ns = line.text as NSString
            if at == 0 {
                // At the start of a title: an empty subtask before it.
                out.lines.insert(.subtask("", ref: newID(), block: newID()), at: i)
                out.caret = Caret(line: i + 1, offset: 0)
                return .changed(Change(state: out))
            }
            let rest = ns.substring(from: at)
            out.lines[i].text = ns.substring(to: at)
            if PageText.isBlank(rest) { out.lines[i].text = line.text }
            // The next subtask: empty, or with the words after the caret.
            let title = PageText.isBlank(rest) ? "" : String(rest.drop { $0 == " " })
            out.lines.insert(.subtask(title, ref: newID(), block: newID()), at: i + 1)
            out.caret = Caret(line: i + 1, offset: 0)
            return .changed(Change(state: out))
        case .text:
            let atEnd = at == line.length
            let shortcuts = line.style == nil || line.style?.isList == true
            if atEnd, shortcuts, let (title, done) = PageText.subtaskLine(line.text) {
                // "[ ] title": a subtask, and an empty one after it for the next.
                let first = Line.subtask(title, ref: newID(), done: done, block: newID())
                let next = Line.subtask("", ref: newID(), block: newID())
                out.lines = replacingLine(i, in: s.lines, with: [first, next], newID)
                out.caret = Caret(line: i + 1, offset: 0)
                out.shortcut = Undo(lines: s.lines, caret: s.caret)
                return .changed(Change(state: out))
            }
            if atEnd, shortcuts, let prefix = PageText.subtaskPrefix(line.text) ?? PageText.subtaskPrefix(line.text + " "), PageText.isBlank(prefix.title) {
                // "[ ] " alone: the prefix goes, the line is left empty.
                out.lines[i].text = ""
                out.lines[i].marks = []
                out.caret.offset = 0
                return .changed(Change(state: out))
            }
            if atEnd, shortcuts, let url = PageText.linkLine(line.text) {
                // An address alone: a link block, and a line to write in after it.
                let ref = newID()
                (out.lines, out.caret) = placing(Line(block: newID(), kind: .link, ref: ref), for: i, in: s.lines, newID)
                out.shortcut = Undo(lines: s.lines, caret: s.caret)
                return .changed(Change(state: out, links: [ref: url]))
            }
            let level = PageText.level(line.text, line.style)
            if level > 0 {
                // An item under another: an empty one goes a level up, else the next is as deep.
                if line.length == level { return press(.backtab, s, newID: newID) }
                let (a, b) = split(line, at: max(at, level))
                out.lines[i] = a
                out.lines.insert(inserting(String(repeating: "\t", count: level), into: b, at: 0), at: i + 1)
                out.caret = Caret(line: i + 1, offset: level)
                return .changed(Change(state: out))
            }
            if line.style?.isList == true, line.text.isEmpty {
                // An empty item, anywhere in the list: it leaves the list (a paragraph); the items below stay a list.
                (out.lines, out.caret) = restyled(i, s.lines, nil, newID)
                return .changed(Change(state: out))
            }
            if line.style == .heading || line.style == .subheading {
                if at == 0, !line.text.isEmpty {
                    // At the start of a heading: an empty paragraph before it.
                    out.lines.insert(.text("", block: newID()), at: i)
                    out.caret = Caret(line: i + 1, offset: 0)
                    return .changed(Change(state: out))
                }
                // The words after the caret are a paragraph.
                let (a, b) = split(line, at: at)
                var below = s.lines[(i + 1)...].prefix { $0.block == line.block && $0.isWriting }.map { $0 }
                let id = newID()
                for k in below.indices { below[k].block = id }
                var paragraph = b
                paragraph.style = nil
                paragraph.block = newID()
                out.lines.replaceSubrange(i..<(i + 1 + below.count), with: [a, paragraph] + below)
                out.caret = Caret(line: i + 1, offset: 0)
                return .changed(Change(state: out))
            }
            return .plain
        default:
            // On a divider, link or file (the Mac's caret can be): before it, an empty line above;
            // after it, one below.
            if at == 0 { return .changed(Change(state: lineAbove(line.block, s, newID))) }
            out.lines.insert(.text("", block: newID()), at: i + 1)
            out.caret = Caret(line: i + 1, offset: 0)
            return .changed(Change(state: out))
        }
    }

    /// An empty line to write in above a block, the caret in it: another line of the paragraph
    /// there, or a paragraph of its own.
    public static func lineAbove(_ block: String, _ s: State, _ newID: () -> String = { UUIDv7.generate() }) -> State {
        var out = s
        out.selected = nil
        out.shortcut = nil
        guard let i = s.lines.firstIndex(where: { $0.block == block }) else { return out }
        let above = i > 0 ? s.lines[i - 1] : nil
        let id = if let above, above.isWriting, above.style == nil { above.block } else { newID() }
        out.lines.insert(.text("", block: id), at: i)
        out.caret = Caret(line: i, offset: 0)
        return out
    }

    // MARK: Backspace

    static func backspace(_ s: State, _ newID: () -> String) -> Outcome {
        // 1. Just after a shortcut: it's undone, what was typed comes back.
        if let undo = s.shortcut {
            return .changed(Change(state: State(lines: undo.lines, caret: clamped(undo.caret, undo.lines))))
        }
        // 2. A block selected: it goes (and its row).
        if let selected = s.selected { return .changed(Change(state: deleting(selected, s, newID))) }
        let i = s.caret.line, at = s.caret.offset
        let line = s.lines[i]
        var out = s
        // On a divider, link or file (the Mac's caret can be): it's selected.
        if line.isObject {
            out.selected = line.block
            return .changed(Change(state: out))
        }
        // An item under another: a level up.
        let level = PageText.level(line.text, line.style)
        if line.isWriting, level > 0, at <= level { return press(.backtab, s, newID: newID) }
        guard at == 0 else { return .plain }
        // 3. A list item: it leaves the list, a paragraph in place.
        // 4. A heading, subheading or quote line: a paragraph.
        if line.isWriting, line.style != nil {
            (out.lines, out.caret) = restyled(i, s.lines, nil, newID)
            return .changed(Change(state: out))
        }
        // 5. A subtask: a line of writing (its row goes).
        if line.kind == .subtask {
            (out.lines, out.caret) = toParagraph(i, s.lines, newID)
            return .changed(Change(state: out))
        }
        // 8. The very start of the page: nothing.
        guard i > 0 else { return .changed(Change(state: out)) }
        let above = s.lines[i - 1]
        // 6. After a divider, link or file: it's selected.
        if above.isObject {
            out.selected = above.block
            return .changed(Change(state: out))
        }
        // 6. After a subtask, and 7. after writing: this line joins the end of the one above (an empty one just goes).
        out.lines[i - 1] = joined(above, line)
        out.lines.remove(at: i)
        out.caret = Caret(line: i - 1, offset: above.length)
        return .changed(Change(state: out))
    }

    // MARK: Delete (forward)

    static func forwardDelete(_ s: State, _ newID: () -> String) -> Outcome {
        if let selected = s.selected { return .changed(Change(state: deleting(selected, s, newID))) }
        let i = s.caret.line, at = s.caret.offset
        let line = s.lines[i]
        var out = s
        if line.isObject {
            out.selected = line.block
            return .changed(Change(state: out))
        }
        guard at == line.length else { return .plain }
        guard i + 1 < s.lines.count else { return .changed(Change(state: out)) }
        let below = s.lines[i + 1]
        if below.isObject {
            out.selected = below.block
            return .changed(Change(state: out))
        }
        // Writing or a subtask below: it joins the end of this line, the caret stays.
        out.lines[i] = joined(line, below)
        out.lines.remove(at: i + 1)
        out.lines = joiningAround(i + 1, out.lines, removed: below)
        return .changed(Change(state: out))
    }

    // MARK: Changing lines

    /// Deletes a block (all its lines): the writing on both sides joins into the first.
    static func deleting(_ block: String, _ s: State, _ newID: () -> String) -> State {
        var out = s
        out.selected = nil
        guard let first = s.lines.firstIndex(where: { $0.block == block }) else { return out }
        let removed = s.lines[first]
        var lines = s.lines
        lines.removeAll { $0.block == block }
        lines = joiningAround(first, lines, removed: removed)
        var caret = s.caret
        if caret.line > first { caret.line -= s.lines.filter { $0.block == block }.count }
        else if caret.line == first { caret = Caret(line: min(first, max(0, lines.count - 1)), offset: 0) }
        if lines.isEmpty { lines = [.text("", block: newID())] }
        out.lines = lines
        out.caret = clamped(caret, lines)
        return out
    }

    /// After a line that wasn't writing went from before `i`: writing on both
    /// sides of the gap that's two blocks is one, the first's (as a removed
    /// block joins them in the document).
    static func joiningAround(_ i: Int, _ lines: [Line], removed: Line) -> [Line] {
        guard !removed.isWriting, i > 0, i < lines.count, lines[i - 1].isWriting, lines[i].isWriting,
              lines[i - 1].block != lines[i].block else { return lines }
        var out = lines
        let into = lines[i - 1], from = lines[i].block
        for k in i..<out.count where out[k].block == from {
            out[k].block = into.block
            out[k].style = into.style
        }
        return out
    }

    /// `b` joined onto the end of `a`: `a`'s block and look, `b`'s marks moved with its words
    /// (a subtask's title takes plain words).
    static func joined(_ a: Line, _ b: Line) -> Line {
        var out = a
        // (An item's level isn't part of its words.)
        let b = b.isWriting && PageText.nests(b.style) ? flattened(b) : b
        let offset = a.text.unicodeScalars.count
        out.text = a.text + b.text
        if a.isWriting, b.isWriting {
            out.marks = PageMark.normalized(a.marks + b.marks.map { PageMark($0.name, $0.start + offset, $0.end + offset) }) ?? []
        }
        return out
    }

    /// The line split at `at`: the first part keeps it, the second is a new line of the same block.
    static func split(_ line: Line, at: Int) -> (Line, Line) {
        let ns = line.text as NSString
        let cut = scalars(line.text, upTo: at)
        var a = line, b = line
        a.text = ns.substring(to: at)
        b.text = ns.substring(from: at)
        a.marks = line.marks.compactMap { m in m.start < cut ? PageMark(m.name, m.start, min(m.end, cut)) : nil }
        b.marks = line.marks.compactMap { m in m.end > cut ? PageMark(m.name, max(0, m.start - cut), m.end - cut) : nil }
        a.marks = PageMark.normalized(a.marks) ?? []
        b.marks = PageMark.normalized(b.marks) ?? []
        if line.kind == .subtask { b.done = false }
        return (a, b)
    }

    static func inserting(_ c: String, into line: Line, at: Int) -> Line {
        replacing(line, NSRange(location: at, length: 0), with: c)
    }

    static func replacing(_ line: Line, _ range: NSRange, with c: String) -> Line {
        var out = line
        out.text = (line.text as NSString).replacingCharacters(in: range, with: c)
        out.marks = shifted(line.marks, from: line.text, to: out.text)
        return out
    }

    static func shifted(_ marks: [PageMark], from old: String, to new: String) -> [PageMark] {
        PageMark.normalized(PageText.shift(marks, from: old, to: new)) ?? []
    }

    /// Line `i` replaced by `new`: the lines of its block above it stay the block's,
    /// the ones below are a block of their own (the same look). `keepID`: the first
    /// of `new` takes the block's id when nothing of the block is above it (else
    /// the lines below keep it).
    static func replacingLine(_ i: Int, in lines: [Line], with new: [Line], _ newID: () -> String, keepID: Bool = false) -> [Line] {
        var out = lines
        let block = lines[i].block
        let hasAbove = i > 0 && lines[i - 1].block == block
        var end = i + 1
        while end < lines.count, lines[end].block == block { end += 1 }
        var replacement = new
        if keepID, !hasAbove, !replacement.isEmpty { replacement[0].block = block }
        let belowID = hasAbove || (keepID && !replacement.isEmpty) ? newID() : block
        let below = lines[(i + 1)..<end].map { l -> Line in var l = l; l.block = belowID; return l }
        out.replaceSubrange(i..<end, with: replacement + below)
        return out
    }

    /// A divider or link in place of line `i`, and a line to write in after it:
    /// the next line of the block, else a new empty one. Returns the lines and the caret.
    static func placing(_ object: Line, for i: Int, in lines: [Line], _ newID: () -> String) -> ([Line], Caret) {
        let line = lines[i]
        let hasBelow = i + 1 < lines.count && lines[i + 1].block == line.block && lines[i + 1].isWriting
        var out = replacingLine(i, in: lines, with: [object], newID)
        if !hasBelow {
            out.insert(.text("", block: newID()), at: i + 1)
        }
        return (out, Caret(line: i + 1, offset: 0))
    }

    /// Line `i` (writing) with another style, as a block of its own: the block's
    /// lines above and below it stay the block's (those below a block of their own).
    static func restyled(_ i: Int, _ lines: [Line], _ style: PageBlock.Style?, _ newID: () -> String) -> ([Line], Caret) {
        var mine = lines[i]
        mine.style = style
        if i > 0, lines[i - 1].block == lines[i].block { mine.block = newID() }
        return (replacingLine(i, in: lines, with: [mine], newID, keepID: true), Caret(line: i, offset: 0))
    }

    /// A subtask as a line of writing (a paragraph): in the paragraph above it,
    /// else the one below; between two paragraphs, they join into one.
    static func toParagraph(_ i: Int, _ lines: [Line], _ newID: () -> String) -> ([Line], Caret) {
        var out = lines
        let above = i > 0 && lines[i - 1].isWriting && lines[i - 1].style == nil ? lines[i - 1] : nil
        let below = i + 1 < lines.count && lines[i + 1].isWriting && lines[i + 1].style == nil ? lines[i + 1] : nil
        let block = above?.block ?? below?.block ?? newID()
        out[i] = .text(lines[i].text, block: block)
        if let above, let below, below.block != above.block {
            for k in (i + 1)..<out.count where out[k].block == below.block { out[k].block = above.block }
        }
        return (out, Caret(line: i, offset: 0))
    }

    // MARK: Deleting a selection

    /// Backspace or Delete on a selection from `a` to `b` (`a` before `b`) that takes in
    /// more than writing: everything in it goes at once, the blocks with their rows. The
    /// writing before the selection and after it join (the first line's block). An object
    /// line (divider, link, file) counts as one character: offset 0 before it, 1 after.
    /// `.plain` when it's only writing (the text view deletes it as text).
    public static func deleting(from a: Caret, to b: Caret, _ state: State) -> Outcome {
        let lines = state.lines
        guard !lines.isEmpty, a.line >= 0, b.line < lines.count, a.line <= b.line else { return .plain }
        if (a.line...b.line).allSatisfy({ lines[$0].isWriting }) { return .plain }
        let first = lines[a.line], last = lines[b.line]
        func head(_ line: Line, _ at: Int) -> Line? {
            if line.isObject { return at >= 1 ? line : nil }
            // A subtask taken in from its very start goes, row and all.
            if line.kind == .subtask, at == 0, a.line < b.line { return nil }
            let at = min(at, line.length)
            return replacing(line, NSRange(location: at, length: line.length - at), with: "")
        }
        func tail(_ line: Line, _ at: Int) -> Line? {
            if line.isObject { return at == 0 ? line : nil }
            // A subtask's whole title taken in: it goes too.
            if line.kind == .subtask, at > 0, at >= line.length { return nil }
            let at = min(at, line.length)
            return replacing(line, NSRange(location: 0, length: at), with: "")
        }
        var kept: [Line] = []
        var caret: Caret
        if a.line == b.line {
            // One line that isn't writing: a subtask's words, or the object itself.
            if first.isObject {
                guard a.offset == 0, b.offset >= 1 else { return .plain }
            } else {
                let at = min(a.offset, first.length), end = min(b.offset, first.length)
                guard end > at else { return .plain }
                kept = [replacing(first, NSRange(location: at, length: end - at), with: "")]
            }
            caret = Caret(line: a.line, offset: first.isObject ? 0 : a.offset)
        } else {
            let h = head(first, a.offset), t = tail(last, b.offset)
            if let h, let t, !h.isObject, t.isWriting {
                // Writing (or a subtask's title) before, writing after: one line.
                kept = [joined(h, t)]
            } else {
                kept = [h, t].compactMap { $0 }
            }
            caret = Caret(line: a.line, offset: h.map { $0.isObject ? 0 : $0.length } ?? 0)
            if let h, h.isObject { caret = Caret(line: a.line + 1, offset: 0) }
        }
        var out = state
        out.lines.replaceSubrange(a.line...b.line, with: kept)
        // All of it went: the writing on both sides is one block, the first's.
        if kept.isEmpty, let gone = lines[a.line...b.line].first(where: { !$0.isWriting }) {
            out.lines = joiningAround(a.line, out.lines, removed: gone)
        }
        if out.lines.isEmpty { out.lines = [.text("", block: UUIDv7.generate())] }
        out.caret = clamped(caret, out.lines)
        out.selected = nil
        out.shortcut = nil
        return .changed(Change(state: out))
    }

    // MARK: Helpers

    public static func clamped(_ c: Caret, _ lines: [Line]) -> Caret {
        guard !lines.isEmpty else { return Caret(line: 0, offset: 0) }
        let line = min(max(0, c.line), lines.count - 1)
        return Caret(line: line, offset: min(max(0, c.offset), lines[line].length))
    }

    /// Unicode scalars in the first `utf16` code units of `s`.
    static func scalars(_ s: String, upTo utf16: Int) -> Int {
        let i = String.Index(utf16Offset: max(0, min(utf16, s.utf16.count)), in: s)
        return s.unicodeScalars[..<i].count
    }
}

// MARK: - Lines and blocks

extension PageKeys {
    /// The page's lines, as it draws them (`PageText.draw`, the blocks it places):
    /// each line of writing, each subtask (`titles`: titles being typed, by
    /// lowercase id), divider, link and file. Rows no block places aren't lines.
    public static func lines(_ blocks: [PageBlock], _ children: PageChildren, titles: [String: String] = [:]) -> [Line] {
        var out: [Line] = []
        for drawn in PageText.draw(blocks, children) where drawn.placed {
            switch drawn {
            case .text(let b):
                let text = b.text ?? ""
                var start = 0
                for piece in text.components(separatedBy: "\n") {
                    let length = piece.unicodeScalars.count
                    let marks = b.allMarks.compactMap { m -> PageMark? in
                        let s = max(m.start, start), e = min(m.end, start + length)
                        return e > s ? PageMark(m.name, s - start, e - start) : nil
                    }
                    out.append(.text(piece, style: b.style, marks: marks, block: b.id))
                    start += length + 1
                }
            case .divider(let id):
                out.append(Line(block: id, kind: .divider))
            case .child(let child, let id):
                guard let id else { continue }
                switch child {
                case .subtask(let r): out.append(.subtask(titles[r.id.lowercased()] ?? r.title, ref: r.id, done: r.completed, block: id))
                case .file(let r): out.append(Line(block: id, kind: .file, ref: r.id))
                case .link(let r): out.append(Line(block: id, kind: .link, ref: r.id))
                }
            case .end:
                break
            }
        }
        return out
    }

    /// The blocks the lines are: side by side lines of one text block are one
    /// (joined by newlines). Blocks of `base` that drew no line (`drawn`: the
    /// blocks that did) stay where they were, after the block before them.
    public static func blocks(_ lines: [Line], keeping base: [PageBlock] = [], drawn: Set<String> = []) -> [PageBlock] {
        var out: [PageBlock] = []
        var seen = Set<String>()
        for line in lines {
            switch line.kind {
            case .text:
                if let last = out.last, last.id == line.block, last.isText {
                    let offset = (last.text ?? "").unicodeScalars.count + 1
                    out[out.count - 1].text = (last.text ?? "") + "\n" + line.text
                    out[out.count - 1].marks = PageMark.normalized(last.allMarks + line.marks.map { PageMark($0.name, $0.start + offset, $0.end + offset) })
                } else {
                    // A block id used twice (not side by side) is a new block the second time.
                    let id = seen.contains(line.block) ? UUIDv7.generate() : line.block
                    out.append(.text(line.text, style: line.style, marks: line.marks, id: id))
                }
            case .divider:
                out.append(.divider(id: line.block))
            case .subtask, .file, .link, .note:
                out.append(.child(line.kind, ref: line.ref ?? "", id: line.block))
            }
            seen.insert(line.block)
        }
        let ids = Set(out.map(\.id))
        for (i, block) in base.enumerated() where !ids.contains(block.id) && !drawn.contains(block.id) {
            let anchor = base[..<i].last { b in out.contains { $0.id == b.id } }
            let at = anchor.flatMap { a in out.firstIndex { $0.id == a.id } }.map { $0 + 1 } ?? 0
            out.insert(block, at: at)
        }
        return out
    }

    /// The rows a change took off the page (their lines went): "kind:lowercase id".
    public static func removedRows(from old: [Line], to new: [Line]) -> [(kind: PageBlock.Kind, ref: String)] {
        let now = Set(new.compactMap { l in l.ref.map { "\(l.kind.rawValue):\($0.lowercased())" } })
        var seen = Set<String>()
        return old.compactMap { l in
            guard let ref = l.ref, !l.isWriting else { return nil }
            let key = "\(l.kind.rawValue):\(ref.lowercased())"
            guard !now.contains(key), seen.insert(key).inserted else { return nil }
            return (l.kind, ref)
        }
    }

    /// Subtasks a change put on the page (not there before): their lines.
    public static func newSubtasks(from old: [Line], to new: [Line]) -> [Line] {
        let before = Set(old.compactMap { $0.kind == .subtask ? $0.ref?.lowercased() : nil })
        return new.filter { $0.kind == .subtask && !before.contains($0.ref?.lowercased() ?? "") }
    }

    /// Where a caret in a text block's text (UTF-16) is among the lines, and back.
    public static func caret(block: String, offset: Int, in lines: [Line]) -> Caret? {
        guard let first = lines.firstIndex(where: { $0.block == block }) else { return nil }
        var rest = offset, i = first
        while i + 1 < lines.count, lines[i + 1].block == block, rest > lines[i].length {
            rest -= lines[i].length + 1
            i += 1
        }
        return Caret(line: i, offset: min(max(0, rest), lines[i].length))
    }

    /// The caret as an offset in its block's text (UTF-16).
    public static func offset(of caret: Caret, in lines: [Line]) -> (block: String, offset: Int)? {
        guard caret.line >= 0, caret.line < lines.count else { return nil }
        let block = lines[caret.line].block
        var offset = caret.offset, i = caret.line
        while i > 0, lines[i - 1].block == block {
            i -= 1
            offset += lines[i].length + 1
        }
        return (block, offset)
    }
}
