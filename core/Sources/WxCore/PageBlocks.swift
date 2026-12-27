import Foundation

// A page's blocks as values, the edits on them, and how a page draws.
// The rules are fixtures/pages.json (docs/architecture.md, ### page); the
// server's NIF passes the same cases.

/// One block of a page: writing (`text`, with an optional style and marks),
/// a divider, or a subtask, file or link placed by its row's id (`ref`). A
/// `note` block (from when notes were rows) still reads, but draws nothing.
public struct PageBlock: Hashable, Sendable, Codable {
    public enum Kind: String, CaseIterable, Sendable, Codable {
        case text, divider, subtask, file, link, note

        /// A row of the to-do's (subtask, file, link; note, which no longer draws).
        public var isChild: Bool { ![.text, .divider].contains(self) }
    }

    public enum Style: String, CaseIterable, Sendable, Codable {
        case heading, subheading, bullet, number, quote

        /// Each line is an item (bullet, number, quote).
        public var isList: Bool { [.bullet, .number, .quote].contains(self) }
    }

    public var id: String
    public var kind: Kind
    /// Text blocks: the writing (nil on other kinds).
    public var text: String?
    /// Text blocks: heading, subheading, bullet, number, quote (nil: a paragraph).
    public var style: Style?
    /// Text blocks: bold, italic, code and underline, sorted by start then name (nil: none).
    public var marks: [PageMark]?
    /// Subtask, file, link and note blocks: the row's id.
    public var ref: String?

    public init(id: String, kind: Kind, text: String? = nil, style: Style? = nil, marks: [PageMark]? = nil, ref: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = kind == .text ? (text ?? "") : nil
        self.style = kind == .text ? style : nil
        self.marks = kind == .text ? PageMark.normalized(marks ?? []) : nil
        self.ref = kind.isChild ? ref : nil
    }

    /// A text block.
    public static func text(_ text: String, style: Style? = nil, marks: [PageMark] = [], id: String = UUIDv7.generate()) -> PageBlock {
        PageBlock(id: id, kind: .text, text: text, style: style, marks: marks)
    }

    /// A block that places a row.
    public static func child(_ kind: Kind, ref: String, id: String = UUIDv7.generate()) -> PageBlock {
        PageBlock(id: id, kind: kind, ref: ref)
    }

    public static func divider(id: String = UUIDv7.generate()) -> PageBlock {
        PageBlock(id: id, kind: .divider)
    }

    public var isText: Bool { kind == .text }

    /// Its marks, never nil.
    public var allMarks: [PageMark] { marks ?? [] }

    /// A text block with nothing but whitespace.
    public var isBlank: Bool { kind == .text && PageText.isBlank(text ?? "") }

    enum CodingKeys: String, CodingKey { case id, kind, text, style, marks, ref }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), kind: try c.decode(Kind.self, forKey: .kind),
                  text: try c.decodeIfPresent(String.self, forKey: .text), style: try c.decodeIfPresent(Style.self, forKey: .style),
                  marks: try c.decodeIfPresent([PageMark].self, forKey: .marks), ref: try c.decodeIfPresent(String.self, forKey: .ref))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(style, forKey: .style)
        try c.encodeIfPresent(marks, forKey: .marks)
        try c.encodeIfPresent(ref, forKey: .ref)
    }
}

/// Bold, italic, code or underline over characters `start..<end` of a text block
/// (counted in Unicode scalars).
public struct PageMark: Hashable, Sendable, Codable {
    /// (A client that doesn't know a name leaves that mark out: it draws the text plain.)
    public enum Name: String, CaseIterable, Sendable, Codable { case bold, italic, code, underline }
    public var name: Name
    public var start: Int
    public var end: Int

    public init(_ name: Name, _ start: Int, _ end: Int) {
        self.name = name
        self.start = start
        self.end = end
    }

    /// Sorted by start then name, touching or overlapping ranges of one name
    /// joined, empty ones left out; nil when there are none.
    public static func normalized(_ marks: [PageMark]) -> [PageMark]? {
        var out: [PageMark] = []
        for name in Name.allCases {
            var ranges = marks.filter { $0.name == name && $0.end > $0.start }.sorted { $0.start < $1.start }
            var merged: [PageMark] = []
            while !ranges.isEmpty {
                var m = ranges.removeFirst()
                while let next = ranges.first, next.start <= m.end { m.end = max(m.end, next.end); ranges.removeFirst() }
                merged.append(m)
            }
            out += merged
        }
        out.sort { $0.start != $1.start ? $0.start < $1.start : $0.name.rawValue < $1.name.rawValue }
        return out.isEmpty ? nil : out
    }
}

/// An edit to a page (fixtures/pages.json, `edits`). Decodes from and
/// encodes to the fixtures' JSON: `{"op": "set_text", "block": …, "text": …}`.
public enum PageEdit: Equatable, Sendable, Codable {
    /// The text block's text, written as the smallest text edits.
    case setText(block: String, text: String)
    /// The text block's style (nil: a paragraph).
    case setStyle(block: String, style: PageBlock.Style?)
    /// Marks `start..<end` of the text block with `name` (on) or clears it.
    case mark(block: String, name: PageMark.Name, start: Int, end: Int, on: Bool)
    /// A block after `after` (nil: at the start; one that isn't there: at the end).
    case insert(after: String?, block: PageBlock)
    /// Blocks at the end.
    case append([PageBlock])
    /// The block's text becomes `before`, `insert` goes after it, then a new text block `afterID` holding `after`.
    case split(block: String, before: String, insert: PageBlock, after: String, afterID: String)
    /// The block goes; the text blocks it leaves side by side join into the first.
    case remove(block: String)
    /// The block goes after `after` (nil: the start).
    case move(block: String, after: String?)
    /// The block points at another row.
    case setRef(block: String, ref: String)

