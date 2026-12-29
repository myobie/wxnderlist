import Foundation

/// A change the server refused, put back to what the server last had (`SyncEngine.revert`).
/// The app says so, so a choice that jumps back says why. For settings it names what was refused.
public struct Refusal: Sendable, Equatable {
    public let type: EntityType
    /// For settings: each refused key and the value that was refused.
    public let settings: [String: String]
    /// The server's reason: its message, or a field's error ("is not allowed for theme").
    public let reason: String?
    public let status: Int
    /// A new chat message the server didn't take: its words go back in the field.
    public let unsent: MessageRecord?
    /// A changed chat message the server didn't take, as it was changed.
    public let unsaved: MessageRecord?

    public init(type: EntityType, settings: [String: String] = [:], reason: String?, status: Int, unsent: MessageRecord? = nil, unsaved: MessageRecord? = nil) {
        self.type = type
        self.settings = settings
        self.reason = reason
        self.status = status
        self.unsent = unsent
        self.unsaved = unsaved
    }

    /// The reason in an API error's body: `message`, else the first field error.
    public static func reason(_ error: ApiError) -> String? {
        if let message = error.message { return message }
        let fields = error.body["fields"]?.objectValue ?? [:]
        for key in fields.keys.sorted() {
            if let first = fields[key]?.arrayValue?.first?.stringValue { return first }
        }
        return error.code
    }

    /// What the small message shows; `message` is the whole of it.
    public var toast: Toast { .problem(words, message: message) }

    private var words: String {
        if let named = ["theme", "appearance", "font"].first(where: { settings[$0] != nil }) { return "Couldn't save the \(named)." }
        if settings.keys.contains(where: { $0.hasPrefix("group_by") }) { return "Couldn't save Group By." }
        if !settings.isEmpty { return "Couldn't save that setting." }
        if type == .file, status == 0 { return "A file couldn't be added." }
        // The server's own sentence (a limit, not allowed any more); a field's error isn't one.
        if let reason, reason.hasSuffix(".") { return reason }
        return "Couldn't save your change."
    }

    /// The whole of it. A setting the server doesn't allow (an older server that doesn't know
    /// a newer theme) says the server may need updating; anything else gives the server's reason.
    public var message: String {
        let key = ["theme", "appearance", "font"].first { settings[$0] != nil } ?? settings.keys.sorted().first
        if let key, key.hasPrefix("group_by"), reason?.hasPrefix("is not") == true {
            return "The server doesn't know Group By, so it wasn't saved. The server may need updating."
        }
        if let key, let value = settings[key] {
            let what = "the \(key.replacingOccurrences(of: "_", with: " ")) “\(Self.shown(key, value))”"
            if reason?.hasPrefix("is not allowed") == true {
                return "The server doesn't know \(what), so it wasn't saved. The server may need updating."
            }
            return "The server didn't save \(what)" + (reason.map { ": \($0)." } ?? ".")
        }
        return "The server didn't save a change" + (reason.map { ": \($0)." } ?? ".")
    }

    static func shown(_ key: String, _ value: String) -> String {
        key == "theme" ? value : value.prefix(1).uppercased() + value.dropFirst()
    }
}
