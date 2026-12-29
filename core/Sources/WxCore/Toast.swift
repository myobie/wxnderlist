import Foundation

/// The small message at the bottom of the screen: what it says and how long it stays. What's drawn is as
/// short as it can be ("Undo", "Copied"); `message` is the whole sentence, for VoiceOver.
/// The web's is `Wx.Toast`; both follow fixtures/toast.json.
public struct Toast: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Undo opens the to-dos again.
        case completed
        /// Undo brings them back.
        case deleted
        /// They're in another list; a tap goes there.
        case moved
        /// Something is done.
        case done
        /// Something is under way; it stays until the next message, or until it's taken away.
        case working
        /// Something didn't work, or can't be done.
        case problem
    }

    /// A to-do that it's about.
    public struct Item: Equatable, Sendable {
        public let id: String
        public let title: String
        public init(id: String, title: String) { (self.id, self.title) = (id, title) }
    }

    public let kind: Kind
    /// What's drawn.
    public let words: String
    /// The whole sentence.
    public let message: String
    public private(set) var items: [Item] = []
    /// The list the to-dos moved to.
    public let listID: String?

    private init(_ kind: Kind, words: String, message: String, items: [Item] = [], listID: String? = nil) {
        (self.kind, self.words, self.message, self.items, self.listID) = (kind, words, message, items, listID)
    }

    public static func completed(_ items: [Item]) -> Toast { undoable(.completed, "Completed", items) }
    public static func deleted(_ items: [Item]) -> Toast { undoable(.deleted, "Deleted", items) }
    /// To-dos moved to another list, named as it's drawn.
    public static func moved(_ items: [Item], to listID: String, named name: String) -> Toast {
        Toast(.moved, words: "Moved to \(name)", message: sentence("Moved", items) + " to \(name)", items: items, listID: listID)
    }
    /// `message` when the whole sentence says more than what's drawn.
    public static func done(_ words: String, message: String? = nil) -> Toast { Toast(.done, words: words, message: message ?? words) }
    public static func working(_ words: String) -> Toast { Toast(.working, words: words, message: words) }
    /// `message` when the whole sentence says more than what's drawn. A long "Couldn't …: why" is drawn without the why.
    public static func problem(_ words: String, message: String? = nil) -> Toast {
        Toast(.problem, words: glance(words), message: message ?? words)
    }

    /// "Couldn't export: Needs a connection to the server." is "Couldn't export."
    private static func glance(_ words: String) -> String {
        guard words.count > 40, let why = words.range(of: ": ") else { return words }
        return String(words[..<why.lowerBound]) + "."
    }

    private static func undoable(_ kind: Kind, _ verb: String, _ items: [Item]) -> Toast {
        Toast(kind, words: items.count == 1 ? "Undo" : "Undo \(items.count)", message: sentence(verb, items), items: items)
    }

    private static func sentence(_ verb: String, _ items: [Item]) -> String {
        items.count == 1 ? "\(verb) “\(items[0].title)”" : "\(verb) \(items.count) to-dos"
    }

    /// The whole message is a button that takes back what it says.
    public var undoes: Bool { kind == .completed || kind == .deleted }
    /// The whole message is a button: Undo, or the way to where the to-dos went.
    public var isButton: Bool { undoes || kind == .moved }

    /// `new` shown while this one is up: the same thing done again soon after is one Undo for all of them.
    public func followed(by new: Toast) -> Toast {
        guard undoes, new.kind == kind else { return new }
        let all = items.filter { old in !new.items.contains { $0.id == old.id } } + new.items
        return kind == .completed ? .completed(all) : .deleted(all)
    }

    /// Without a to-do that was taken back by hand; nil when nothing is left to undo.
    public func without(_ id: String) -> Toast? {
        guard kind == .completed, items.contains(where: { $0.id == id }) else { return self }
        let left = items.filter { $0.id != id }
        return left.isEmpty ? nil : .completed(left)
    }

    /// Words this long are read at a glance.
    private static let short = 24

    /// How long it stays; nil: until something else takes it away.
    public var seconds: Double? {
        switch kind {
        case .completed, .deleted, .moved: 6
        case .done: words.count <= Self.short ? 2 : 6
        case .working: nil
        case .problem: 8
        }
    }

    /// The symbol before the words; none while working (a spinner is there).
    public var symbol: String? {
        switch kind {
        case .completed, .deleted: "arrow.uturn.backward"
        case .moved: "arrow.right"
        case .done: "checkmark"
        case .working: nil
        case .problem: "hero-exclamation-circle"
        }
    }
}