    enum CodingKeys: String, CodingKey { case op, block, text, style, name, start, end, on, after, blocks, before, insert, after_id, ref }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let op = try c.decode(String.self, forKey: .op)
        switch op {
        case "set_text": self = .setText(block: try c.decode(String.self, forKey: .block), text: try c.decode(String.self, forKey: .text))
        case "set_style": self = .setStyle(block: try c.decode(String.self, forKey: .block), style: try c.decodeIfPresent(PageBlock.Style.self, forKey: .style))
        case "mark":
            self = .mark(block: try c.decode(String.self, forKey: .block), name: try c.decode(PageMark.Name.self, forKey: .name),
                         start: try c.decode(Int.self, forKey: .start), end: try c.decode(Int.self, forKey: .end), on: try c.decode(Bool.self, forKey: .on))
        case "insert": self = .insert(after: try c.decodeIfPresent(String.self, forKey: .after), block: try c.decode(PageBlock.self, forKey: .block))
        case "append": self = .append(try c.decode([PageBlock].self, forKey: .blocks))
        case "split":
            self = .split(block: try c.decode(String.self, forKey: .block), before: try c.decode(String.self, forKey: .before),
                          insert: try c.decode(PageBlock.self, forKey: .insert), after: try c.decode(String.self, forKey: .after),
                          afterID: try c.decode(String.self, forKey: .after_id))
        case "remove": self = .remove(block: try c.decode(String.self, forKey: .block))
        case "move": self = .move(block: try c.decode(String.self, forKey: .block), after: try c.decodeIfPresent(String.self, forKey: .after))
        case "set_ref": self = .setRef(block: try c.decode(String.self, forKey: .block), ref: try c.decode(String.self, forKey: .ref))
        default: throw DecodingError.dataCorruptedError(forKey: .op, in: c, debugDescription: "unknown page op \(op)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .setText(let block, let text):
            try c.encode("set_text", forKey: .op); try c.encode(block, forKey: .block); try c.encode(text, forKey: .text)
        case .setStyle(let block, let style):
            try c.encode("set_style", forKey: .op); try c.encode(block, forKey: .block); try c.encode(style, forKey: .style)
        case .mark(let block, let name, let start, let end, let on):
            try c.encode("mark", forKey: .op); try c.encode(block, forKey: .block); try c.encode(name, forKey: .name)
            try c.encode(start, forKey: .start); try c.encode(end, forKey: .end); try c.encode(on, forKey: .on)
        case .insert(let after, let block):
            try c.encode("insert", forKey: .op); try c.encode(after, forKey: .after); try c.encode(block, forKey: .block)
        case .append(let blocks):
            try c.encode("append", forKey: .op); try c.encode(blocks, forKey: .blocks)
        case .split(let block, let before, let insert, let after, let afterID):
            try c.encode("split", forKey: .op); try c.encode(block, forKey: .block); try c.encode(before, forKey: .before)
            try c.encode(insert, forKey: .insert); try c.encode(after, forKey: .after); try c.encode(afterID, forKey: .after_id)
        case .remove(let block):
            try c.encode("remove", forKey: .op); try c.encode(block, forKey: .block)
        case .move(let block, let after):
            try c.encode("move", forKey: .op); try c.encode(block, forKey: .block); try c.encode(after, forKey: .after)
        case .setRef(let block, let ref):
            try c.encode("set_ref", forKey: .op); try c.encode(block, forKey: .block); try c.encode(ref, forKey: .ref)
        }
    }
}

// MARK: - Drawing

/// A to-do's children, as a page draws them. Note rows aren't among them:
/// notes are gone, and old ones never draw.
public struct PageChildren: Sendable, Equatable {
    public var subtasks: [SubtaskRecord]
    public var files: [FileRecord]
    public var links: [LinkRecord]

    public init(subtasks: [SubtaskRecord] = [], files: [FileRecord] = [], links: [LinkRecord] = []) {
        self.subtasks = subtasks
        self.files = files
        self.links = links
    }

    /// Without the files drawn elsewhere (a file item's own file, above its page), by id.
    public func hiding(_ ids: Set<String>) -> PageChildren {
        guard !ids.isEmpty else { return self }
        let lower = Set(ids.map { $0.lowercased() })
        var copy = self
        copy.files.removeAll { lower.contains($0.id.lowercased()) }
        return copy
    }

    /// With a subtask typed on the page but not made yet ("[] " on an empty
    /// line, / ▸ Subtask): an untitled row for each of `refs` that isn't here,
    /// so its block draws its box and title field at once. Its row is made
    /// when it gets a title (a subtask needs one).
    public func adding(drafts refs: Set<String>, taskID: String, listID: String) -> PageChildren {
        let have = Set(subtasks.map { $0.id.lowercased() })
        let missing = refs.filter { !have.contains($0.lowercased()) }
        guard !missing.isEmpty else { return self }
        var copy = self
        for ref in missing.sorted() {
            // Last among the subtasks (they draw where their blocks are; this orders only unplaced rows).
            copy.subtasks.append(SubtaskRecord(id: ref, revision: 0, taskID: taskID, listID: listID, title: "", completed: false, position: "\u{7F}", createdByID: nil))
        }
        return copy
    }

