import Foundation
import GRDB

/// A list's chat as the apps draw it, made from the store each time: its messages, what the agents
/// asked in it are doing, and what an empty one offers. The rules (`ChatStatus`, `ChatQuestions`)
/// are shared with the web: fixtures/list_chat.json, `status` and `questions`.
public struct ChatPane: Equatable, Sendable {
    public struct Message: Equatable, Sendable, Identifiable {
        public let id: String
        public let authorID: String
        /// "You" for your own, as on comments.
        public let author: String
        /// An agent's: whose it is, dimmer after its name (MemberName).
        public let owner: String?
        public let isMine: Bool
        public let text: String
        public let edited: Bool
        public let written: Date

        /// Who wrote it (for an agent whose it is too) and when: shown while it's pointed at, and said by VoiceOver.
        public func who(now: Date) -> String {
            [owner.map { String(localized: "\(author), \($0)’s agent") } ?? author, RelativeTime.text(written, now: now), edited ? String(localized: "edited") : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    public let listID: String
    public let title: String
    /// The list's other people, as in its header.
    public let others: [String]
    /// Everyone's name on the list, for drawing mentions.
    public let names: [String]
    public let messages: [Message]
    public let statuses: [ChatStatus]
    /// The first message you haven't seen: where the chat opens.
    public let firstUnread: String?
    /// People who can only view the list read its chat.
    public let canWrite: Bool
    /// With no messages yet: the agent to ask, and what (`ChatQuestions`).
    public let agent: ChatStatus.Agent?
    public let questions: [String]

    public var isEmpty: Bool { messages.isEmpty }
    /// Nobody else is on the list.
    public var alone: Bool { others.isEmpty }
}

/// What an agent is doing with what it was asked in a chat: a line at the chat's end.
public struct ChatStatus: Equatable, Sendable, Identifiable {
    public struct Agent: Equatable, Sendable {
        public let id: String
        public let name: String
        public let ownerID: String?
        /// The owner's first name.
        public let ownerName: String?

        public init(id: String, name: String, ownerID: String?, ownerName: String?) {
            self.id = id
            self.name = name
            self.ownerID = ownerID
            self.ownerName = ownerName
        }
    }

    public enum Doing: Equatable, Sendable {
        case waiting
        /// It has waited `late`: nothing may be running the agent.
        case notPickedUp
        case working(liveUntil: Date)
        /// It takes work only from its owner.
        case notTaken
    }

    public let agent: Agent
    public let doing: Doing
    public var id: String { agent.id }

    /// How long a message waits before the chat says the agent may not be running.
    public static let late: TimeInterval = 300

    /// One per agent asked and not done, in the order they were first asked. At work on one message
    /// counts before waiting for another. That it doesn't take one shows only until something else is
    /// written. `messages`: oldest first.
    public static func doing(_ messages: [(id: String, written: Date)], work: [String: [(agentID: String, state: ChatWork)]], now: Date) -> [(agentID: String, doing: Doing)] {
        var order: [String] = [], working: [String: Date] = [:], since: [String: Date] = [:], refused = Set<String>()
        for message in messages {
            for (agent, state) in work[message.id] ?? [] {
                switch state {
                case .none, .answered: continue
                case .working(let until): working[agent] = max(until, working[agent] ?? until)
                case .waiting: since[agent] = min(message.written, since[agent] ?? message.written)
                case .notTaken:
                    guard message.id == messages.last?.id else { continue }
                    refused.insert(agent)
                }
                if !order.contains(agent) { order.append(agent) }
            }
        }
        return order.map { agent in
            if let until = working[agent] { return (agent, .working(liveUntil: until)) }
            if let at = since[agent] { return (agent, now.timeIntervalSince(at) >= late ? .notPickedUp : .waiting) }
            return (agent, .notTaken)
        }
    }

    /// The line's words.
    public var text: String {
        switch doing {
        case .waiting: String(localized: "Waiting for \(agent.name)…")
        case .notPickedUp: String(localized: "\(agent.name) hasn’t picked this up yet.")
        case .working: String(localized: "Working on it…")
        case .notTaken: agent.ownerName.map { String(localized: "\(agent.name) only takes work from \($0).") } ?? String(localized: "\(agent.name) only takes work from its owner.")
        }
    }

    /// Under "hasn't picked this up yet". `mine`: your own agent as the server last described it.
    public func detail(mine: WxCore.Agent?, isMine: Bool, now: Date, timeZone: TimeZone = .current) -> String {
        guard isMine else {
            return agent.ownerName.map { String(localized: "It may not be running. \($0) can start it.") } ?? String(localized: "It may not be running.")
        }
        if mine?.isOnline == true { return String(localized: "It’s connected, so it may be busy or need a new setup.") }
        guard let seen = mine?.lastSeenAt.flatMap(Store.parseServerTime) else { return String(localized: "It may not be running.") }
        return String(localized: "It may not be running. Last seen \(Self.when(seen, now: now, timeZone: timeZone)).")
    }

    /// The prompt that sets your own agent up again, when it's connected and still hasn't picked it up: what runs
    /// it may be from before there were chats. Nil: say how to start it instead.
    public func setupPrompt(mine: WxCore.Agent?) -> String? {
        guard doing == .notPickedUp, let mine, mine.id == agent.id, mine.isOnline else { return nil }
        return mine.codePrompt
    }

    /// "8:12" today, "Dec 28" before.
    static func when(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        var style = calendar.isDate(date, inSameDayAs: now) ? Date.FormatStyle.dateTime.hour().minute() : .dateTime.month(.abbreviated).day()
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

/// What to ask an agent in a chat with nothing in it yet.
public enum ChatQuestions {
    /// `due`: the soonest day something open is due, from today on. `others`: the first names of the
    /// people (not agents) on the list with you.
    public static func of(due: String?, today: String, others: [String]) -> [String] {
        let left: String = switch due.flatMap({ DayMath.days(from: today, to: $0) }) {
        case 0: String(localized: "What’s left for today?")
        case 1: String(localized: "What’s left for tomorrow?")
        case let days? where (2...6).contains(days): String(localized: "What’s left for \(DayMath.weekday(due!))?")
        default: String(localized: "What’s left to do?")
        }
        let split: String = switch others.count {
        case 0: String(localized: "What should I do first?")
        case 1: String(localized: "Split this between \(others[0]) and me")
        default: String(localized: "Split this between us")
        }
        return [left, split, others.isEmpty ? String(localized: "What did I forget?") : String(localized: "What did we forget?")]
    }

    /// The message a picked question becomes.
    public static func message(_ question: String, to name: String) -> String { "@\(name) \(question)" }

    enum DayMath {
        static func date(_ day: String) -> Date? {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        static func days(from: String, to: String) -> Int? {
            guard let a = date(from), let b = date(to) else { return nil }
            return calendar.dateComponents([.day], from: a, to: b).day
        }
        static func weekday(_ day: String) -> String {
            date(day).map { ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][calendar.component(.weekday, from: $0) - 1] } ?? day
        }
        static let calendar: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "UTC")!
            return c
        }()
    }
}

extension Mention {
    /// Where a text names one of these people with "@" (the "@" too), to draw them.
    public static func ranges(_ text: String, names: [String]) -> [Range<String.Index>] {
        text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let word = raw.drop { !$0.isLetter && !$0.isNumber && $0 != "@" }
            guard word.first == "@" else { return nil }
            let start = text.index(after: word.startIndex)
            if let i = wholeName(text[start...], names) {
                return word.startIndex..<(text.index(start, offsetBy: names[i].count, limitedBy: text.endIndex) ?? text.endIndex)
            }
            guard wordName(word.dropFirst(), names) != nil else { return nil }
            var end = word.endIndex
            while end > start, !{ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }(text[text.index(before: end)]) { end = text.index(before: end) }
            return word.startIndex..<end
        }
    }
}

extension Store {
    /// Whether this list has a chat to open: the server has them, and you're on the list (not your Inbox).
    public func hasChat(list listID: String) throws -> Bool {
        guard try listChatOn(), let list = try fetch(ListRecord.self, id: listID), !list.isInbox, let me = try currentUserID() else { return false }
        return try people(inList: listID).contains(me)
    }

