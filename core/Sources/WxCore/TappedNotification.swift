import Foundation

/// What a notification is about, from what it carries: a push (docs/push.md) or a reminder.
public struct NotificationSubject: Equatable, Sendable {
    /// The to-do it's about; a chat's has none.
    public let taskID: String?
    public let listID: String?
    /// The chat of `listID`: someone named you in it, or an agent answered you there.
    public let isChat: Bool

    /// Nil when it's about nothing that can be opened.
    public init?(_ userInfo: [AnyHashable: Any]) {
        func id(_ key: String) -> String? { (userInfo[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        taskID = id("task_id")
        listID = id("list_id")
        isChat = taskID == nil && listID != nil && (userInfo["kind"] as? String)?.hasPrefix("chat_") == true
        guard taskID != nil || isChat else { return nil }
    }

    /// It says what this list's chat shows: no banner while that's in front of you, and gone once it's read.
    public func isAbout(chat listID: String?) -> Bool { isChat && listID != nil && self.listID == listID }
}

/// A tapped notification that isn't opened yet: it launched the app before an account was open, or what
/// it's about hasn't synced (its list opens meanwhile). Asked again after each change, for a minute.
public struct TappedNotification: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case task(String, list: String)
        case chat(String)
        case list(String)
    }

    public static let wait: TimeInterval = 60

    public let subject: NotificationSubject
    public let at: Date
    private var openedList = false

    public init(_ subject: NotificationSubject, at: Date = Date()) {
        self.subject = subject
        self.at = at
    }

    /// Where to go now (nil: nowhere new), and whether that's all.
    public mutating func next(in store: Store, now: Date = Date()) -> (open: Place?, done: Bool) {
        if let id = subject.taskID, let task = (try? store.fetch(TaskRecord.self, id: id)) ?? nil { return (.task(id, list: task.listID), true) }
        if subject.isChat, let list = subject.listID, (try? store.hasChat(list: list)) == true { return (.chat(list), true) }
        let done = now.timeIntervalSince(at) > Self.wait
        guard !openedList, let list = subject.listID, ((try? store.fetch(ListRecord.self, id: list)) ?? nil) != nil else { return (nil, done) }
        // (Once: you may have gone on from there.)
        openedList = true
        return (.list(list), done)
    }
}
