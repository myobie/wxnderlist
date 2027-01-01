import Foundation

/// What shows of a list's chat while it's closed: the newest message you haven't read, else what an agent is doing
/// with what you asked it, else, for a moment, what you just sent. Its words show briefly, then only who and how many.
/// On the Mac and the iPhone it's in the list's chat button (`FloatingChat`). nil: nothing to show.
public struct ChatGlance: Equatable, Sendable {
    /// Whose face.
    public let userID: String
    /// Its words, while they show.
    public let words: String?
    /// The words are what an agent is doing, not a message (drawn dimmer).
    public let isStatus: Bool
    /// How many messages you haven't read (0: no count).
    public let unread: Int
    /// The agent is at work: its eyes move until then.
    public let liveUntil: Date?
    /// When this looks different without anything new.
    public let changesAt: Date?

    /// How long what you just sent shows.
    public static let sentFor: TimeInterval = 3

    /// What you asked an agent. `since`: when it started that.
    public struct Asked: Equatable, Sendable {
        public var agentID: String
        public var doing: ChatStatus.Doing
        public var words: String
        public var since: Date
        public init(agentID: String, doing: ChatStatus.Doing, words: String, since: Date) {
            self.agentID = agentID; self.doing = doing; self.words = words; self.since = since
        }
    }

    public struct Line: Equatable, Sendable {
        public var userID: String, words: String, at: Date
        public init(userID: String, words: String, at: Date) { self.userID = userID; self.words = words; self.at = at }
    }

    /// `latest`: the newest unread message; `arrived`: when it came in while you were here (`ChatArrivals`).
    /// `pointing`: the pointer is on it. `folded`: when what showed then was put away. `openFor`: how long words show.
    public static func of(latest: Line?, unread: Int, arrived: Date?, asked: Asked?, sent: Line?, now: Date, pointing: Bool,
                          folded: Date? = nil, openFor: TimeInterval = ChatPreview.openFor) -> ChatGlance? {
        let arrived = arrived.flatMap { at in folded.map { at > $0 } ?? true ? at : nil }
        if let latest, unread > 0 {
            let small = arrived.map { $0.addingTimeInterval(openFor) }.flatMap { $0 > now ? $0 : nil }
            return ChatGlance(userID: latest.userID, words: small != nil || pointing ? latest.words : nil, isStatus: false, unread: unread, liveUntil: nil, changesAt: small)
        }
        if let asked {
            // Gone once nothing says it's at work any more; waiting too long, the chat says why.
            let gone: Date, live: Date?
            switch asked.doing {
            case .working(let until): (gone, live) = (until, until)
            case .waiting: (gone, live) = (asked.since.addingTimeInterval(ChatStatus.late), nil)
            case .notPickedUp, .notTaken: (gone, live) = (.distantPast, nil)
            }
            if gone > now {
                let small = folded.map { asked.since <= $0 } == true ? .distantPast : asked.since.addingTimeInterval(openFor)
                return ChatGlance(userID: asked.agentID, words: small > now || pointing ? asked.words : nil, isStatus: true, unread: 0, liveUntil: live,
                                  changesAt: small > now ? min(small, gone) : gone)
            }
        }
        if let sent, folded.map({ sent.at > $0 }) ?? true, case let gone = sent.at.addingTimeInterval(sentFor), gone > now || pointing {
            return ChatGlance(userID: sent.userID, words: sent.words, isStatus: false, unread: 0, liveUntil: nil, changesAt: gone > now ? gone : nil)
        }
        return nil
    }
}

extension ListChat {
    /// What Return does with what's in a list's add field.
    public enum AddMode: Equatable, Sendable {
        /// What's typed decides: "@" and a member's name first makes it a message.
        case auto
        /// Chat was picked in the + menu: a message, whatever it says.
        case message
        /// Turned back into a to-do.
        case toDo
    }

    public static func isMessage(_ typed: String, mode: AddMode, names: [String]) -> Bool {
        switch mode {
        case .auto: isMessage(typed, names: names)
        case .message: true
        case .toDo: false
        }
    }

    /// The mode once the text has changed: turning a message back into a to-do holds for that text only.
    public static func mode(_ mode: AddMode, typed: String) -> AddMode {
        mode == .toDo && !typed.trimmingCharacters(in: .whitespaces).hasPrefix("@") ? .auto : mode
    }
}

extension Store {
    /// A message in one line, without its marks.
    public func chatLine(_ text: String) -> String {
        CommentText.plain(titled(text)).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// What shows beside the list's people now; `arrivals` is told what's unread. `sent`: what you just sent from the list.
    /// `notified`: this device shows the system's notifications (`PushSetting.shows`). One is shown for a message that's
    /// for you, so its words don't show here too: only the count goes up.
    public func chatGlance(list listID: String, arrivals: inout ChatArrivals, sent: ChatGlance.Line? = nil, now: Date = Date(), pointing: Bool = false,
                           notified: Bool = false) throws -> ChatGlance? {
        guard try hasChat(list: listID), let me = try currentUserID() else { return nil }
        let unread = try unreadMessages(inList: listID), last = unread.last
        arrivals.look(at: listID, unread: unread, now: now)
        var asked: ChatGlance.Asked?
        if last == nil {
            let mine = try messages(inList: listID).filter { $0.authorID == me }
            let work = try chatWork(inList: listID, now: now)
            // The newest question: which agent, and since when.
            for message in mine.reversed() where asked == nil {
                for (agent, state) in work[message.id] ?? [] {
                    let doing: ChatStatus.Doing, since: Date
                    switch state {
                    case .waiting: (doing, since) = (now.timeIntervalSince(message.writtenAt) >= ChatStatus.late ? .notPickedUp : .waiting, message.writtenAt)
                    case .working(let until): (doing, since) = (.working(liveUntil: until), until.addingTimeInterval(-AgentWorkState.window))
                    default: continue
                    }
                    let name = try fetch(UserRecord.self, id: agent)?.name ?? ""
                    let status = ChatStatus(agent: ChatStatus.Agent(id: agent, name: name, ownerID: nil, ownerName: nil), doing: doing)
                    asked = ChatGlance.Asked(agentID: agent, doing: doing, words: status.text, since: since)
                    break
                }
            }
        }
        return ChatGlance.of(latest: last.map { ChatGlance.Line(userID: $0.authorID, words: chatLine($0.text), at: $0.writtenAt) }, unread: unread.count,
                             arrived: try notified && isNotified(last) ? nil : arrivals.arrived(last), asked: asked, sent: sent, now: now, pointing: pointing,
                             folded: arrivals.folded(listID), openFor: FloatingChat.previewFor)
    }
}
