import Automerge
import Foundation

/// A to-do's page as an Automerge document. The root key `block_map` is a map
/// from each block's id to the block (a map: `id`, `kind`, `position`, and
/// `text` with `style` and marks, or `ref`). Blocks are drawn in `position`
/// order (fractional-index strings, bytewise; then id).
///
/// A block's map never moves: a move only sets its `position`, so two people
/// moving one block at once leave it in one place, and words typed into a
/// block while someone moves it stay in it. Automerge lists have no move (a
/// move there is a delete and a copy), which is why this isn't a list.
/// Documents from before (a root `blocks` list) are read as they are and
/// turned into `block_map` on their first edit. See docs/architecture.md
/// (### page) and fixtures/pages.json (`edits`, `merges`).
public final class PageDocument: @unchecked Sendable {
    public let doc: Document

    /// A new page holding `blocks`.
    public init(blocks: [PageBlock] = []) throws {
        doc = Document()
        let map = try doc.putObject(obj: .ROOT, key: Self.mapKey, ty: .Map)
        var position: String?
        for block in blocks where (try? doc.get(obj: map, key: block.id)) == nil {
            let p = try FractionalIndex.keyAfter(position)
            try write(block, at: p, in: map)
            position = p
        }
    }

    /// An existing page from its saved bytes (one without blocks is empty).
    public init(bytes: Data) throws {
        doc = try Document(bytes)
    }

    static let mapKey = "block_map"
    static let legacyKey = "blocks"

    // MARK: Reading

    struct Entry {
        let map: ObjId
        let block: PageBlock
        var position: String
    }

    var blockMap: ObjId? {
        if case .Object(let id, .Map)? = try? doc.get(obj: .ROOT, key: Self.mapKey) { return id }
        return nil
    }

    /// The list pages had before `block_map`.
    var legacyList: ObjId? {
        if case .Object(let id, .List)? = try? doc.get(obj: .ROOT, key: Self.legacyKey) { return id }
        return nil
    }

    func string(_ obj: ObjId, _ key: String) -> String? {
        if case .Scalar(.String(let s))? = try? doc.get(obj: obj, key: key) { return s }
        return nil
    }

    func textObject(_ map: ObjId) -> ObjId? {
        if case .Object(let id, .Text)? = try? doc.get(obj: map, key: "text") { return id }
        return nil
    }

    /// The blocks in order, with their maps and positions. In `block_map`, an
    /// entry whose key isn't its block's id isn't read. In a legacy list, two
    /// with one id (a move there copies) read once, the first.
    func ordered() -> [Entry] {
        if let m = blockMap {
            let entries = ((try? doc.keys(obj: m)) ?? []).compactMap { key -> Entry? in
                guard case .Object(let map, .Map)? = try? doc.get(obj: m, key: key), let block = block(map), block.id == key else { return nil }
                return Entry(map: map, block: block, position: string(map, "position") ?? "")
            }
            return entries.sorted { a, b in
                a.position != b.position ? Array(a.position.utf8).lexicographicallyPrecedes(Array(b.position.utf8))
                    : Array(a.block.id.utf8).lexicographicallyPrecedes(Array(b.block.id.utf8))
            }
        }
        guard let list = legacyList else { return [] }
        var seen = Set<String>()
        return ((try? doc.values(obj: list)) ?? []).compactMap { value -> Entry? in
            guard case .Object(let map, .Map) = value, let block = block(map), seen.insert(block.id).inserted else { return nil }
            return Entry(map: map, block: block, position: "")
        }
    }

    func block(_ map: ObjId) -> PageBlock? {
        guard let id = string(map, "id"), let kind = string(map, "kind").flatMap(PageBlock.Kind.init(rawValue:)) else { return nil }
        switch kind {
        case .text:
            let textID = textObject(map)
            let text = textID.flatMap { try? doc.text(obj: $0) } ?? ""
            return PageBlock(id: id, kind: .text, text: text, style: string(map, "style").flatMap(PageBlock.Style.init(rawValue:)),
                             marks: textID.map(marks) ?? [])
        case .divider:
            return PageBlock(id: id, kind: .divider)
        case .subtask, .file, .link, .note:
            return PageBlock(id: id, kind: kind, ref: string(map, "ref") ?? "")
        }
    }

    func marks(_ text: ObjId) -> [PageMark] {
        ((try? doc.marks(obj: text)) ?? []).compactMap { m in
            guard let name = PageMark.Name(rawValue: m.name) else { return nil }
            switch m.value {
            case .Null, .Boolean(false): return nil
            default: return PageMark(name, Int(m.start), Int(m.end))
            }
        }
    }

    /// The page's blocks, in order.
    public var blocks: [PageBlock] { ordered().map(\.block) }

    // MARK: Editing