    /// The row a child block points at (`ref` read lowercase), if it's here.
    public func child(_ kind: PageBlock.Kind, _ ref: String) -> PageChild? {
        let id = ref.lowercased()
        switch kind {
        case .subtask: return subtasks.first { $0.id.lowercased() == id }.map(PageChild.subtask)
        case .file: return files.first { $0.id.lowercased() == id }.map(PageChild.file)
        case .link: return links.first { $0.id.lowercased() == id }.map(PageChild.link)
        case .note, .text, .divider: return nil
        }
    }

    /// Every child in its usual order: subtasks by position then id, then files and links by id.
    public var ordered: [PageChild] {
        let byID = { (a: String, b: String) in Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8)) }
        let subtasks = subtasks.sorted { a, b in
            a.position == b.position ? byID(a.id, b.id) : Array(a.position.utf8).lexicographicallyPrecedes(Array(b.position.utf8))
        }
        return subtasks.map(PageChild.subtask) + files.sorted { byID($0.id, $1.id) }.map(PageChild.file)
            + links.sorted { byID($0.id, $1.id) }.map(PageChild.link)
    }
}

/// A subtask, file or link of the to-do.
public enum PageChild: Equatable, Sendable {
    case subtask(SubtaskRecord)
    case file(FileRecord)
    case link(LinkRecord)

    public var kind: PageBlock.Kind {
        switch self {
        case .subtask: .subtask
        case .file: .file
        case .link: .link
        }
    }

    /// The row's id as stored.
    public var id: String {
        switch self {
        case .subtask(let r): r.id
        case .file(let r): r.id
        case .link(let r): r.id
        }
    }

    /// Identifies the row on a page (kind and lowercase id).
    public var key: String { "\(kind.rawValue):\(id.lowercased())" }

    /// "[ ] title" or "[x] title", a file's name, a link's URL.
    public var plainText: String {
        switch self {
        case .subtask(let r): (r.completed ? "[x] " : "[ ] ") + r.title
        case .file(let r): r.name
        case .link(let r): r.url
        }
    }
}

/// One thing a page draws, in order (fixtures/pages.json, `draws`).
public enum PageDrawn: Equatable, Sendable {
    /// A text block that draws (it has words, or it's the last block).
    case text(PageBlock)
    case divider(block: String)
    /// A child: placed by `block`, or (nil) drawn after, as no block places it.
    case child(PageChild, block: String?)
    /// The place to write after everything (the document doesn't end with a text block).
    case end

    public var placed: Bool {
        if case .child(_, let block) = self { return block != nil }
        return true
    }

    /// The block it draws (nil for an unplaced child and the end).
    public var blockID: String? {
        switch self {
        case .text(let b): b.id
        case .divider(let id): id
        case .child(_, let id): id
        case .end: nil
        }
    }
}

/// The page's rules, the same on every client and the server (`Wx.PageText`).
public enum PageText {
    /// What the page draws, in order: the blocks that draw where they are
    /// (every text block, blank ones too: a blank line typed between two
    /// blocks stays), then every child no block drew, then `end` when the
    /// document doesn't end with a text block, or a child is drawn after it.
    public static func draw(_ blocks: [PageBlock], _ children: PageChildren) -> [PageDrawn] {
        var out: [PageDrawn] = []
        var drawn = Set<String>()
        for block in blocks {
            switch block.kind {
            case .text:
                out.append(.text(block))
            case .divider:
                out.append(.divider(block: block.id))
            case .note:
                continue  // Notes are gone: an old note block draws nothing.
            case .subtask, .file, .link:
                guard let ref = block.ref, let child = children.child(block.kind, ref), drawn.insert(child.key).inserted else { continue }
                out.append(.child(child, block: block.id))
            }
        }
        for child in children.ordered where !drawn.contains(child.key) { out.append(.child(child, block: nil)) }
        // Below a child drawn after the writing too: else there'd be no place to write under it.
        let lastIsWriting = if case .text = out.last { true } else { false }
        if blocks.last?.kind != .text || !lastIsWriting { out.append(.end) }
        return out
    }

    /// Whether the last writing place says "Write something here" while it's empty: nothing is
    /// written yet (files and links aren't writing, so it says it below them; a subtask, a
    /// divider or a line made something is).
    public static func showsHint(_ drawn: [PageDrawn]) -> Bool {
        drawn.allSatisfy {
            switch $0 {
            case .text(let b): b.isBlank && b.style == nil
            case .divider, .child(.subtask, _): false
            case .child, .end: true
            }
        }
    }

    /// The `plain_text` projection: the placed things drawn, in order, one per
    /// line (blank writing left out, styles as Markdown, marks left out).
    public static func plainText(_ blocks: [PageBlock], _ children: PageChildren) -> String {
        draw(blocks, children).compactMap { drawn -> String? in
            switch drawn {
            case .text(let b):
                guard !b.isBlank, let text = b.text else { return nil }
                return styled(text, b.style)
            case .divider: return "---"
            case .child(let child, let block): return block == nil ? nil : child.plainText
            case .end: return nil
            }
        }.joined(separator: "\n")
    }

