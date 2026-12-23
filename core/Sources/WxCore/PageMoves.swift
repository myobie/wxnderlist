import Foundation

extension PageText {
    /// Moving block `id` to before `target` (nil: to the end), as an edit: a
    /// `move` that keeps its id, so words someone else typed into it meanwhile
    /// stay in it. Nil when it wouldn't change anything (or `id` isn't there).
    public static func move(_ id: String, before target: String?, in blocks: [PageBlock]) -> PageEdit? {
        guard id != target, let from = blocks.firstIndex(where: { $0.id == id }) else { return nil }
        let rest = blocks.filter { $0.id != id }
        let after: String?
        if let target, let i = rest.firstIndex(where: { $0.id == target }) {
            after = i == 0 ? nil : rest[i - 1].id
        } else {
            after = rest.last?.id
        }
        // Already there.
        if after == (from == 0 ? nil : blocks[from - 1].id) { return nil }
        return .move(block: id, after: after)
    }

    /// ⌥⌘↑ and ⌥⌘↓ in a page drawn as lines (the Mac's): where line `from` goes, as the line
    /// to put it before (`blank.count`: to the end), past the next line that shows. `blank` is
    /// each line's emptiness; an empty last line (where the next words go) stays last. Nil at
    /// the top or the bottom.
    public static func lineStep(from: Int, up: Bool, blank: [Bool]) -> Int? {
        guard blank.indices.contains(from) else { return nil }
        if up {
            return blank[..<from].lastIndex(where: { !$0 })
        }
        guard let past = blank[(from + 1)...].firstIndex(where: { !$0 }) else { return nil }
        return past + 1
    }

    /// Where a block dropped on block `id`'s row goes, as `move`'s target:
    /// before it when dropped on its top half, before the block after it when
    /// dropped on its bottom half (nil: to the end).
    public static func dropTarget(on id: String, below: Bool, in blocks: [PageBlock]) -> String? {
        guard below, let i = blocks.firstIndex(where: { $0.id == id }) else { return id }
        return i + 1 < blocks.count ? blocks[i + 1].id : nil
    }

    /// Moving block `id` one step up or down (Move Up and Move Down): past
    /// the next block that shows. Blank writing doesn't count, or the step
    /// would look like nothing happened. Nil at the top or the bottom.
    public static func step(_ id: String, up: Bool, in blocks: [PageBlock]) -> PageEdit? {
        guard let from = blocks.firstIndex(where: { $0.id == id }) else { return nil }
        if up {
            guard let past = blocks[..<from].lastIndex(where: { !$0.isBlank }) else { return nil }
            return move(id, before: blocks[past].id, in: blocks)
        }
        guard let past = blocks[(from + 1)...].firstIndex(where: { !$0.isBlank }) else { return nil }
        return move(id, before: past + 1 < blocks.count ? blocks[past + 1].id : nil, in: blocks)
    }

    /// Where each new subtask row goes among the to-do's subtasks, by the
    /// page's order: after the nearest subtask above it that has a row (one
    /// made earlier in the same batch counts: they're made in order), else
    /// before the nearest one below that has a row, else at the bottom.
    ///
    /// - `refs`: the page's subtask refs, in page order.
    /// - `known`: refs that have rows already.
    /// - `making`: the refs to make now, in page order.
    public static func subtaskPlacements(refs: [String], known: Set<String>, making: [String]) -> [String: SyncEngine.Placement] {
        var have = Set(known.map { $0.lowercased() })
        var out: [String: SyncEngine.Placement] = [:]
        for ref in making {
            guard let index = refs.firstIndex(where: { $0.lowercased() == ref.lowercased() }) else { out[ref] = .bottom; continue }
            if let previous = refs[..<index].last(where: { have.contains($0.lowercased()) }) {
                out[ref] = .after(previous)
            } else if let next = refs[(index + 1)...].first(where: { have.contains($0.lowercased()) }) {
                out[ref] = .before(next)
            } else {
                out[ref] = .bottom
            }
            have.insert(ref.lowercased())
        }
        return out
    }
}
