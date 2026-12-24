import Foundation

/// What a page edited as one run of text writes, from the lines last written to the lines shown now:
/// the page's blocks, and the rows its subtasks, links and files are. The rules the iPhone's page
/// follows (`PageEditing`), for an editor that keeps only lines (Android's).
///
/// A subtask typed on the page isn't written until it has a title: its line stays on screen, and
/// its block and row are written together once it has one.
public struct PageOneWrites: Equatable, Sendable {
    /// A subtask to make: its row's id (the line's `ref`), title, whether it's done, and where among
    /// the subtasks it goes.
    public struct NewSubtask: Equatable, Sendable {
        public var ref: String
        public var title: String
        public var done: Bool
        public var placement: SyncEngine.Placement
    }

    /// The edits to the page's blocks (from `base`).
    public var page: [PageEdit] = []
    /// Subtasks to make, in the page's order.
    public var made: [NewSubtask] = []
    /// Subtasks whose titles changed: id → title (trimmed).
    public var titles: [String: String] = [:]
    /// Subtasks ticked or unticked: id → done.
    public var done: [String: Bool] = [:]
    /// Rows whose lines went (subtasks, links, files).
    public var removed: [Row] = []
    /// The lines as written: `new` without the subtasks waiting for a title. The next change starts from these.
    public var written: [PageKeys.Line] = []

    public struct Row: Equatable, Sendable {
        public var kind: PageBlock.Kind
        public var ref: String
    }

    public var isEmpty: Bool { page.isEmpty && made.isEmpty && titles.isEmpty && done.isEmpty && removed.isEmpty }

    /// `old`: the lines last written. `new`: the lines shown. `base`: the page's blocks as last
    /// written. `known`: the subtasks the store has (their ids).
    public static func between(_ old: [PageKeys.Line], _ new: [PageKeys.Line], base: [PageBlock], known: Set<String>) -> PageOneWrites {
        var out = PageOneWrites()
        let before = Dictionary(old.compactMap { l in l.kind == .subtask ? l.ref.map { ($0.lowercased(), l) } : nil }) { a, _ in a }
        // A new subtask with no title yet waits: neither its block nor its row is written.
        let waiting: (PageKeys.Line) -> Bool = { l in
            l.kind == .subtask && before[l.ref?.lowercased() ?? ""] == nil && l.text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let written = new.filter { !waiting($0) }
        out.written = written

        let blocks = PageKeys.blocks(written, keeping: base, drawn: Set(old.map(\.block)))
        if blocks != base { out.page = PageText.edits(from: base, to: blocks) }

        out.removed = PageKeys.removedRows(from: old, to: written).map { Row(kind: $0.kind, ref: $0.ref) }

        let fresh = written.filter { $0.kind == .subtask && before[$0.ref?.lowercased() ?? ""] == nil }.compactMap(\.ref)
        let placements = PageText.subtaskPlacements(refs: written.filter { $0.kind == .subtask }.compactMap(\.ref),
                                                    known: known, making: fresh)
        for line in written where line.kind == .subtask {
            guard let ref = line.ref else { continue }
            let title = line.text.trimmingCharacters(in: .whitespaces)
            guard let was = before[ref.lowercased()] else {
                out.made.append(NewSubtask(ref: ref, title: title, done: line.done, placement: placements[ref] ?? .bottom))
                continue
            }
            // An emptied title isn't written: the old one stays.
            if line.text != was.text, !title.isEmpty, title != was.text.trimmingCharacters(in: .whitespaces) { out.titles[ref] = title }
            if line.done != was.done { out.done[ref] = line.done }
        }
        return out
    }
}
