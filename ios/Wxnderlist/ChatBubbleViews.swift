import SwiftUI
import WxCore

/// Who wrote a message, and when: in the gap under its run while it's pointed at (tapped), so nothing moves.
struct ChatWho: View {
    let message: ChatPane.Message
    let swatch: Swatch
    /// From the row's side to the bubble's.
    let indent: CGFloat

    static var line: CGFloat { DetailFont.scaled(14, .caption1) }

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(message.who(now: context.date))
                .font(DetailFont.font(12, .regular, .caption1))
                .foregroundStyle(swatch.fgSecondary)
                .lineLimit(1)
        }
        .frame(height: Self.line)
        .padding(message.isMine ? .trailing : .leading, indent + 4)
        .offset(y: Self.line + 1)
        .accessibilityHidden(true)
        .measured("chat-who", global: true)
        .transition(.opacity)
    }
}

/// The room around what's in a bubble, with a line as tall as the design's.
private struct BubbleGround: ViewModifier {
    let fill: Color
    let shape: UnevenRoundedRectangle
    private let sizes = ChatBubbles.phone

    func body(content: Content) -> some View {
        let leading = DetailFont.lineSpacing(sizes.text, line: sizes.line)
        content
            .lineSpacing(leading)
            .padding(.vertical, sizes.padY + leading / 2)
            .padding(.horizontal, sizes.padX)
            .background(fill, in: shape)
    }
}

/// A message: its text as a comment's (links, a menu on a long press). A tap shows who wrote it and when.
/// While it's being changed there's a ring around it.
struct ChatMessageBubble: View {
    @CurrentSession var session
    let message: ChatPane.Message
    let names: [String]
    let shape: UnevenRoundedRectangle
    let swatch: Swatch
    let listID: String
    let canWrite: Bool

