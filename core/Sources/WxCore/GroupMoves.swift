import Foundation

/// Dragging a to-do to another section of a grouped list: what changes on it, so it leaves the
/// section it was in and joins the one it's dropped on (another tag, date, person or list, or starred). One
/// rule for every client: `fixtures/group_moves.json`, which the web's `Wx.Grouping.change` passes too.
public enum GroupChange: Equatable, Sendable {
    case title(String)
    /// The due date (nil: none).
    case due(String?)
    /// Who it's assigned to (nil: nobody).
    case assignee(String?)
    case list(String)
    case starred(Bool)
}

extension Grouping {
    /// What a drop from section `from` on section `to` changes, or nil when it can't: it's there
    /// already, or no change of yours puts a to-do there (Later and Overdue are no one day, the day
    /// it was added stays, and only the agent says it's working).
    public func change(_ item: Item, from: String, to: String, today: String) -> GroupChange? {
        guard from != to else { return nil }
        func after(_ prefix: String) -> String? { to.hasPrefix(prefix) ? String(to.dropFirst(prefix.count)) : nil }
        switch self {
        case .ungrouped, .added, .completed: return nil
        case .list: return after("list:").map { .list($0) }
        case .tag:
            let old = from.hasPrefix("tag:") ? [String(from.dropFirst(4))] : []
            let title = after("tag:").map { Grouping.retagged(item.title, without: old, with: $0) }
                ?? Grouping.retagged(item.title, without: QuickAdd.hashtags(in: item.title), with: nil)
            return title.isEmpty || title == item.title ? nil : .title(title)
        case .date:
            switch to {
            case "date:today": return .due(today)
            case "date:tomorrow": return .due(Store.dayAfter(today))
            case "date:none": return .due(nil)
            default: return nil
            }
        case .starred: return to == "starred:yes" ? .starred(true) : to == "starred:no" ? .starred(false) : nil
        case .person: return to == "person" ? .assignee(nil) : after("person:").map { .assignee($0) }
        case .agent: return to == "agent" ? .assignee(nil) : after("agent:").map { .assignee($0) }
        case .status: return to == "status" ? .assignee(nil) : nil
        }
    }

    /// `title` without the tags in `old`, and with `new`: in the first old one's place, else at the
    /// end; not twice.
    static func retagged(_ title: String, without old: [String], with new: String?) -> String {
        var add = new.flatMap { QuickAdd.hashtags(in: title).contains($0) ? nil : $0 }
        var result = "", rest = title.startIndex
        for m in title.matches(of: /(^|\s)#([\p{L}\p{N}_-]+)/) where old.contains(m.output.2.lowercased()) {
            result += title[rest..<m.range.lowerBound]
            if let tag = add {
                result += m.output.1 + "#" + tag
                add = nil
            }
            rest = m.range.upperBound
        }
        result += title[rest...]
        if let tag = add { result += " #" + tag }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Store {
    /// What dropping these to-dos (each with the section it was dragged from) on section `to`
    /// changes: one for each that can go there. Empty: the section doesn't take them. Only someone
    /// on its list (`people(inList:)`) can be assigned a to-do.
    public func groupDrop(_ dragged: [(task: TaskRecord, from: String)], on to: String, by grouping: Grouping,
                          today: String = Store.localDate()) throws -> [(id: String, change: GroupChange)] {
        let items = try groupingItems(dragged.map(\.task), by: grouping)
        var changes: [(id: String, change: GroupChange)] = []
        for (item, one) in zip(items, dragged) {
            guard let change = grouping.change(item, from: one.from, to: to, today: today) else { continue }
            if case .assignee(let who?) = change, try !people(inList: one.task.listID).contains(who) { continue }
            changes.append((one.task.id, change))
        }
        return changes
    }
}

extension SyncEngine {
    /// Makes a drop's changes (`Store.groupDrop`).
    public func apply(_ changes: [(id: String, change: GroupChange)]) async throws {
        for (id, change) in changes {
            switch change {
            case .title(let title): try updateTask(id) { $0.title = title }
            case .due(let day): try updateTask(id) { $0.dueDate = day }
            case .assignee(let who): try updateTask(id) { $0.assigneeID = who }
            case .starred(let on): try updateTask(id) { $0.starred = on }
            case .list(let list): try await moveTask(id, toList: list)
            }
        }
    }
}