    static func styled(_ text: String, _ style: PageBlock.Style?) -> String {
        let lines = text.components(separatedBy: "\n")
        switch style {
        case nil: return text
        case .heading: return "# " + text
        case .subheading: return "## " + text
        case .bullet, .number:
            // An item under another is indented to where the words above it start.
            var numbering = Numbering()
            return lines.map { line in
                let level = tabs(line), n = numbering.next(block: nil, level: level)
                return String(repeating: style == .bullet ? "  " : "   ", count: level) + (style == .bullet ? "- " : "\(n). ") + line.dropFirst(level)
            }.joined(separator: "\n")
        case .quote: return lines.map { "> " + $0 }.joined(separator: "\n")
        }
    }

    public static func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What a line typed at the start turns into: "[] ", "[ ] ", "- [ ] ",
    /// "-[] " (and "[x] " for a completed one) make a subtask. Returns whether
    /// it's done and the title after the prefix (maybe empty), or nil.
    public static func subtaskPrefix(_ line: String) -> (completed: Bool, title: String)? {
        guard let match = line.firstMatch(of: #/^\s*(?:-\s*)?\[( |x|X)?\] /#) else { return nil }
        let title = String(line[match.range.upperBound...])
        return (match.output.1.map { $0 != " " } ?? false, title)
    }

    /// "[ ] Book flights" → ("Book flights", false); "[x] Done" → ("Done", true); else nil.
    public static func subtaskLine(_ line: String) -> (title: String, completed: Bool)? {
        guard let (completed, rest) = subtaskPrefix(line) else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (title, completed)
    }

    /// A Markdown prefix typed at the start of a line: "# " heading, "## "
    /// subheading, "- " or "* " bullet, "1. " number, "> " quote. Returns the
    /// style and how many characters the prefix is.
    public static func stylePrefix(_ line: String) -> (style: PageBlock.Style, length: Int)? {
        for (prefix, style) in [("## ", PageBlock.Style.subheading), ("# ", .heading), ("- ", .bullet), ("* ", .bullet), ("1. ", .number), ("> ", .quote)]
        where line.hasPrefix(prefix) {
            // "- [ ] " is a subtask, not a bullet.
            if style == .bullet, subtaskPrefix(line) != nil { return nil }
            return (style, prefix.count)
        }
        return nil
    }

    /// An address on its own (a web address, "example.com/x", or an email
    /// address): the URL for a link block, or nil.
    public static func linkLine(_ line: String) -> String? {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.count > 3, !s.contains(where: \.isWhitespace) else { return nil }
        if let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil { return s }
        if s.firstMatch(of: /^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$/) != nil { return "mailto:" + s }
        if s.firstMatch(of: /^(www\.)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(\/\S*)?$/) != nil { return "https://" + s }
        return nil
    }
}

// MARK: - Writing as typed

/// One thing written text becomes (fixtures/pages.json, `writes`).
public enum PageWritten: Equatable, Sendable {
    case text(String, style: PageBlock.Style?, marks: [PageMark] = [])
    case subtask(title: String, completed: Bool)
    case link(url: String)
    case divider
}

/// Writing at the end of a page: its edits, and the rows its blocks place.
public struct PageWriting: Equatable, Sendable {
    public enum Row: Equatable, Sendable {
        case subtask(id: String, title: String, completed: Bool)
        case link(id: String, url: String)
    }
    public var edits: [PageEdit]
    public var rows: [Row]
}

extension PageText {
    /// What written text (`wx page write`, the write_page tool) becomes: Markdown,
    /// the way typing it in the apps would turn out. A "[ ] title" line (also
    /// "- [ ] ", "* [ ] ") a subtask, "---" (or "***", "___") a divider, an address
    /// on its own a link, "# " a heading, "## " (and deeper) a subheading, lines
    /// starting "- ", "* ", "+ ", "1. ", "1) " or "> " a list (side by side ones
    /// one block; indented items go under the ones above). Other lines stay writing,
    /// side by side ones one block, without blank lines at its edges. In writing,
    /// **bold**, *italic* and `code` become marks (`inline`). Lines inside ```
    /// fences stay writing as they are. The rules: fixtures/pages.json, `writes`.
    public static func written(_ text: String) -> [PageWritten] {
        typealias Line = (text: String, marks: [PageMark])
        var out: [PageWritten] = []
        var paragraph: [Line] = []
        var list: (style: PageBlock.Style, lines: [Line])?
        var indents: [Int] = []  // the list's levels, by how far in their items are
        func endList() {
            if let l = list { let (t, m) = joinedLines(l.lines); out.append(.text(t, style: l.style, marks: m)) }
            list = nil
            indents = []
        }
        /// An item's words with its level's tabs before them.
        func item(_ style: PageBlock.Style, _ indent: Int, _ words: String, _ marks: [PageMark]) -> Line {
            guard nests(style) else { return (words, marks) }
            while let last = indents.last, indent < last { indents.removeLast() }
            if indents.last != indent { indents.append(indent) }
            let level = min(indents.count - 1, deepest)
            let own = tabs(words)  // (a tab after "- " isn't a level)
            let shift = level - own
            return (String(repeating: "\t", count: level) + words.dropFirst(own), marks.map { PageMark($0.name, max(level, $0.start + shift), $0.end + shift) })
        }
        func endParagraph() {
            var lines = paragraph[...]
            while let f = lines.first, isBlank(f.text) { lines.removeFirst() }
            while let l = lines.last, isBlank(l.text) { lines.removeLast() }
            if !lines.isEmpty { let (t, m) = joinedLines(Array(lines)); out.append(.text(t, style: nil, marks: m)) }
            paragraph = []
        }
        func put(_ piece: PageWritten) { endList(); endParagraph(); out.append(piece) }
        func plain(_ line: Line) { endList(); paragraph.append(line) }

        var fenced = false
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fenced.toggle(); plain((line, [])); continue }
            if fenced { plain((line, [])); continue }
            if let (completed, rest) = writtenSubtask(line) {
                // A title has no marks: its Markdown's markers go.
                let title = inline(rest.trimmingCharacters(in: .whitespaces)).0
                if isBlank(title) { plain(("", [])) } else { put(.subtask(title: title, completed: completed)) }
            } else if trimmed.firstMatch(of: /^(?:-{3,}|\*{3,}|_{3,})$/) != nil {
                put(.divider)
            } else if let url = linkLine(autolink(line)) {
                put(.link(url: url))
            } else if let (style, rest, indent) = writtenStyle(line) {
                let (words, marks) = inline(trailingTrimmed(rest))
                if style == .heading || style == .subheading {
                    put(.text(words, style: style, marks: marks))
                } else if list != nil, list!.style == style || indent > 0 {
                    list!.lines.append(item(list!.style, indent, words, marks))
                } else {
                    endList(); endParagraph()
                    list = (style, [item(style, indent, words, marks)])
                }
            } else {
                plain(inline(trailingTrimmed(line)))
            }
        }
        endList(); endParagraph()
        return out
    }

    /// Whether text meant as several lines came with its line breaks typed as
    /// the two characters `\n` (an agent quoting `--text "a\nb"` in a shell):
    /// no line break in it, and a `\n` outside `code`. `wx page write` refuses
    /// it (it would be one line) unless asked to write it as it is.
    public static func typedNewlines(_ text: String) -> Bool {
        guard !text.contains(where: \.isNewline) else { return false }
        return text.replacing(/`[^`]*`/, with: "").contains("\\n")
    }

    /// Lines joined with newlines, each line's marks moved with it.
    static func joinedLines(_ lines: [(text: String, marks: [PageMark])]) -> (String, [PageMark]) {
        var marks: [PageMark] = []
        var offset = 0
        for line in lines {
            marks += line.marks.map { PageMark($0.name, $0.start + offset, $0.end + offset) }
            offset += line.text.unicodeScalars.count + 1
        }
        return (lines.map(\.text).joined(separator: "\n"), PageMark.normalized(marks) ?? [])
    }

    /// Without spaces and tabs at the end (Markdown's two-space line break).
    static func trailingTrimmed(_ s: String) -> String {
        var s = Substring(s)
        while let last = s.unicodeScalars.last, last == " " || last == "\t" { s = s.dropLast() }
        return String(s)
    }

    /// "<https://example.com>" alone on a line: the address inside (else the line).
    static func autolink(_ line: String) -> String {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("<"), s.hasSuffix(">"), s.count > 2 else { return line }
        return String(s.dropFirst().dropLast())
    }

    /// A subtask line as written: as typed (`subtaskPrefix`), or after "* " or "+ ".
    static func writtenSubtask(_ line: String) -> (completed: Bool, title: String)? {
        if let match = line.firstMatch(of: #/^\s*[*+]\s*(?=\[)/#) { return subtaskPrefix(String(line[match.range.upperBound...])) }
        return subtaskPrefix(line)
    }

    /// Inline Markdown in a line of writing: the words without the markers, and
    /// their marks (Unicode scalars, as marks count). `**bold**` or `__bold__`
    /// bold, `*italic*` or `_italic_` italic (`***both***`), `` `code` `` code
    /// (nothing inside it is read), with CommonMark's flanking rules, simply: a
    /// `*` or `_` with a space on both sides stays, and `_` inside a word
    /// (snake_case) stays. `\*`, `\_` and `` \` `` are the character itself. A
    /// `[text](url)` link is "text (url)" (pages have no link mark; just the url
    /// when they're the same); `<url>` the url. Web addresses stay as they are.
    public static func inline(_ line: String) -> (String, [PageMark]) {
        let src = Array(line.unicodeScalars)
        var out: [Unicode.Scalar] = []
        var delimiter: [Bool] = []  // a `*` or `_` that may open or close
        var marks: [PageMark] = []
        func emit<S: Sequence<Unicode.Scalar>>(_ s: S, delimiters: Bool = false) {
            for c in s { out.append(c); delimiter.append(delimiters && (c == "*" || c == "_")) }
        }
        func starts(_ prefix: String, at i: Int) -> Bool {
            let p = Array(prefix.unicodeScalars)
            return i + p.count <= src.count && Array(src[i..<(i + p.count)]) == p
        }
        func webAddress(at i: Int) -> Bool { starts("http://", at: i) || starts("https://", at: i) }
        var i = 0
        while i < src.count {
            let c = src[i]
            if c == "\\", i + 1 < src.count, "*_`".unicodeScalars.contains(src[i + 1]) {
                emit([src[i + 1]]); i += 2; continue
            }
            if c == "`" {
                var n = 0
                while i + n < src.count, src[i + n] == "`" { n += 1 }
                var j = i + n, close: Int?
                while j < src.count {
                    guard src[j] == "`" else { j += 1; continue }
                    var m = 0
                    while j + m < src.count, src[j + m] == "`" { m += 1 }
                    if m == n { close = j; break }
                    j += m
                }
                if let close {
                    let start = out.count
                    emit(src[(i + n)..<close])
                    marks.append(PageMark(.code, start, out.count))
                    i = close + n
                } else {
                    emit(src[i..<(i + n)]); i += n
                }
                continue
            }
            if c == "[", let close = src[(i + 1)...].firstIndex(where: { $0 == "]" || $0 == "[" }), src[close] == "]", close > i + 1,
               close + 1 < src.count, src[close + 1] == "(",
               let end = src[(close + 2)...].firstIndex(where: { $0 == ")" || isSpace($0) }), src[end] == ")", end > close + 2 {
                let words = src[(i + 1)..<close], url = src[(close + 2)..<end]
                emit(words, delimiters: true)
                if !words.elementsEqual(url) { emit(" (".unicodeScalars); emit(url); emit([")"]) }
                i = end + 1; continue
            }
            if c == "<", webAddress(at: i + 1), let end = src[(i + 1)...].firstIndex(where: { $0 == ">" || isSpace($0) }), src[end] == ">" {
                emit(src[(i + 1)..<end]); i = end + 1; continue
            }
            if webAddress(at: i), i == 0 || isSpace(src[i - 1]) || "(*_".unicodeScalars.contains(src[i - 1]) {
                var j = i
                while j < src.count, !isSpace(src[j]) { j += 1 }
                while j > i, src[j - 1] == "*" || src[j - 1] == "_" { j -= 1 }
                emit(src[i..<j]); i = j; continue
            }
            emit([c], delimiters: true); i += 1
        }

        // Runs of `*` or `_`, matched with the nearest opener of the same character and length.
        struct Run { let start: Int, end: Int, char: Unicode.Scalar }
        var stack: [Run] = []
        var matched: [(Run, Run)] = []
        var at = 0
        while at < out.count {
            guard delimiter[at] else { at += 1; continue }
            var end = at
            while end < out.count, delimiter[end], out[end] == out[at] { end += 1 }
            let run = Run(start: at, end: end, char: out[at])
            at = end
            guard run.end - run.start <= 3 else { continue }
            let prev = run.start > 0 ? out[run.start - 1] : nil, next = run.end < out.count ? out[run.end] : nil
            let left = next.map { !isSpace($0) && (!isPunctuation($0) || prev.map { isSpace($0) || isPunctuation($0) } ?? true) } ?? false
            let right = prev.map { !isSpace($0) && (!isPunctuation($0) || next.map { isSpace($0) || isPunctuation($0) } ?? true) } ?? false
            let opens = run.char == "*" ? left : left && (!right || prev.map(isPunctuation) ?? false)
            let closes = run.char == "*" ? right : right && (!left || next.map(isPunctuation) ?? false)
            if closes, let k = stack.lastIndex(where: { $0.char == run.char && $0.end - $0.start == run.end - run.start }) {
                matched.append((stack[k], run))
                stack.removeSubrange(k...)
            } else if opens {
                stack.append(run)
            }
        }
        var removed = Set<Int>()
        for (a, b) in matched { removed.formUnion(a.start..<a.end); removed.formUnion(b.start..<b.end) }
        var moved = [Int](repeating: 0, count: out.count + 1)
        for k in 0..<out.count { moved[k + 1] = moved[k] + (removed.contains(k) ? 0 : 1) }
        marks = marks.map { PageMark($0.name, moved[$0.start], moved[$0.end]) }
        for (a, b) in matched {
            let length = a.end - a.start
            if length != 2 { marks.append(PageMark(.italic, moved[a.end], moved[b.start])) }
            if length >= 2 { marks.append(PageMark(.bold, moved[a.end], moved[b.start])) }
        }
        var view = String.UnicodeScalarView()
        for (k, c) in out.enumerated() where !removed.contains(k) { view.append(c) }
        return (String(view), PageMark.normalized(marks) ?? [])
    }

    static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c.properties.generalCategory == .spaceSeparator }

    static func isPunctuation(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }

    /// Writing `text` at the end of a page of `blocks` (`wx page write`, the
    /// write_page tool), as `written` turns it out: the edits, and the rows
    /// to make for the subtasks and links they place (make those too).
    /// Writing first goes into the page's last block when that's writing of
    /// the same kind (a paragraph after a paragraph, a list after the same
    /// list; a blank block takes any), after a newline, its marks moved after
    /// what's there; the rest are new blocks at the end. A page that doesn't end with writing gets the rows
    /// no block places (`unplaced`, as they draw) placed first. New ids come
    /// from `newID`: for each new piece in order, its row's, then its block's.
    public static func writing(_ text: String, atEndOf blocks: [PageBlock], unplaced: [PageChild],
                               newID: () -> String = { UUIDv7.generate() }) -> PageWriting {
        var pieces = written(text)[...]
        guard !pieces.isEmpty else { return PageWriting(edits: [], rows: []) }
        var edits: [PageEdit] = []
        let last = blocks.last.flatMap { $0.isText ? $0 : nil }
        if let last, case .text(let words, let style, let marks) = pieces.first! {
            let old = last.text ?? ""
            func marked(after offset: Int) -> [PageEdit] {
                marks.map { .mark(block: last.id, name: $0.name, start: $0.start + offset, end: $0.end + offset, on: true) }
            }
            if isBlank(old) {
                edits.append(.setText(block: last.id, text: words))
                if last.style != style { edits.append(.setStyle(block: last.id, style: style)) }
                edits += marked(after: 0)
                pieces.removeFirst()
            } else if last.style == style, style != .heading, style != .subheading {
                edits.append(.setText(block: last.id, text: old + "\n" + words))
                edits += marked(after: old.unicodeScalars.count + 1)
                pieces.removeFirst()
            }
        }
        var added: [PageBlock] = last == nil ? unplaced.map { .child($0.kind, ref: $0.id, id: newID()) } : []
        var rows: [PageWriting.Row] = []
        for piece in pieces {
            switch piece {
            case .text(let words, let style, let marks): added.append(.text(words, style: style, marks: marks, id: newID()))
            case .divider: added.append(.divider(id: newID()))
            case .subtask(let title, let completed):
                let id = newID()
                rows.append(.subtask(id: id, title: title, completed: completed))
                added.append(.child(.subtask, ref: id, id: newID()))
            case .link(let url):
                let id = newID()
                rows.append(.link(id: id, url: url))
                added.append(.child(.link, ref: id, id: newID()))
            }
        }
        if !added.isEmpty { edits.append(.append(added)) }
        return PageWriting(edits: edits, rows: rows)
    }

    /// A line's Markdown list or heading, the words after it, and how far in it
    /// is (an item under another; a tab goes to the next multiple of 4). As typed
    /// (`stylePrefix`), and "### " or deeper a subheading, "+ " a bullet, any
    /// number then "." or ")" a numbered item.
    static func writtenStyle(_ line: String) -> (PageBlock.Style, String, indent: Int)? {
        if let (style, length) = stylePrefix(line) { return (style, String(line.dropFirst(length)), 0) }
        if let match = line.firstMatch(of: #/^#{3,6} /#) { return (.subheading, String(line[match.range.upperBound...]), 0) }
        if let match = line.firstMatch(of: #/^(\s*)(?:([-*+])|\d+[.)]) /#) {
            let indent = match.output.1.reduce(0) { $1 == "\t" ? ($0 / 4 + 1) * 4 : $0 + 1 }
            if indent == 0, match.output.2 != nil, match.output.2 != "+" { return nil }  // "- " and "* " are stylePrefix's
            return (match.output.2 == nil ? .number : .bullet, String(line[match.range.upperBound...]), indent)
        }
        return nil
    }
}

