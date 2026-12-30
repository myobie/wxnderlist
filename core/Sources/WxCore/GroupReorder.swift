import Foundation

/// Dragging a to-do within its group (Group by). A section's rows are a run of the view's own
/// order (Grouping.sections keeps it), so the to-do lands next to its neighbours in that section,
/// whatever the other sections hold. The web has the same rules (Wx.GroupReorder), and both pass
/// fixtures/group_reorder.json.
public enum GroupReorder {
    /// Views ordered by position: a list in the shared order or mine, Today and Tomorrow (by
    /// position across lists), and any smart list grouped by list (each section is one list).
    /// `smart`: the smart list's name; nil for a list, whose `sort` it is.
    public static func allowed(smart: String?, sort: String, grouping: Grouping) -> Bool {
        guard grouping != .ungrouped else { return false }
        guard let smart else { return sort == "shared" || sort == "manual" }
        if smart == "today" || smart == "tomorrow" { return true }
        return grouping == .list && smart != "completed"
    }

    /// Whether a to-do can be dragged to another group (which changes it so it belongs there:
    /// `GroupMoves`): everywhere but Completed, which only looks back.
    public static func between(smart: String?) -> Bool { smart != "completed" }

    /// The section a drop above line `line` of a grouped list is in (`lines`: headings and to-dos as
    /// drawn, each with its section), and how many of its to-dos are above it. Right under a heading,
    /// folded or not, that's the section's top.
    public static func drop(above line: Int, in lines: [(section: String, isHeading: Bool)]) -> (section: String, above: Int)? {
        guard !lines.isEmpty else { return nil }
        let line = max(0, min(line, lines.count)), section = lines[max(line - 1, 0)].section
        return (section, lines[..<line].count { !$0.isHeading && $0.section == section })
    }

    /// Where the dragged to-dos land when dropped above index `above` of their section
    /// (`section`: its to-dos as drawn; its count: the end). Before the first one there at or
    /// after the drop that isn't being dragged, else after the last one above it; nil when the
    /// section holds only what's dragged.
    public static func placement(section: [String], dragged: [String], above index: Int) -> SyncEngine.Placement? {
        let at = max(0, min(index, section.count))
        if let next = section[at...].first(where: { !dragged.contains($0) }) { return .before(next) }
        if let previous = section[..<at].last(where: { !dragged.contains($0) }) { return .after(previous) }
        return nil
    }
}