    var body: some View {
        Text(words)
            .font(DetailFont.font(ChatBubbles.phone.text))
            .tint(swatch.link)
            .foregroundStyle(swatch.fgPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(BubbleGround(fill: message.isMine ? swatch.myBubble : swatch.fillArea, shape: shape))
            .overlay {
                if session.chat.writing(listID).edit?.messageID == message.id { shape.inset(by: -1).stroke(swatch.solidBase, lineWidth: 2) }
            }
            .contentShape(shape)
            .onTapGesture { session.chat.pointed = session.chat.pointed == message.id ? nil : message.id }
            .contentShape(.contextMenuPreview, shape)
            .contextMenu {
                Button { UIPasteboard.general.string = CommentText.plain(message.text) } label: { Label("Copy Text", icon: "doc.on.doc") }
                if message.isMine, canWrite {
                    Button { session.chat.changeWriting(listID) { $0.start(message) } } label: { Label("Edit", icon: "pencil") }
                    Button(role: .destructive) {
                        let id = message.id
                        session.perform { try await $0.deleteMessage(id) }
                    } label: { Label("Delete Message", icon: "trash") }
                }
                // Someone else's: Report Message… (docs/features.md, Report and block).
                if !message.isMine, let record = (try? session.store.fetch(MessageRecord.self, id: message.id)) ?? nil,
                   let prompt = ReportPrompt.message(record, store: session.store, me: session.me) {
                    Divider()
                    Button(prompt.menuTitle, icon: "exclamationmark.bubble") { session.report(prompt) }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(message.who(now: Date())): \(CommentText.plain(message.text))")
            .accessibilityIdentifier("chat-message")
    }

    /// Names in the link colour, as links are.
    private var words: AttributedString {
        var text = CommentText.attributed(message.text)
        let plain = String(text.characters)
        for range in Mention.ranges(plain, names: names) {
            let start = plain.distance(from: plain.startIndex, to: range.lowerBound), count = plain.distance(from: range.lowerBound, to: range.upperBound)
            let from = text.index(text.startIndex, offsetByCharacters: start)
            text[from..<text.index(from, offsetByCharacters: count)].foregroundColor = swatch.link
        }
        return text
    }
}

/// What an agent is doing with what it was asked, at the chat's end: three dots while it works (its eyes
/// move too), else a line; not picked up for a while, why that may be and how to start it.
struct ChatStatusBubble: View {
    @CurrentSession var session
    let status: ChatStatus
    let shape: UnevenRoundedRectangle
    let swatch: Swatch

    var body: some View {
        let late = status.doing == .notPickedUp
        // Only its owner can start it.
        let isMine = status.agent.ownerID == session.me
        let mine = session.ownAgents.first { $0.id == status.agent.id }
        let prompt = status.setupPrompt(mine: mine)
        VStack(alignment: .leading, spacing: 0) {
            if case .working(let until) = status.doing {
                ChatDots(until: until, color: swatch.fgSecondary)
            } else {
                Text(status.text)
                    .font(DetailFont.font(ChatBubbles.phone.text))
                    .foregroundStyle(late ? swatch.fgPrimary : swatch.fgSecondary)
            }
            if late {
                TimelineView(.everyMinute) { context in
                    Text(status.detail(mine: mine, isMine: isMine, now: context.date))
                        .font(DetailFont.font(15, .regular, .subheadline))
                        .foregroundStyle(swatch.fgSecondary)
                }
                .padding(.top, 2)
                if isMine {
                    Button {
                        if let prompt {
                            UIPasteboard.general.string = prompt
                            session.showToast(.done("Copied", message: "Copied the prompt."))
                        } else {
                            session.settingsPath = [.agents, .agent(status.agent.id)]
                            session.showSettings = true
                        }
                    } label: {
                        (prompt == nil ? Text("How to start \(status.agent.name)") : Text(AgentSetup.copy))
                            .font(DetailFont.font(15, .medium, .subheadline))
                            .foregroundStyle(swatch.fgPrimary)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(swatch.bgRaised, in: Capsule())
                    }
                    .buttonStyle(PressScale())
                    .padding(.top, 8).padding(.bottom, 4)
                    .accessibilityIdentifier(prompt == nil ? "chat-start-agent" : "chat-copy-setup")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(BubbleGround(fill: swatch.fillArea, shape: shape))
        .accessibilityElement(children: late ? .contain : .ignore)
        .accessibilityLabel(late ? status.agent.name : "\(status.agent.name): \(status.text)")
        .accessibilityIdentifier("chat-status")
    }
}

/// Three dots that rise one after the other until `until`, when nothing says it's still at work; still with Reduce Motion.
struct ChatDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let until: Date
    let color: Color

    private static let period = 1.2

    var body: some View {
        // Drawn from the time alone, so a dot is where it would be on a fresh launch.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || until <= Date())) { context in
            let moving = !reduceMotion && context.date < until
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(color).frame(width: 6, height: 6)
                        .offset(y: moving ? -Self.rise(context.date.timeIntervalSinceReferenceDate - Double(i) * 0.15) : 0)
                }
            }
        }
        .frame(height: UIFont.systemFont(ofSize: DetailFont.scaled(ChatBubbles.phone.text)).lineHeight)
    }

    /// Up 3 and down again in the first 0.48 of each 1.2 seconds.
    static func rise(_ time: Double) -> Double {
        let at = (time / period).truncatingRemainder(dividingBy: 1)
        return at < 0.4 ? 3 * sin(at / 0.4 * .pi) : 0
    }
}

/// A chat with nothing in it: what it's for, and what to do first.
struct ChatEmpty: View {
    @CurrentSession var session
    let pane: ChatPane
    let swatch: Swatch
    /// Puts words in the box, to change or send.
    let write: (String) -> Void

    var body: some View {
        let offered = pane.canWrite ? session.agentOffers(inList: pane.listID) : nil
        VStack(alignment: .leading, spacing: 8) {
            if let agent = pane.agent {
                AvatarView(userID: agent.id, size: 40, initialSize: 16).accessibilityHidden(true)
                    .padding(.bottom, 4)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DetailFont.font(17, .semibold)).foregroundStyle(swatch.fgPrimary)
                Text(words).font(DetailFont.font(15, .regular, .subheadline)).foregroundStyle(swatch.fgSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat-empty")
            .padding(.bottom, 8)
            if let agent = pane.agent {
                ForEach(pane.questions, id: \.self) { question in
                    Button { write(ChatQuestions.message(question, to: agent.name)) } label: { ChatPill(words: question, swatch: swatch) }
                        .buttonStyle(PressScale())
                }
            }
            if pane.alone, pane.canWrite {
                Button { session.sharing = .list(pane.listID) } label: {
                    ChatPill(words: String(localized: "Invite People"), icon: Image(icon: "person.2"), swatch: swatch)
                }
                .buttonStyle(PressScale())
            }
            if let offered, !offered.offers.isEmpty { agents(offered) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Your agents, in a list with none. It joins the list (asked first), and the chat offers what to ask it.
    @ViewBuilder private func agents(_ offered: AgentOffers) -> some View {
        let pick = { (offer: AgentOffer) in session.pick(offer, at: offered.place, then: .mention(Mention.Typing(start: 0, query: ""))) }
        if offered.offers.count == 1, case .add(let id, let name)? = offered.offers.first {
            Button { pick(offered.offers[0]) } label: {
                // Its own face, as it will be in the list's people.
                ChatPill(words: String(localized: "Add \(name)"), icon: Image(uiImage: AssignAvatar.image(id, session: session)).resizable(), swatch: swatch)
            }
            .buttonStyle(PressScale())
        } else if offered.offers.count == 1 {
            Button { pick(offered.offers[0]) } label: { addAgent }
                .buttonStyle(PressScale())
        } else {
            Menu {
                ForEach(offered.offers) { offer in
                    if case .add(let id, let name) = offer {
                        Button { pick(offer) } label: { Label { Text(name) } icon: { Image(uiImage: AssignAvatar.image(id, session: session)) } }
                    }
                }
                Divider()
                Button("New Agent…", icon: "plus") { pick(.new) }
            } label: { addAgent }
                .buttonStyle(PressScale())
        }
    }

    private var addAgent: some View { ChatPill(words: String(localized: "Add an Agent"), icon: Image(icon: "hexagon"), swatch: swatch) }

    private var title: String {
        if !pane.canWrite { return String(localized: "Nothing here yet") }
        return pane.alone ? String(localized: "It’s just you here") : String(localized: "Talk about this list")
    }

    private var words: String {
        if !pane.canWrite { return String(localized: "You can read what people write about this list.") }
        if pane.alone { return String(localized: "Add someone to talk to.") }
        return pane.agent.map { String(localized: "Everyone on it can read along. Type @ to ask \($0.name).") } ?? String(localized: "Everyone on it can read along.")
    }
}

/// Something to tap in an empty chat.
struct ChatPill: View {
    let words: String
    var icon: Image?
    let swatch: Swatch

    var body: some View {
        HStack(spacing: 8) {
            if let icon { icon.frame(width: 20, height: 20) }
            Text(words).multilineTextAlignment(.leading)
        }
        .font(DetailFont.font(15, .regular, .subheadline))
        .foregroundStyle(swatch.fgPrimary)
        .padding(.leading, icon == nil ? 16 : 11).padding(.trailing, 16).padding(.vertical, 8)
        .frame(minHeight: 38)
        .background(swatch.fillArea, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .contentShape(Rectangle())
    }
}