// MARK: - Edits as values

extension PageText {
    /// The blocks after the edits: the same rules as `PageDocument.apply`,
    /// on values (to work out edits before they're made).
    public static func applying(_ edits: [PageEdit], to blocks: [PageBlock]) -> [PageBlock] {
        var blocks = blocks
        for edit in edits { apply(edit, to: &blocks) }
        return blocks
    }

    static func apply(_ edit: PageEdit, to blocks: inout [PageBlock]) {
        func index(_ id: String?) -> Int? { id.flatMap { id in blocks.firstIndex { $0.id == id } } }
        func place(after: String?) -> Int { after == nil ? 0 : index(after).map { $0 + 1 } ?? blocks.count }
        switch edit {
        case .setText(let id, let text):
            guard let i = index(id), blocks[i].isText else { return }
            blocks[i].marks = PageMark.normalized(shift(blocks[i].allMarks, from: blocks[i].text ?? "", to: text))
            blocks[i].text = text
        case .setStyle(let id, let style):
            guard let i = index(id), blocks[i].isText else { return }
            blocks[i].style = style
        case .mark(let id, let name, let start, let end, let on):
            guard let i = index(id), blocks[i].isText else { return }
            blocks[i].marks = PageMark.normalized(marking(blocks[i].allMarks, name, start, end, on, length: (blocks[i].text ?? "").unicodeScalars.count))
        case .insert(let after, let block):
            guard index(block.id) == nil else { return }
            blocks.insert(block, at: place(after: after))
        case .append(let new):
            for block in new where index(block.id) == nil { blocks.append(block) }
        case .split(let id, let before, let insert, let after, let afterID):
            guard let i = index(id), blocks[i].isText else { return }
            apply(.setText(block: id, text: before), to: &blocks)
            blocks.insert(insert, at: i + 1)
            blocks.insert(.text(after, id: afterID), at: i + 2)
        case .remove(let id):
            guard let i = index(id) else { return }
            blocks.remove(at: i)
            joinRun(at: i, &blocks)
        case .move(let id, let after):
            guard let i = index(id), id != after else { return }
            let block = blocks.remove(at: i)
            blocks.insert(block, at: place(after: after))
        case .setRef(let id, let ref):
            guard let i = index(id), blocks[i].kind.isChild else { return }
            blocks[i].ref = ref
        }
    }

