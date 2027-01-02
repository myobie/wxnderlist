import Foundation
import WxCore

/// A list's chat as the Kotlin that draws it reads it (`Skip/WxFloatingChat.kt`, `Skip/WxListChat.kt`): strings of parts split by
/// \u001E, their fields by \u001F.
@MainActor enum ListChatSpec {
    static let part = "\u{1E}", field = "\u{1F}", span = "\u{1D}", style = "\u{1C}"

    private static func join(_ parts: [[String]]) -> String { parts.map { $0.joined(separator: field) }.joined(separator: part) }
    private static func flag(_ on: Bool) -> String { on ? "1" : "0" }

    // MARK: The button and the card

    /// Everything the closed chat shows, and what it's on its way to. Parts:
    ///   open, a new message shows, a to-do is being added, tall, a wide list's, nobody has written, a height set ("": none), whether the list is in front
    ///   the unread count, the new message's count, its words, who wrote it, whether they're dimmer, what TalkBack says of the button, and of the new message
    ///   the writer's place among the faces ("": none), whether theirs is an extra one, "+2"
    ///   the newest message's author and words, for the small card
    ///   then a face each
    static func card(_ session: Session, _ listID: String) -> String {
        let chat = session.chat
        _ = (chat.later, chat.open)
        let people = session.people(of: listID).filter { $0.userID != session.me }
        let unread = session.unreadMessages(listID), pane = session.chatPane(listID)
        let glance = chat.glance(listID, store: session.store, now: Date())
        if let glance, glance.words != nil { chat.said[listID] = glance }
        let open = chat.open == listID, says = !open && glance?.words != nil && session.isInFront(listID)
        let said = says ? glance : chat.said[listID]
        let shown = Array(people.prefix(FloatingChat.mostFaces))
        let writer = said.flatMap { said in shown.firstIndex { $0.userID == said.userID } }
        let extra = said != nil && writer == nil
        let member = said.flatMap { session.store.memberName($0.userID) }
        let names = people.map { session.store.memberName($0.userID)?.plain ?? session.name($0.userID) }
        // (`joinedList`: Android has no ListFormatter.)
        var label: [String] = ["Chat with " + joinedList(names)]
        if unread > 0 { label.append("\(unread) unread") }
        for p in people { if let idle = p.idle { label.append("\(session.name(p.userID)) is here" + (idle ? " (idle)" : "")) } }
        let button = label.joined(separator: ", ")
        let state: [String] = [flag(open), flag(says), flag(open && chat.isAdding), flag(chat.tall.contains(listID)), flag(session.beside), flag(pane?.isEmpty ?? true),
                               chat.height.map { "\($0)" } ?? "", flag(session.onScreen == .list(listID))]
        let by: String = (member?.name ?? "") + (member?.owner.map { " " + $0 } ?? "")
        let saidCount: String = said.flatMap { FloatingChat.previewCount($0.unread) } ?? ""
        let spoken: String = "\(member?.spoken ?? ""): \(said?.words ?? ""). \(said?.unread ?? 0) unread. Open the chat"
        let words: [String] = [FloatingChat.count(unread) ?? "", saidCount, said?.words ?? "", by, flag(said?.isStatus == true), people.isEmpty ? "" : button, spoken]
        let faces: [String] = [writer.map { "\($0)" } ?? "", flag(extra), people.count > shown.count ? "+\(people.count - shown.count)" : ""]
        let newest = pane?.messages.last
        let last: [String] = [newest?.author ?? "", newest.map { session.store.chatLine($0.text) } ?? "", session.title(.list(listID))]
        var parts: [[String]] = [state, words, faces, last]
        parts += shown.map { face(session, $0.userID, idle: $0.idle) }
        if extra, let said { parts.append(face(session, said.userID, idle: nil)) }
        return join(parts)
    }

    /// When the closed chat looks different without anything new.
    static func changesAt(_ session: Session, _ listID: String) -> Date? { session.chat.glance(listID, store: session.store, now: Date())?.changesAt }

    /// "p", initials, colour, picture, ring, name; or "a", an agent's colour, its eyes' colour, the eyes, "", name.
    private static func face(_ session: Session, _ id: String, idle: Bool?, working: Bool = false) -> [String] {
        if let agent = session.store.agentFace(for: id, status: working ? .working : nil) {
            let dark = session.colors.dark
            return ["a", agent.color.hex(dark: dark), AgentColor.eyesHex(dark: dark), TaskRowSpec.eyes(working ? .working : nil), "", agent.label]
        }
        return ["p"] + TaskRowSpec.person(session, id, idle: idle)
    }