    /// Whether you may write in this list's chat: as with comments, not when you can only view the list.
    public func canWriteChat(list listID: String) throws -> Bool {
        guard try hasChat(list: listID), let list = try fetch(ListRecord.self, id: listID), let me = try currentUserID() else { return false }
        let role: String? = if let folder = list.sharedFolderID {
            try memberships(ofFolder: folder).first { $0.userID == me && $0.isAccepted }?.role
        } else {
            try memberships(ofList: listID).first { $0.userID == me && $0.isAccepted }?.role
        }
        return role.map { Roles.can($0, "comment") } ?? false
    }

    /// The list's chat as it is now; nil when there's none to show.
    public func chatPane(list listID: String, now: Date = Date()) throws -> ChatPane? {
        guard try hasChat(list: listID), let list = try fetch(ListRecord.self, id: listID), let me = try currentUserID() else { return nil }
        let people = try people(inList: listID).compactMap { try fetch(UserRecord.self, id: $0) }
        let messages = try messages(inList: listID)
        let work = try chatWork(inList: listID, now: now)
        func first(_ name: String) -> String { name.split(separator: " ").first.map(String.init) ?? name }
        func agent(_ user: UserRecord) throws -> ChatStatus.Agent {
            let owner = try user.ownerID.flatMap { try fetch(UserRecord.self, id: $0) }.map { first($0.name) }
            return ChatStatus.Agent(id: user.id, name: user.name, ownerID: user.ownerID, ownerName: owner)
        }
        let statuses = try ChatStatus.doing(messages.map { ($0.id, $0.writtenAt) }, work: work, now: now).compactMap { asked in
            try people.first { $0.id == asked.agentID }.map { ChatStatus(agent: try agent($0), doing: asked.doing) }
        }
        let canWrite = try canWriteChat(list: listID)
        let others = people.filter { $0.id != me }
        // Your own agent first: it's the one sure to take what you ask.
        let agents = others.filter(\.isAgent)
        let asks = messages.isEmpty && canWrite
            ? agents.first { $0.ownerID == me } ?? agents.first { $0.pickupFrom == "anyone" } : nil
        var questions: [String] = []
        if asks != nil {
            let today = Store.localDate(now)
            let due = try read { db in
                try String.fetchOne(db, sql: "SELECT min(due_date) FROM tasks WHERE list_id = ? AND completed = 0 AND due_date >= ?", arguments: [listID, today])
            }
            questions = ChatQuestions.of(due: due, today: today, others: others.filter { !$0.isAgent }.map { first($0.name) })
        }
        return ChatPane(
            listID: listID, title: list.title, others: others.map(\.id), names: people.map(\.name),
            messages: messages.map { m in
                let member = memberName(m.authorID), mine = m.authorID == me
                return ChatPane.Message(id: m.id, authorID: m.authorID, author: mine ? String(localized: "You") : member?.name ?? String(localized: "Someone"),
                                        owner: mine ? nil : member?.owner, isMine: mine, text: titled(m.text), edited: m.editedAt != nil, written: m.writtenAt)
            },
            statuses: statuses, firstUnread: try unreadMessages(inList: listID).first?.id, canWrite: canWrite,
            agent: try asks.map(agent), questions: questions)
    }
}