    /// The text blocks side by side around the gap before `i` that join: neighbours with the same
    /// style, in groups of two or more. A heading never takes in a list, nor a list the writing
    /// after it: joining keeps only the first block's style.
    static func runs(at i: Int, _ blocks: [(kind: PageBlock.Kind, style: PageBlock.Style?)]) -> [Range<Int>] {
        var start = i, end = i
        while start > 0, blocks[start - 1].kind == .text { start -= 1 }
        while end < blocks.count, blocks[end].kind == .text { end += 1 }
        var groups: [Range<Int>] = []
        var first = start
        while first < end {
            var next = first + 1
            while next < end, blocks[next].style == blocks[first].style { next += 1 }
            if next - first > 1 { groups.append(first..<next) }
            first = next
        }
        return groups
    }

    static func joined(_ parts: [(text: String, marks: [PageMark])]) -> (String, [PageMark]) {
        var text = ""
        var marks: [PageMark] = []
        var offset = 0
        for part in parts where !part.text.isEmpty {
            if !text.isEmpty { text += "\n"; offset += 1 }
            marks += part.marks.map { PageMark($0.name, $0.start + offset, $0.end + offset) }
            text += part.text
            offset += part.text.unicodeScalars.count
        }
        return (text, marks)
    }

    static func joinRun(at i: Int, _ blocks: inout [PageBlock]) {
        // From the last group back, so the earlier groups' places stay.
        for run in runs(at: i, blocks.map { ($0.kind, $0.style) }).reversed() {
            let (text, marks) = joined(blocks[run].map { ($0.text ?? "", $0.allMarks) })
            blocks[run.lowerBound].text = text
            blocks[run.lowerBound].marks = PageMark.normalized(marks)
            blocks.removeSubrange((run.lowerBound + 1)..<run.upperBound)
        }
    }