    // MARK: The messages

    /// Parts: the first one you haven't seen, an empty chat's title and words, whether it offers to invite people, and the newest message's id and whether it's yours.
    /// Then, from top to bottom:
    ///   m  id, whose (an id), yours (0 or 1), its words' colours ("start-end,…": names), its words: spans split by \u001D, each its letters (b, i, c), its address and its words, split by \u001C
    ///   s  id, whose, until when it works (milliseconds; "": its words show), its words, dimmer (0 or 1), more about it, a button's words
    /// and a face for each who wrote one: f, whose, the face.
    static func messages(_ session: Session, _ listID: String) -> String {
        guard let pane = session.chatPane(listID) else { return "" }
        let empty = pane.emptyWords
        let first: [String] = [pane.firstUnread ?? "", empty.title, empty.text, flag(pane.alone && pane.canWrite), pane.messages.last?.id ?? "", flag(pane.messages.last?.isMine == true)]
        var parts: [[String]] = [first]
        var faces: [String: Bool] = [:]
        for m in pane.messages {
            parts.append(["m", m.id, m.authorID, flag(m.isMine), words(session, m.text, names: pane.names)])
            if !m.isMine, faces[m.authorID] == nil { faces[m.authorID] = false }
        }
        for s in pane.statuses {
            let late = s.doing == .notPickedUp, mine = session.ownAgents?.first { $0.id == s.agent.id }, isMine = s.agent.ownerID == session.me
            var until = ""
            if case .working(let live) = s.doing { until = "\(Int(live.timeIntervalSince1970 * 1000))"; faces[s.agent.id] = true } else if faces[s.agent.id] == nil { faces[s.agent.id] = false }
            let detail: String = late ? s.detail(mine: mine, isMine: isMine, now: Date()) : ""
            let start: String = !late || !isMine ? "" : s.setupPrompt(mine: mine) == nil ? "How to start \(s.agent.name)" : AgentSetup.copy
            parts.append(["s", "status:" + s.id, s.agent.id, until, s.text, flag(!late), detail, start, s.agent.name])
        }
        for (id, working) in faces { parts.append(["f", id] + face(session, id, idle: nil, working: working)) }
        return join(parts)
    }

    private static func words(_ session: Session, _ text: String, names: [String]) -> String {
        let key = names.joined(separator: field) + part + text
        if let known = session.chat.written[key] { return known }
        let spans = CommentText.spans(text)
        let marks = ranges(spans.map(\.text).joined(), names: names)
        let drawn: [String] = spans.map { one in
            let letters: String = (one.bold ? "b" : "") + (one.italic ? "i" : "") + (one.code ? "c" : "")
            return [letters, one.link ?? "", one.text].joined(separator: style)
        }
        let made = marks + field + drawn.joined(separator: span)
        session.chat.written[key] = made
        return made
    }

    /// Where a text names people, as Kotlin counts.
    private static func ranges(_ text: String, names: [String]) -> String {
        Mention.ranges(text, names: names).map { "\(text.utf16.distance(from: text.startIndex, to: $0.lowerBound))-\(text.utf16.distance(from: text.startIndex, to: $0.upperBound))" }.joined(separator: ",")
    }

    // MARK: The box

    /// Parts: what's in it, where the caret goes, its `puts` and `calls`, what it says while empty, whether you may write, the message being
    /// changed, the one pointed at, what's coloured in it ("start-end,…"), and its `rests`. Then what's offered for "@…": n (a person), a (an agent) or t (a to-do),
    /// its words, and whose agent it is.
    static func box(_ session: Session, _ listID: String) -> String {
        let chat = session.chat, writing = chat.writing(listID), pane = session.chatPane(listID), text = writing.text, can = pane?.canWrite ?? false
        let linked = text.links.map { link in
            let c = Array(text.text)
            return "\(String(c[..<link.start]).utf16.count)-\(String(c[..<link.end]).utf16.count)"
        }
        let marks = ([ranges(text.text, names: pane?.names ?? [])] + linked).filter { !$0.isEmpty }.joined(separator: ",")
        let hint: String = can ? "Message \(session.title(.list(listID)))…" : "You can only view this list"
        let first: [String] = [can ? text.text : "", "\(utf16(chat.caret, in: text.text))", "\(chat.puts)", "\(chat.calls)", hint, flag(can), can ? writing.edit?.messageID ?? "" : "", chat.pointed ?? "", marks, "\(chat.rests)"]
        var parts: [[String]] = [first]
        if let offers = offers(session, listID) {
            let members = (try? session.store.mentionMembers(inList: listID, me: session.me)) ?? [:]
            parts += offers.names.map { ["n", "@" + $0, members[$0]?.owner ?? "", "Mention \(members[$0]?.spoken ?? $0)"] }
            parts += offers.agents.map { ["a", $0.title, "", $0.title] }
            parts += offers.tasks.map { ["t", $0.title.count > 32 ? $0.title.prefix(31) + "…" : $0.title, "", "Link to \($0.title)"] }
        }
        return join(parts)
    }

