import Foundation

/// The line an empty Inbox or smart list shows above its ruled lines: what shows up there
/// and how something gets there. The same words on every client (fixtures/empty_states.json,
/// which the web's Wx.EmptyState reads). Ordinary lists show the ruled lines alone.
public enum EmptyState {
    /// A new search, and one that finds nothing.
    public static let search = "Look for words, or for what's due, starred, tagged or someone's."
    public static let nothingFound = "Nothing found."
    public static let inbox = "To-dos without a list land here. Type one in the box to add it."

    public static func text(for smart: Store.SmartList) -> String {
        switch smart {
        case .today: "To-dos due today show up here, from all your lists. Add one here and it's due today."
        case .tomorrow: "To-dos due tomorrow show up here. Add one here and it's due tomorrow."
        case .starred: "Starred to-dos from all your lists show up here. Star one to add it."
        case .assigned: "To-dos someone assigns to you show up here, from all your lists."
        case .agents: "To-dos assigned to agents show up here, by what they're doing. Assign one to an agent to add it."
        case .all: "Every open to-do from all your lists shows up here."
        case .completed: "To-dos you complete show up here."
        }
    }

    /// The line for a place, or nil (an ordinary list: the ruled lines alone).
    public static func text(isInbox: Bool) -> String? { isInbox ? inbox : nil }
}