    /// Marks after a text changes from `old` to `new`, moved as the common
    /// start and end of the two say (marks don't grow at their ends).
    static func shift(_ marks: [PageMark], from old: String, to new: String) -> [PageMark] {
        let a = Array(old.unicodeScalars), b = Array(new.unicodeScalars)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let removedEnd = a.count - suffix, delta = b.count - a.count
        func moved(_ p: Int, isEnd: Bool) -> Int {
            // Typed where a mark starts or ends: it doesn't grow (the start moves, the end stays).
            if p == prefix, prefix == removedEnd { return isEnd ? p : p + delta }
            if p < prefix || (p == prefix && !isEnd) { return p }
            if p >= removedEnd { return p + delta }
            return prefix + (isEnd ? 0 : b.count - suffix - prefix)
        }
        return marks.map { PageMark($0.name, moved($0.start, isEnd: false), moved($0.end, isEnd: true)) }
            .map { PageMark($0.name, $0.start, max($0.start, $0.end)) }
    }

    static func marking(_ marks: [PageMark], _ name: PageMark.Name, _ start: Int, _ end: Int, _ on: Bool, length: Int) -> [PageMark] {
        let start = max(0, min(start, length)), end = max(start, min(end, length))
        guard end > start else { return marks }
        if on { return marks + [PageMark(name, start, end)] }
        return marks.flatMap { m -> [PageMark] in
            guard m.name == name, m.end > start, m.start < end else { return [m] }
            return [PageMark(name, m.start, start), PageMark(name, end, m.end)].filter { $0.end > $0.start }
        }
    }
}