    struct Offers {
        let typing: Mention.Typing, names: [String], agents: [AgentOffer], place: AgentPlace?, tasks: [(id: String, title: String)]
    }

    static func offers(_ session: Session, _ listID: String) -> Offers? {
        let chat = session.chat
        guard chat.isWriting, let typing = Mention.typing(chat.writing(listID).text.text, caret: chat.caret) else { return nil }
        let names = (try? session.store.mentionNames(inList: listID, me: session.me)) ?? []
        let agents = session.agentOffers(inList: listID)
        let offers = Offers(typing: typing, names: Mention.offers(typing.query, names: names).map { names[$0] }, agents: agents?.typed(typing.query) ?? [], place: agents?.place,
                            tasks: (try? session.store.taskOffers(typing.query, inList: listID, names: names)) ?? [])
        return offers.names.isEmpty && offers.agents.isEmpty && offers.tasks.isEmpty ? nil : offers
    }

    private static func utf16(_ caret: Int, in text: String) -> Int { String(text.prefix(caret)).utf16.count }
    private static func characters(_ caret: Int, in text: String) -> Int {
        String(decoding: Array(text.utf16.prefix(caret)), as: UTF16.self).count
    }

    // MARK: How it looks

    /// The colours, in `ChatLook`'s order: the rows' first, then the card's (in dark a step lighter).
    static func palette(_ session: Session) -> String {
        let rows = session.colors, c = session.appearance.set(systemDark: session.systemDark).floating.colors
        func over(_ fill: String, alpha: Double = ColorSet.Colors.surfaceAlpha) -> String { c.surface(fill, alpha: alpha) }
        var all: [String] = [rows.bgRaised, rows.fgSecondary, rows.buttons, rows.bgBase]
        all += [c.bgRaised, c.fgPrimary, c.fgSecondary, c.fgTertiary, c.link, c.fillArea, c.myBubble, c.solidBase, c.onSolid]
        all += [over(c.fillOver), c.ink(c.pills, on: c.fillOver, least: 4.5), over(c.fillBase, alpha: 0.94), c.ink(c.fgPrimary, on: c.fillBase, least: 4.5), c.ink(c.detailActions, on: c.fillOver, least: 4.5)]
        all += [c.buttons, c.onButtons, c.pills, rows.dark ? "#000000" : FloatingShadow.color, c.fgDanger]
        return all.joined(separator: "|")
    }

    /// WxCore's sizes, by name.
    static func sizes(wide: Bool, dark: Bool) -> String {
        let s = wide ? FloatingChat.pad : FloatingChat.phone, b = ChatBubbles.phone, shadow = FloatingShadow.opacity(dark: dark)
        let all: [(String, Double)] = [
            ("button", s.button), ("icon", s.icon), ("count", s.count), ("countPad", s.countPad), ("countText", s.countText), ("afterIcon", s.afterIcon),
            ("preview", s.preview), ("previewFace", s.previewFace), ("previewInset", s.previewInset), ("previewCount", s.previewCount), ("afterWords", FloatingChat.afterWords),
            ("header", s.header), ("headerFace", s.headerFace), ("inside", s.inside), ("control", FloatingChat.control), ("controlGap", FloatingChat.controlGap),
            ("text", b.text), ("line", b.line), ("padX", b.padX), ("padY", b.padY), ("corner", b.corner), ("joinedCorner", b.joinedCorner), ("joinedGap", b.joinedGap), ("gap", b.gap),
            ("faceSize", b.faceSize), ("indent", ChatBubbles.face.indent(b)), ("margin", ChatBubbles.margin), ("near", ChatScroll.near), ("box", 42), ("send", PhoneDetail.navSend),
            ("veilSoft", ColorSet.Colors.veilSoft), ("wideY", FloatingShadow.wide.y), ("wideBlur", FloatingShadow.wide.blur), ("wideSpread", FloatingShadow.wide.spread),
            ("closeY", FloatingShadow.close.y), ("closeBlur", FloatingShadow.close.blur), ("wideAlpha", shadow.wide), ("closeAlpha", shadow.close),
            ("bubbleText", PhoneDetail.bubbleText), ("bubbleMeta", PhoneDetail.commentMeta)
        ]
        return (all + ColorSet.Colors.veil.enumerated().map { ("veil\($0.offset)", $0.element) }).map { "\($0.0)=\($0.1)" }.joined(separator: ";")
    }