    /// Applies edits in order (an edit naming a block that isn't there does nothing).
    public func apply(_ edits: [PageEdit]) throws {
        for edit in edits { try apply(edit) }
    }

    /// The block map, made (from the legacy list, if there is one) when the page has none.
    func ensureMap() throws -> ObjId {
        if let m = blockMap { return m }
        let old = ordered()
        let m = try doc.putObject(obj: .ROOT, key: Self.mapKey, ty: .Map)
        var position: String?
        for entry in old {
            let p = try FractionalIndex.keyAfter(position)
            try write(entry.block, at: p, in: m)
            position = p
        }
        if legacyList != nil { try doc.delete(obj: .ROOT, key: Self.legacyKey) }
        return m
    }

    /// The block's map, if it's there.
    func entry(_ id: String?, in m: ObjId) -> (map: ObjId, block: PageBlock)? {
        guard let id, case .Object(let map, .Map)? = try? doc.get(obj: m, key: id), let block = block(map), block.id == id else { return nil }
        return (map, block)
    }

    /// The blocks in order, every position valid and after the one before
    /// (two blocks put in one place on two devices at once share a position;
    /// the later one moves just after the other).
    func repaired() throws -> [Entry] {
        var entries = ordered()
        var previous: String?
        for i in entries.indices {
            let p = entries[i].position
            if Self.valid(p), previous.map({ Self.before($0, p) }) ?? true { previous = p; continue }
            let next = entries[(i + 1)...].first { e in Self.valid(e.position) && (previous.map { Self.before($0, e.position) } ?? true) }?.position
            let fixed = try FractionalIndex.keyBetween(previous, next)
            try doc.put(obj: entries[i].map, key: "position", value: .String(fixed))
            entries[i].position = fixed
            previous = fixed
        }
        return entries
    }

    static func valid(_ key: String) -> Bool { !key.isEmpty && (try? FractionalIndex.validate(key)) != nil }