// MARK: - Working out edits

extension PageText {
    /// The edits that turn `base` into `desired` (blocks with the same id are
    /// the same block): removes, inserts, the fewest moves, then text, style,
    /// marks and refs. Applying them to `base` gives `desired`.
    public static func edits(from base: [PageBlock], to desired: [PageBlock]) -> [PageEdit] {
        var seen = Set<String>()
        let desired = desired.filter { seen.insert($0.id).inserted }
        let wanted = Dictionary(desired.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [PageEdit] = []
        var sim = base
        func run(_ edit: PageEdit) { out.append(edit); apply(edit, to: &sim) }

        // Removes (from the end, so a join never needs a block removed later); a block of another kind is made again.
        for block in base.reversed() where wanted[block.id]?.kind != block.kind && sim.contains(where: { $0.id == block.id }) {
            run(.remove(block: block.id))
        }
        // Inserts, each after the one before it.
        for (i, block) in desired.enumerated() where !sim.contains(where: { $0.id == block.id }) {
            run(.insert(after: i == 0 ? nil : desired[i - 1].id, block: block))
        }
        // Moves: the longest run already in order stays; the rest go after the one before them.
        let positions = desired.map { d in sim.firstIndex { $0.id == d.id } ?? 0 }
        let keep = longestIncreasing(positions)
        for (i, block) in desired.enumerated() where !keep.contains(i) {
            run(.move(block: block.id, after: i == 0 ? nil : desired[i - 1].id))
        }
        // Contents.
        for block in desired {
            guard let now = sim.first(where: { $0.id == block.id }) else { continue }
            if block.isText {
                // Where text changes, marks are set again (how a text edit moves them is Automerge's to say).
                let retext = now.text != block.text
                let reset = retext && !(now.allMarks.isEmpty && block.allMarks.isEmpty)
                if retext { run(.setText(block: block.id, text: block.text ?? "")) }
                if now.style != block.style { run(.setStyle(block: block.id, style: block.style)) }
                let have = sim.first { $0.id == block.id }?.allMarks ?? []
                if reset || have != block.allMarks {
                    let length = (block.text ?? "").unicodeScalars.count
                    for name in Set(have.map(\.name) + now.allMarks.map(\.name)).union(block.allMarks.map(\.name)).sorted(by: { $0.rawValue < $1.rawValue })
                    where reset || have.filter({ $0.name == name }) != block.allMarks.filter({ $0.name == name }) {
                        if length > 0 { run(.mark(block: block.id, name: name, start: 0, end: length, on: false)) }
                        for m in block.allMarks where m.name == name { run(.mark(block: block.id, name: name, start: m.start, end: m.end, on: true)) }
                    }
                }
            } else if block.kind.isChild, now.ref != block.ref, let ref = block.ref {
                run(.setRef(block: block.id, ref: ref))
            }
        }
        return out
    }

    /// The indices of a longest strictly increasing subsequence.
    static func longestIncreasing(_ values: [Int]) -> Set<Int> {
        guard !values.isEmpty else { return [] }
        var tails: [Int] = []  // index into values
        var previous = Array(repeating: -1, count: values.count)
        for (i, v) in values.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if values[tails[mid]] < v { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var out = Set<Int>()
        var i = tails.last ?? -1
        while i >= 0 { out.insert(i); i = previous[i] }
        return out
    }
}