    // MARK: What the Kotlin asks and says

    /// One word, then what goes with it. Answers what it asks for, else "".
    static func ask(_ session: Session, _ listID: String, _ words: String) -> String {
        let space = words.firstIndex(of: " "), verb = String(words[..<(space ?? words.endIndex)])
        let rest = space.map { String(words[words.index(after: $0)...]) } ?? "", chat = session.chat
        func message() -> ChatPane.Message? { session.chatPane(listID)?.messages.first { $0.id == rest } }
        switch verb {
        case "open": session.openChat(listID)
        case "close": session.closeChat()
        case "share", "invite": session.sharingList = listID
        case "fold": chat.fold(listID)
        case "tall": chat.setTall(rest == "1", listID)
        case "height": chat.height = Double(rest)
        case "adding": if chat.isAdding != (rest == "1") { chat.isAdding = rest == "1" }
        case "writing": if chat.isWriting != (rest == "1") { chat.isWriting = rest == "1" }
        // Typed: the caret, then the words. Answers other words to show (an address became its to-do's title), the caret first.
        case "type":
            let parts = rest.components(separatedBy: field), typed = parts.dropFirst().joined(separator: field)
            let caret = characters(Int(parts[0]) ?? 0, in: typed)
            var text = chat.writing(listID).text
            text.edit(to: typed, caret: caret)
            chat.caret = text.titleLinks(caret: caret, title: session.store.linkTitle)
            chat.changeWriting(listID, typed: true) { $0.text = text }
            return text.text == typed ? "" : "\(utf16(chat.caret, in: text.text))" + field + text.text
        case "caret":
            let caret = characters(Int(rest) ?? 0, in: chat.writing(listID).text.text)
            if caret != chat.caret { chat.caret = caret }
        case "send": session.sendDraft(listID)
        case "stop": chat.changeWriting(listID) { $0.stop() }
        case "offer": take(session, listID, Int(rest) ?? 0)
        case "point": chat.pointed = chat.pointed == rest ? nil : rest
        case "who": return message()?.who(now: Date()) ?? ""
        case "say": return message().map { "\($0.who(now: Date())): \(CommentText.plain($0.text))" } ?? ""
        // What a message held down offers, by line.
        case "menu":
            guard let m = message() else { return "" }
            if m.isMine { return (["Copy Text"] + (session.chatPane(listID)?.canWrite == true ? ["Edit", "Delete Message"] : [])).joined(separator: "\n") }
            return (["Copy Text"] + [prompt(session, rest)?.menuTitle].compactMap { $0 }).joined(separator: "\n")
        case "copy": if let m = message() { session.copy(CommentText.plain(m.text)) }
        case "edit":
            if let m = message() {
                chat.changeWriting(listID) { $0.start(m) }
                chat.call()
            }
        case "delete": session.perform { try await $0.deleteMessage(rest) }
        case "report": session.report(prompt(session, rest))
        case "link": session.openAddress(rest)
        // The button of an agent that hasn't picked something up.
        case "start":
            let status = session.chatPane(listID)?.statuses.first { $0.agent.id == rest }
            if let text = status?.setupPrompt(mine: session.ownAgents?.first { $0.id == rest }) { session.copy(text) } else { chat.starting = rest }
        default: return move(session, listID, verb, rest.split(separator: " ").map { Double($0) ?? 0 }, rest)
        }
        return ""
    }

    private static func prompt(_ session: Session, _ id: String) -> ReportPrompt? {
        ((try? session.store.fetch(MessageRecord.self, id: id)) ?? nil).flatMap { ReportPrompt.message($0, store: session.store, me: session.me) }
    }

    private static func take(_ session: Session, _ listID: String, _ i: Int) {
        guard let offers = offers(session, listID) else { return }
        let agents = i - offers.names.count, tasks = agents - offers.agents.count
        if agents < 0 {
            mention(session, listID, offers.names[i], offers.typing)
        } else if tasks < 0, let place = offers.place {
            switch offers.agents[agents] {
            case .add(let id, let name): session.chat.asking = AgentOfferAsk(agentID: id, name: name, place: place, then: .mention(offers.typing))
            case .new: session.chat.making = place
            }
        } else if offers.tasks.indices.contains(tasks) {
            let task = offers.tasks[tasks]
            write(session, listID) { $0.put(task.id, title: task.title, at: offers.typing) }
        }
    }