    static func before(_ a: String, _ b: String) -> Bool { Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8)) }

    /// A position just after `after` (nil: the start; a block that isn't there: the end), leaving out `moving`.
    func position(after: String?, moving: String? = nil) throws -> String {
        let entries = try repaired().filter { $0.block.id != moving }
        guard let after else { return try FractionalIndex.keyBetween(nil, entries.first?.position) }
        guard let i = entries.firstIndex(where: { $0.block.id == after }) else { return try FractionalIndex.keyAfter(entries.last?.position) }
        return try FractionalIndex.keyBetween(entries[i].position, i + 1 < entries.count ? entries[i + 1].position : nil)
    }

    public func apply(_ edit: PageEdit) throws {
        let m = try ensureMap()
        switch edit {
        case .setText(let id, let text):
            guard let e = entry(id, in: m), e.block.isText else { return }
            try setText(e.map, text)
        case .setStyle(let id, let style):
            guard let e = entry(id, in: m), e.block.isText else { return }
            if let style { try doc.put(obj: e.map, key: "style", value: .String(style.rawValue)) } else if string(e.map, "style") != nil { try doc.delete(obj: e.map, key: "style") }
        case .mark(let id, let name, let start, let end, let on):
            guard let e = entry(id, in: m), e.block.isText else { return }
            let text = try textObject(e.map) ?? doc.putObject(obj: e.map, key: "text", ty: .Text)
            let length = Int(doc.length(obj: text))
            let start = max(0, min(start, length)), end = max(start, min(end, length))
            guard end > start else { return }
            try doc.mark(obj: text, start: UInt64(start), end: UInt64(end), expand: .none, name: name.rawValue, value: on ? .Boolean(true) : .Null)
        case .insert(let after, let block):
            guard entry(block.id, in: m) == nil else { return }
            try write(block, at: position(after: after), in: m)
        case .append(let blocks):
            for block in blocks where entry(block.id, in: m) == nil {
                try write(block, at: FractionalIndex.keyAfter(repaired().last?.position), in: m)
            }
        case .split(let id, let before, let new, let after, let afterID):
            guard let e = entry(id, in: m), e.block.isText else { return }
            try setText(e.map, before)
            try apply(.insert(after: id, block: new))
            try apply(.insert(after: new.id, block: .text(after, id: afterID)))
        case .remove(let id):
            guard entry(id, in: m) != nil, let i = ordered().firstIndex(where: { $0.block.id == id }) else { return }
            try doc.delete(obj: m, key: id)
            try joinRun(at: i, in: m)
        case .move(let id, let after):
            guard id != after, let e = entry(id, in: m) else { return }
            try doc.put(obj: e.map, key: "position", value: .String(position(after: after, moving: id)))
        case .setRef(let id, let ref):
            guard let e = entry(id, in: m), e.block.kind.isChild else { return }
            try doc.put(obj: e.map, key: "ref", value: .String(ref))
        }
    }

    func setText(_ map: ObjId, _ text: String) throws {
        let obj = try textObject(map) ?? doc.putObject(obj: map, key: "text", ty: .Text)
        try doc.updateText(obj: obj, value: text)
    }

    /// Writes a block as a new map in the block map at `position`.
    func write(_ block: PageBlock, at position: String, in m: ObjId) throws {
        let map = try doc.putObject(obj: m, key: block.id, ty: .Map)
        try doc.put(obj: map, key: "id", value: .String(block.id))
        try doc.put(obj: map, key: "kind", value: .String(block.kind.rawValue))
        try doc.put(obj: map, key: "position", value: .String(position))
        switch block.kind {
        case .text:
            let text = try doc.putObject(obj: map, key: "text", ty: .Text)
            if let s = block.text, !s.isEmpty { try doc.updateText(obj: text, value: s) }
            if let style = block.style { try doc.put(obj: map, key: "style", value: .String(style.rawValue)) }
            for m in block.allMarks { try mark(text, m) }
        case .divider:
            break
        case .subtask, .file, .link, .note:
            try doc.put(obj: map, key: "ref", value: .String(block.ref ?? ""))
        }
    }

    func mark(_ text: ObjId, _ m: PageMark) throws {
        let length = Int(doc.length(obj: text))
        let start = max(0, min(m.start, length)), end = max(start, min(m.end, length))
        guard end > start else { return }
        try doc.mark(obj: text, start: UInt64(start), end: UInt64(end), expand: .none, name: m.name.rawValue, value: .Boolean(true))
    }

    /// After a remove at `i`: the text blocks side by side there join into the first.
    func joinRun(at i: Int, in m: ObjId) throws {
        let all = ordered()
        // From the last group back: each group's blocks are found by place in `all`, which a join
        // before it doesn't move.
        for run in PageText.runs(at: i, all.map { ($0.block.kind, $0.block.style) }).reversed() {
            try join(all[run], in: m)
        }
    }

    /// Joins text blocks side by side into the first: its style stays.
    func join(_ entries: ArraySlice<Entry>, in m: ObjId) throws {
        let first = entries.first!.map
        let blocks = entries.map(\.block)
        let (text, _) = PageText.joined(blocks.map { ($0.text ?? "", $0.allMarks) })
        // The first block's text keeps its own marks; the others' move with their text.
        let firstText = blocks.first?.text ?? ""
        try setText(first, text)
        if let textObj = textObject(first) {
            var offset = firstText.unicodeScalars.count
            var any = !firstText.isEmpty
            for block in blocks.dropFirst() {
                let s = block.text ?? ""
                guard !s.isEmpty else { continue }
                if any { offset += 1 }
                for mk in block.allMarks { try mark(textObj, PageMark(mk.name, mk.start + offset, mk.end + offset)) }
                offset += s.unicodeScalars.count
                any = true
            }
        }
        for block in blocks.dropFirst() { try doc.delete(obj: m, key: block.id) }
    }

    // MARK: Merging and saving

    /// Merges another copy of the same page (from the server or a peer).
    public func merge(_ other: PageDocument) throws { try doc.merge(other: other.doc) }

    public func merge(bytes: Data) throws { try merge(PageDocument(bytes: bytes)) }

    public func save() -> Data { doc.save() }

    public var heads: Set<ChangeHash> { doc.heads() }

    /// Changes made since `heads`, to send to other open copies.
    public func changes(since heads: Set<ChangeHash>) throws -> Data { try doc.encodeChangesSince(heads: heads) }

    public func apply(changes: Data) throws { try doc.applyEncodedChanges(encoded: changes) }

    /// Another page's blocks at the end of this one (two pages made for one
    /// to-do at once): blocks this page already has (by id, or a row it
    /// already places) and blank writing are left out; writing that follows
    /// writing joins it.
    public func append(from other: [PageBlock]) throws {
        let have = blocks
        let ids = Set(have.map(\.id))
        let placed = Set(have.compactMap { b in b.kind.isChild ? "\(b.kind.rawValue):\((b.ref ?? "").lowercased())" : nil })
        var adding = other.filter { b in
            !ids.contains(b.id) && !b.isBlank && !(b.kind.isChild && placed.contains("\(b.kind.rawValue):\((b.ref ?? "").lowercased())"))
        }
        if let last = have.last, last.isText, let first = adding.first, first.isText, first.style == nil || first.style == last.style {
            let (text, _) = PageText.joined([(last.text ?? "", []), (first.text ?? "", [])])
            let offset = text.unicodeScalars.count - (first.text ?? "").unicodeScalars.count
            try apply(.setText(block: last.id, text: text))
            for m in first.allMarks { try apply(.mark(block: last.id, name: m.name, start: m.start + offset, end: m.end + offset, on: true)) }
            adding.removeFirst()
        }
        if !adding.isEmpty { try apply(.append(adding)) }
    }
}
