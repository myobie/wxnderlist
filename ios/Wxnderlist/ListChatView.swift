import SwiftUI
import WxCore

/// A list's chat: its messages in bubbles, what the agents are doing, and a box to write in. On an iPhone it's in
/// the card that floats over its list (FloatingChatLayer, which has its header). Where it opens beside the list,
/// on an iPad and an open folding iPhone, it has the list's name and people and a + (sharing) above it.
/// What it shows is WxCore's `ChatPane`, read from the store each time, and what `ChatSession` keeps.
struct ListChatView: View {
    @CurrentSession var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeDetail) private var closeDetail
    @Environment(\.inCard) private var inCard
    @Environment(\.cardWriting) private var cardWriting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let listID: String
    /// It floats over its list: what's told how tall it is.
    var motion: ChatMotion?
    private var floats: Bool { motion != nil }
    /// Scrolled up from its end, and whether something came in since.
    @State private var latest: (away: Bool, missed: Bool) = (false, false)
    /// The keyboard is in the box.
    @State private var writing = false
    /// Where the caret is in it, in characters.
    @State private var caret = 0
    /// How wide each bubble is drawn: the corners of the ones it's joined to go by it.
    @State private var widths: [String: CGFloat] = [:]
    @State private var position = ScrollPosition()
    /// Whether it follows its end, and whether it's been scrolled to where it opens. (Nothing is drawn from it.)
    @State private var scrolled = Scrolled()
    private final class Scrolled { var at: ChatScroll?, follows = true, opened = false, touched = false, unread: String? }
    /// When the agents' last seen was last asked for.
    @State private var askedAgents = Date.distantPast

    private typealias B = ChatBubbles
    private let sizes = ChatBubbles.phone

    /// From the screen's sides (a card's) to the faces and your bubbles: the bottom bar's edges.
    private var side: CGFloat { floats ? FloatingChat.phone.inside : inCard ? PadPanes.cardNavigation : D.navSide }
    private var navControl: CGFloat { floats ? 42 : inCard ? PadPanes.cardControl : D.navControl }
    /// Between two people's bubbles: who wrote one, and when, fits there at any text size.
    private var gap: CGFloat { max(sizes.gap, ChatWho.line + 8) }

    var body: some View {
        let _ = session.version
        #if DEBUG
        let _ = Draws.count("chat")
        #endif
        let swatch = floats ? session.swatch.floating : session.swatch
        Group {
            if let pane = (try? session.store.chatPane(list: listID)) ?? nil {
                chat(pane, swatch: swatch)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ChatScreen(on: !floats, ground: swatch.bgRaised))
    }

    private func chat(_ pane: ChatPane, swatch: Swatch) -> some View {
        // (The header isn't an inset of the messages: as it settled its height, they stayed scrolled by the difference.)
        VStack(spacing: 0) {
            if !floats { header(pane, swatch: swatch) }
            Group {
                if pane.isEmpty { empty(pane, swatch: swatch) } else { messages(pane, swatch: swatch) }
            }
            .modifier(ChatEdges(floats: floats, ground: swatch.bgRaised, bar: AnyView(bar(pane, swatch: swatch).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { motion?.measured(box: $0) })))
        }
        // A to-do opened from a message has its own keyboard.
        .modifier(IgnoresKeyboardOver(on: !inCard && !floats))
        .modifier(OpensLinks())
        .modifier(AgentAskAlert(inRow: false) { name, typing in
            // (Added from an empty chat's button: nothing was being written.)
            guard !typing.query.isEmpty || session.chat.draft(listID).text.dropFirst(typing.start).first == "@" else { return }
            change { $0.write(name, at: typing) }
        })
        .onChange(of: writing) { _, now in
            motion?.writes(now)
            guard inCard else { return }
            if now { KeyboardDone.addToField() }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { cardWriting?.wrappedValue = now }
        }
        .onDisappear { cardWriting?.wrappedValue = false }
        // A message is changed in the box: its words, or what was half written, are there now.
        .onChange(of: session.chat.writing(listID).edit?.messageID) { _, now in
            caret = session.chat.draft(listID).text.count
            if now != nil { writing = true }
        }
        #if DEBUG
        .onChange(of: session.chat.typing) { _, typing in
            guard let typing, typing.inChat else { return }
            session.chat.typing = nil
            change { text in
                text = LinkedText(markdown: typing.words)
                return text.text.count
            }
        }
        #endif
        // Everything here is seen while it's in front of you.
        .onChange(of: Seen(last: pane.messages.last?.id, unread: pane.firstUnread != nil && inFront), initial: true) { _, seen in
            if seen.unread { let id = listID; session.perform { try await $0.markChatRead(list: id) }; Notifications.shared.chatRead(id) }
        }
        // VoiceOver says a message that comes in while the chat is open, once.
        .onChange(of: pane.messages.last?.id) { before, now in
            guard inFront, let last = pane.messages.last, last.id == now, !last.isMine, last.id > before ?? "" else { return }
            UIAccessibility.post(notification: .announcement, argument: "\(last.author): \(CommentText.plain(last.text))")
        }
        // Your agents: what an empty chat offers, and when one that hasn't picked something up was last seen.
        .task(id: late(pane) ? session.version : -1) {
            guard session.fetchedAgents == nil || late(pane), Date().timeIntervalSince(askedAgents) > 55 else { return }
            askedAgents = Date()
            if let agents = try? await session.engine.agents(), agents != session.fetchedAgents { session.ownAgents = agents }
        }
    }

    private struct Seen: Equatable { let last: String?, unread: Bool }

    /// The chat is what's looked at: no to-do over it, no sheet, and the app is active.
    private var inFront: Bool {
        scenePhase == .active && session.looksAtChat(listID)
    }

    private func late(_ pane: ChatPane) -> Bool {
        pane.statuses.contains { $0.doing == .notPickedUp && $0.agent.ownerID == session.me }
    }

    // MARK: The header

    /// The list's name and people, as in the list, and a +: both people and + open its sharing.
    private func header(_ pane: ChatPane, swatch: Swatch) -> some View {
        let title = session.list(listID)?.displayName ?? pane.title
        let people = session.list(listID).flatMap { ListPeople.of($0, session) }.flatMap { $0.count > 1 ? $0 : nil }
        let controls = HStack(spacing: 8) {
            if let people {
                Button { session.sharing = .list(listID) } label: {
                    ListPeopleRow(people: people, swatch: swatch, most: inCard ? 3 : 4).fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows who it's shared with")
            }
            Button { session.sharing = .list(listID) } label: {
                WxImage("plus", size: .iconSmall)
                    .foregroundStyle(swatch.fgPrimary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(swatch.fillArea))
                    .touchArea(width: 32, height: 32)
            }
            .buttonStyle(PressScale())
            .accessibilityLabel("Add people")
            .accessibilityIdentifier("chat-add-people")
        }
        return Group {
            if inCard {
                // The Mac's, its middle level with the list's name beside it.
                HStack(spacing: 12) {
                    Text(title)
                        .font(DetailFont.font(DetailDesign.titleSize, .bold, .title3))
                        .lineLimit(1)
                        .accessibilityIdentifier("chat-title")
                    Spacer(minLength: 0)
                    controls
                }
                .frame(minHeight: 32)
                .padding(.top, PadPanes.titleCentre - PadPanes.cardMargin.top - 16)
                .padding(.horizontal, PhoneDetail.cardPadding + PhoneDetail.bodyInset)
            } else {
                TitleRowLayout(titleWidth: TitleRowLayout.width(of: title)) {
                    Text(title).font(.largeTitle.bold()).lineLimit(2).accessibilityIdentifier("chat-title")
                    controls
                }
                .padding(.leading, ListEdges.title)
                .padding(.trailing, ListEdges.row)
            }
        }
        .foregroundStyle(inCard ? swatch.fgPrimary : swatch.title)
        .accessibilityAddTraits(.isHeader)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(swatch.bgRaised.ignoresSafeArea(edges: .top))
    }

    // MARK: Messages

    /// A bubble: a message, or what an agent is doing.
    private enum Bubble: Identifiable {
        case message(ChatPane.Message)
        case status(ChatStatus)

        var id: String {
            switch self {
            case .message(let message): message.id
            case .status(let status): "status:" + status.id
            }
        }
        var authorID: String {
            switch self {
            case .message(let message): message.authorID
            case .status(let status): status.id
            }
        }
        var isMine: Bool { if case .message(let message) = self { message.isMine } else { false } }
    }

    private func messages(_ pane: ChatPane, swatch: Swatch) -> some View {
        let bubbles = pane.messages.map(Bubble.message) + pane.statuses.map(Bubble.status)
        let places = B.places(bubbles.map(\.authorID))
        let who = pointed(pane, bubbles: bubbles, places: places)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(bubbles.enumerated()), id: \.element.id) { i, bubble in
                        row(bubble, place: places[i], shape: shape(i, bubbles: bubbles, places: places), pane: pane, swatch: swatch)
                            .overlay(alignment: bubble.isMine ? .bottomTrailing : .bottomLeading) {
                                if let who, who.under == bubble.id { ChatWho(message: who.message, swatch: swatch, indent: bubble.isMine ? 0 : B.face.indent(sizes)) }
                            }
                            .padding(.top, i == 0 ? 0 : places[i].isFirst ? gap : sizes.joinedGap)
                            .id(bubble.id)
                    }
                }
                .padding(.horizontal, side)
                .padding(.top, 9)
                .padding(.bottom, gap)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: who?.message.id)
            }
            // Writing, a tap on or under the messages only puts the keyboard away, as on a to-do's page: it doesn't also open
            // or point at what's under it. A drag still scrolls, and holding a message still opens its menu (Edit).
            .contentShape(Rectangle())
            .highPriorityGesture(TapGesture().onEnded { writing = false }, including: writing && !inCard ? .all : .subviews)
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            // The card grows and shrinks a little every frame: the system keeps the end in place.
            .defaultScrollAnchor(floats && !latest.away ? .bottom : nil, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            // It follows its end (a new message, the keyboard, more lines in the box) until you scroll up.
            .onScrollGeometryChange(for: ChatScroll.self) {
                ChatScroll(end: $0.contentSize.height, bottom: $0.contentOffset.y + $0.contentInsets.top + $0.containerSize.height, height: $0.containerSize.height)
            } action: { old, new in
                #if DEBUG
                DetailMeasure.frames["chat-scroll"] = CGRect(x: 0, y: new.bottom - new.height, width: new.end, height: new.height)
                #endif
                scrolled.at = new
                guard new.height > 0, new.end > 0 else { return }
                motion?.measured(messages: new.end)
                let away = floats && scrolled.opened && !scrolled.follows && !new.isAtEnd
                if away != latest.away { latest = (away, away && latest.missed) }
                // It opens at the first message you haven't seen (once it's laid out: before, it would go to its end after all).
                if !scrolled.opened {
                    scrolled.opened = true
                    if new.end > new.height, let unread = scrolled.unread ?? pane.firstUnread {
                        scrolled.follows = false
                        return DispatchQueue.main.async {
                            scrolled.follows = false
                            proxy.scrollTo(unread, anchor: .top)
                        }
                    }
                } else if !scrolled.touched, new.leftItsEnd(since: old) {
                    scrolled.follows = true
                }
                if floats, old.height != new.height, new.bottom <= new.end + 0.5 { return }
                guard !scrolled.touched, let move = new.move(follows: scrolled.follows) else { return }
                DispatchQueue.main.async { position.scrollTo(edge: move == .end ? .bottom : .top) }
            }
            .onScrollPhaseChange { old, phase in
                let byHand: (ScrollPhase) -> Bool = { $0 == .tracking || $0 == .interacting || $0 == .decelerating }
                scrolled.touched = byHand(phase)
                // Let go (or moved by VoiceOver): at the end it follows that again.
                if phase == .idle, byHand(old) || UIAccessibility.isVoiceOverRunning, let at = scrolled.at { scrolled.follows = at.isAtEnd }
            }
            .onAppear { if scrolled.unread == nil { scrolled.unread = pane.firstUnread } }
            .overlay(alignment: .bottom) { if floats { toLatest(swatch) } }
            .onChange(of: pane.messages.last?.id) {
                if latest.away { latest.missed = true }
                guard pane.messages.last?.isMine == true else { return }
                scrolled.follows = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { position.scrollTo(edge: .bottom) }
            }
        }
    }

    /// The message whose author and time show, and the bubble they're under: the last of its run.
    private func pointed(_ pane: ChatPane, bubbles: [Bubble], places: [B.Place]) -> (message: ChatPane.Message, under: String)? {
        guard let id = session.chat.pointed, let message = pane.messages.first(where: { $0.id == id }), var at = bubbles.firstIndex(where: { $0.id == id }) else { return nil }
        while !places[at].isLast { at += 1 }
        return (message, bubbles[at].id)
    }

    /// A bubble's corners go by its own width and those it's joined to. (One not drawn yet counts as alike.)
    private func shape(_ i: Int, bubbles: [Bubble], places: [B.Place]) -> UnevenRoundedRectangle {
        let width = widths[bubbles[i].id] ?? 0
        func other(_ j: Int) -> Double { widths[bubbles[j].id] ?? width }
        let c = B.corners(width: width, above: places[i].isFirst ? nil : other(i - 1), below: places[i].isLast ? nil : other(i + 1), sizes)
        return bubbles[i].isMine
            ? UnevenRoundedRectangle(topLeadingRadius: c.farTop, bottomLeadingRadius: c.farBottom, bottomTrailingRadius: c.nearBottom, topTrailingRadius: c.nearTop, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: c.nearTop, bottomLeadingRadius: c.nearBottom, bottomTrailingRadius: c.farBottom, topTrailingRadius: c.farTop, style: .continuous)
    }

    private func row(_ bubble: Bubble, place: B.Place, shape: UnevenRoundedRectangle, pane: ChatPane, swatch: Swatch) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            if bubble.isMine {
                Spacer(minLength: B.margin)
            } else {
                Group {
                    if B.face.isOn(place) { face(bubble) } else { Color.clear.frame(height: 1) }
                }
                .frame(width: sizes.faceSize)
                .padding(.trailing, sizes.faceGap)
                .accessibilityHidden(true)
            }
            Group {
                switch bubble {
                case .message(let message): ChatMessageBubble(message: message, names: pane.names, shape: shape, swatch: swatch, listID: listID, canWrite: pane.canWrite)
                case .status(let status): ChatStatusBubble(status: status, shape: shape, swatch: swatch)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if abs((widths[bubble.id] ?? 0) - $0) > 0.5 { widths[bubble.id] = $0 } }
            .measured("chat-" + bubble.id, global: true)
            if !bubble.isMine { Spacer(minLength: B.margin - B.face.indent(sizes)) }
        }
    }

    /// The run's face; an agent's eyes move while it's at work.
    private func face(_ bubble: Bubble) -> some View {
        var until: Date?
        if case .status(let status) = bubble, case .working(let live) = status.doing { until = live }
        return AvatarView(userID: bubble.authorID, size: sizes.faceSize, initialSize: sizes.faceSize * 0.4, initialWeight: .semibold,
                          agentStatus: until == nil ? nil : .working, agentTask: listID, agentLiveUntil: until)
    }

    // MARK: Nothing written yet

    private func empty(_ pane: ChatPane, swatch: Swatch) -> some View {
        ScrollView {
            ChatEmpty(pane: pane, swatch: swatch)
            .padding(.top, floats ? 8 : 0)
            .padding(.leading, floats ? 20 : inCard ? PhoneDetail.cardPadding + PhoneDetail.bodyInset : ListEdges.title)
            .padding(.trailing, side)
            .padding(.bottom, 18)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { motion?.measured(messages: $0) }
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { if writing, !inCard { writing = false } }
    }

    // MARK: Writing

    /// Back to the newest message, filled when one came in meanwhile.
    private func toLatest(_ swatch: Swatch) -> some View {
        Button {
            scrolled.follows = true
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
        } label: {
            WxImage("arrow.down").foregroundStyle(latest.missed ? swatch.onSolid : swatch.ink(\.fgPrimary, on: \.fillBase))
                .frame(width: 32, height: 32)
                .modifier(ChatSurface(fill: latest.missed ? \.solidBase : \.fillBase, alpha: latest.missed ? 1 : 0.94, shape: Circle(), swatch: swatch))
                .touchArea(width: 32, height: 32)
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("Newest message")
        .accessibilityIdentifier("chat-latest")
        .padding(.bottom, 6)
        .scaleEffect(latest.away || reduceMotion ? 1 : 0.7)
        .opacity(latest.away ? 1 : 0)
        .allowsHitTesting(latest.away)
        .accessibilityHidden(!latest.away)
        .animation(.easeOut(duration: 0.18), value: latest.away)
    }

    /// Changes what's being written (a name, a to-do) and writes on after it.
    private func change(_ edit: (inout LinkedText) -> Int) {
        var text = session.chat.draft(listID)
        caret = edit(&text)
        session.chat.setDraft(text, listID)
        writing = true
    }

    /// The navigation, as a to-do's: Back and the box on glass, 10 apart. Writing, Back steps aside: the box
    /// is the bar's full width, with Send at its end, and a tap above it puts the keyboard away (what's typed stays).
    private func bar(_ pane: ChatPane, swatch: Swatch) -> some View {
        let draft = session.chat.draft(listID)
        let empty = draft.text.allSatisfy(\.isWhitespace), editing = pane.canWrite && session.chat.writing(listID).edit != nil
        let offers = writing ? MentionChips.offers(draft.text, caret: caret, listID: listID, session) : nil
        return VStack(alignment: .leading, spacing: 8) {
            if let offers {
                MentionChips(offers: offers, listID: listID, swatch: swatch,
                             pickName: { name in change { $0.write(name, at: offers.typing) } },
                             pickTask: { task in change { $0.put(task.id, title: task.title, at: offers.typing) } })
            }
            // One glass group (the native way to draw glass side by side).
            GlassEffectContainer(spacing: D.navGap) {
                HStack(alignment: .bottom, spacing: D.navGap) {
                    if !writing, !floats, closeDetail?.goesBack != false {
                        Button { if let closeDetail { closeDetail.run() } else { dismiss() } } label: { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                            .buttonStyle(PressScale())
                            .accessibilityLabel("Back to \(session.list(listID)?.displayName ?? pane.title)")
                            .accessibilityIdentifier("chat-back")
                            .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
                    }
                    box(pane, empty: empty, editing: editing, swatch: swatch)
                }
            }
            // One short, eased movement; none with Reduce Motion.
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: writing)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: offers?.ids)
        .padding(.horizontal, floats ? side : inCard ? PadPanes.cardNavigation : D.navSide(writing: writing))
        .padding(.bottom, floats ? side : inCard ? PadPanes.cardNavigation : writing ? D.navAboveKeyboard : D.navBottom(homeIndicator: HomeIndicator.height))
        // Flat controls don't blur what's under them, so the messages end above them.
        .padding(.top, floats ? 6 : inCard ? PadPanes.cardNavigation : 0)
        .background { if inCard { swatch.bgRaised } }
    }

    /// Over the words while a message of yours is being changed: that it is, and an × to stop.
    private func editingLine(_ swatch: Swatch) -> some View {
        HStack(spacing: 6) {
            WxImage("pencil", size: .iconMeta)
            Text("Editing your message").font(DetailFont.font(14, .regular, .footnote)).lineLimit(1)
            Spacer(minLength: 8)
            Button { session.chat.changeWriting(listID) { $0.stop() } } label: {
                WxImage("xmark", size: .iconMeta).frame(width: D.navSend, height: 16).touchArea(width: D.navSend, height: 16)
            }
            .buttonStyle(PressScale())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Stop editing")
            .accessibilityIdentifier("chat-stop-editing")
        }
        .foregroundStyle(swatch.fgSecondary)
        .frame(minHeight: 16)
        .padding(.top, 12)
    }

    /// The box: up to six lines; Return is a new line, the button (or ⌘Return) sends, or saves the message being changed.
    private func box(_ pane: ChatPane, empty: Bool, editing: Bool, swatch: Swatch) -> some View {
        VStack(spacing: 0) {
            if editing { editingLine(swatch) }
            words(pane, empty: empty, editing: editing, swatch: swatch)
        }
        .padding(.leading, floats ? 16 : D.navFieldLeading)
        .padding(.trailing, floats || inCard ? (navControl - D.navSend) / 2 : D.navFieldTrailing)
        .frame(minHeight: navControl)
        .modifier(ChatBoxGround(floats: floats, shape: RoundedRectangle(cornerRadius: navControl / 2, style: .continuous), swatch: swatch))
        .measured("chat-box", global: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-box")
    }

    private func words(_ pane: ChatPane, empty: Bool, editing: Bool, swatch: Swatch) -> some View {
        let title = session.list(listID)?.displayName ?? pane.title
        return HStack(alignment: .bottom, spacing: 8) {
            // Someone who can only view the list: the box is there, off, and says why.
            WritingField(text: Binding(get: { pane.canWrite ? session.chat.draft(listID) : LinkedText() }, set: { session.chat.setDraft($0, listID) }),
                         caret: $caret, focused: $writing,
                         placeholder: pane.canWrite ? String(localized: "Message \(title)…") : String(localized: "You can only view this list"), swatch: swatch,
                         message: .init(names: pane.names, linkTitle: session.store.linkTitle), maxLines: 6, enabled: pane.canWrite,
                         about: session.chat.writing(listID).edit?.messageID, hint: floats ? swatch.ink(\.detailActions, on: \.fillOver) : nil, name: "chat-text", saysStop: !inCard, doneWhenEmpty: true)
                .padding(.top, editing ? 10 : (navControl - 22) / 2)
                .padding(.bottom, (navControl - 22) / 2)
                .frame(maxWidth: .infinity, minHeight: editing ? nil : navControl, alignment: .leading)
                .contentShape(Rectangle())
                // The capsule's padding is the field too.
                .onTapGesture { if pane.canWrite { writing = true } }
            if writing || editing {
                ChatSend(empty: empty, saves: editing, swatch: swatch) { session.sendDraft(listID) }
                    .modifier(BesideFieldLine(side: D.navSend, control: navControl, design: swatch.appearance.font.design))
                    // In the card the box has one ground: nothing to send, nothing there.
                    .opacity(floats && empty ? 0 : 1)
            }
        }
    }
}

/// What only a screen of its own has.
private struct ChatScreen: ViewModifier {
    let on: Bool
    let ground: Color
    func body(content: Content) -> some View {
        if on {
            content.background(ground.ignoresSafeArea()).toolbar(.hidden, for: .navigationBar).navigationBarBackButtonHidden(true)
        } else {
            content
        }
    }
}

/// What's over the messages: the box. Floating, the card's header too, and they scroll under both with the system's own
/// soft edge, which blurs them more the further under they are. The card's colour fades in over that, as on the Mac, so the header
/// and the box are on a calm ground.
private struct ChatEdges: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    let floats: Bool
    let ground: Color
    let bar: AnyView
    /// How tall the box came out, with the room around it.
    @State private var box: CGFloat = 60
    /// How much is scrolled under the header and under the box, 0 to 1: at rest the first and the last message are clear.
    @State private var under = Under()
    private struct Under: Equatable { var top = 0.0, bottom = 0.0 }
    /// How far the edges go past the header and the box: they're whole at the middle of ⋯ and of the box. Solid (Reduce
    /// Transparency), they end where those do.
    private var past: Double { solid ? 0 : ColorSet.Colors.veilSoft - 24 }

    func body(content: Content) -> some View {
        if floats {
            content
                // (Taller than the room it takes, by as much as is scrolled under it: the system's blur reaches as far as the
                // colour does.)
                .safeAreaBar(edge: .top, spacing: -past * under.top) { edge(.top, FloatingChat.phone.header, under.top) }
                .safeAreaBar(edge: .bottom, spacing: -past * under.bottom) { edge(.bottom, box, under.bottom) }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .onScrollGeometryChange(for: Under.self) { at in
                    // (The container is what's between the insets.)
                    let top = at.contentOffset.y + at.contentInsets.top, bottom = at.contentSize.height - top - at.containerSize.height
                    return Under(top: FloatingChat.step(0, 48, top), bottom: FloatingChat.step(0, 48, bottom))
                } action: { under = $1 }
                // (In the bar itself the box is in the scroll view: UIKit scrolled that to it as the keyboard came.)
                .overlay(alignment: .bottom) { bar.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { box = $0 } }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { bar }
        }
    }

    private func edge(_ edge: UnitPoint, _ height: Double, _ under: Double) -> some View {
        Color.clear.frame(height: height + past * under)
            .overlay(alignment: edge == .top ? .top : .bottom) { veil(edge, height: height + past).opacity(under) }
            .allowsHitTesting(false)
    }

    private func veil(_ edge: UnitPoint, height: Double) -> some View {
        let steps = ColorSet.Colors.veil, soft = ColorSet.Colors.veilSoft / height
        let stops = steps.indices.map { Gradient.Stop(color: ground.opacity(steps[$0]), location: $0 == steps.count - 1 ? 1 : min(1, soft * Double($0) / Double(steps.count - 2))) }
        let inner: UnitPoint = edge == .top ? .bottom : .top
        // (Larger letters are readable through the system's blur: where they're soft already, a second one comes over it.)
        return Rectangle().fill(.ultraThinMaterial)
            .mask(LinearGradient(stops: [.init(color: .clear, location: soft * 0.5), .init(color: .black, location: min(1, soft))], startPoint: inner, endPoint: edge))
            .overlay(LinearGradient(stops: stops, startPoint: inner, endPoint: edge))
            .frame(height: height)
    }
}

/// Something over the floating chat's messages: they're blurred behind it, and come through its colour a little. Solid with
/// Reduce Transparency.
struct ChatSurface<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    let fill: KeyPath<ColorSet.Colors, String>
    var alpha = ColorSet.Colors.surfaceAlpha
    let shape: S
    let swatch: Swatch
    func body(content: Content) -> some View {
        content.background {
            if solid || alpha == 1 {
                shape.fill(Color(css: swatch.colors[keyPath: fill]))
            } else {
                shape.fill(.thinMaterial).overlay(shape.fill(Color(css: swatch.colors.surface(swatch.colors[keyPath: fill], alpha: alpha))))
            }
        }
    }
}

/// The box see-through in the floating card, on glass elsewhere.
private struct ChatBoxGround: ViewModifier {
    let floats: Bool
    let shape: RoundedRectangle
    let swatch: Swatch
    func body(content: Content) -> some View {
        if floats { content.modifier(ChatSurface(fill: \.fillOver, shape: shape, swatch: swatch)) } else { content.navGlass(shape, swatch: swatch) }
    }
}

/// Send in the box: a round arrow, filled once there's something to send. A checkmark while a message is being changed.
struct ChatSend: View {
    @Environment(\.inCard) private var inCard
    let empty: Bool
    var saves = false
    let swatch: Swatch
    let send: () -> Void

    var body: some View {
        Button(action: send) {
            WxImage(saves ? "checkmark" : "arrow.up")
                .foregroundStyle(empty ? swatch.fgSecondary : swatch.onSolid)
                .frame(width: D.navSend, height: D.navSend)
                .background(Circle().fill(!empty ? swatch.solidBase : inCard ? swatch.bgRaised : swatch.fillArea))
                .touchArea(width: D.navSend, height: D.navSend)
        }
        .buttonStyle(PressScale())
        .disabled(empty)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(saves ? "Save" : "Send")
        .accessibilityIdentifier("chat-send")
    }
}