    static func mention(_ session: Session, _ listID: String, _ name: String, _ typing: Mention.Typing) {
        // (Asked about first: what was typed may be gone.)
        guard session.chat.writing(listID).text.text.dropFirst(typing.start).first == "@" else { return }
        write(session, listID) { $0.write(name, at: typing) }
    }

    /// Changes what's being written, and writes on after it.
    private static func write(_ session: Session, _ listID: String, _ edit: (inout LinkedText) -> Int) {
        var text = session.chat.writing(listID).text
        let caret = edit(&text)
        session.chat.changeWriting(listID, caret: caret) { $0.text = text }
        session.chat.call()
    }

    /// Its movement (`FloatingChat.Motion`): a word and numbers in, numbers out.
    private static func move(_ session: Session, _ listID: String, _ verb: String, _ n: [Double], _ rest: String) -> String {
        let chat = session.chat
        func number(_ i: Int) -> Double { i < n.count ? n[i] : 0 }
        var motion = chat.motion(listID)
        defer { chat.setMotion(motion, listID) }
        func room(from i: Int) -> FloatingChat.Motion.Room {
            let button = FloatingChat.Box(x: number(i + 3), y: number(i + 4), width: number(i + 5), height: FloatingChat.phone.button, top: FloatingChat.phone.button / 2, bottom: FloatingChat.phone.button / 2)
            return .init(width: number(i), height: number(i + 1), top: number(i + 2), button: button, keyboard: number(i + 6), keyboardFull: number(i + 7), said: number(i + 8) > 0 ? number(i + 8) : nil)
        }
        switch verb {
        // The button's width. Faces, how wide "+2" and the count are (0: none).
        case "button": return "\(FloatingChat.buttonWidth(faces: Int(number(0)), more: number(1) > 0 ? 4 + number(1).rounded(.up) : 0, count: number(2) > 0 ? number(2) : nil, FloatingChat.phone))"
        // The button's faces: each one's left, top, size and how much it shows.
        case "faces": return (0..<Int(number(0))).map { FloatingChat.face($0, writes: false, open: 0, preview: 0, FloatingChat.phone) }.flatMap { [$0.x, $0.y, $0.size, $0.opacity] }.map { "\($0)" }.joined(separator: " ")
        // A wide list's new message: how wide its words and its count are, and how much room there is. 0: no words.
        case "said": return "\(FloatingChat.padPreviewWidth(words: number(0), count: number(1) > 0 ? FloatingChat.countWidth(number(1), FloatingChat.pad) : 0, room: number(2)) ?? 0)"
        case "go": motion.go(.init(open: number(0) == 1, preview: number(1) == 1, compact: number(2) == 1, tall: number(3) == 1), still: number(4) == 1)
        case "wide":
            (motion.wide, motion.bare, motion.set) = (number(0) == 1, number(1) == 1, n.count > 2 ? number(2) : nil)
        case "sizes": motion.measured(messages: number(0), box: number(1))
        case "hold":
            switch number(0) {
            case 0: motion.hold(reach: FloatingChat.pull)
            case 1: motion.hold(reach: motion.wide ? FloatingChat.leastReach : FloatingChat.reach(card: number(1)))
            default: motion.holdHandle(room(from: 1))
            }
        case "back": motion.back(number(0))
        case "drag": motion.drag(number(0), room(from: 1))
        case "let":
            switch motion.letGo(number(0), speed: number(1), room(from: 2)) {
            case .open: return "open"
            case .closed: return "close"
            case .tall(let on): return "tall " + flag(on)
            case .height(let height): return "height \(height)"
            case .folded: return "fold"
            }
        // So many seconds later: whether it rests.
        case "move":
            motion.move(number(0))
            return flag(motion.rests)
        // Where everything is, in a room: how many faces, which wrote (-1: none), whether there's an extra one.
        case "at":
            let f = motion.frame(room(from: 3), faces: Int(number(0)), writer: number(1) < 0 ? nil : Int(number(1)), extra: number(2) == 1), b = f.box, p = f.parts
            let all = [motion.active ? 1 : 0, b.x, b.y, b.width, b.height, b.top, b.bottom, f.width, f.height, p.icon, p.words, p.chat, p.controls, p.lift, p.chatY, f.small, f.handle ?? -1, motion.open.value]
            return (all + f.faces.flatMap { [$0.x, $0.y, $0.size, $0.opacity] }).map { "\($0)" }.joined(separator: " ")
        default: break
        }
        return ""
    }
}
