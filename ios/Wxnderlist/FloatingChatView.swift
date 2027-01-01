import SwiftUI
import WxCore

/// Where a list's chat opens: across an iPhone's screen, or in its list's corner, as on the Mac: an iPad's, and the left half of
/// an open folding iPhone's, which has the add field at its bottom.
enum ChatLayout {
    case phone, pad, half
    var wide: Bool { self != .phone }
    var sizes: FloatingChat.Sizes { wide ? FloatingChat.pad : FloatingChat.phone }
    /// From the list's edges to the card, where it's under the name, and what stays free under it.
    static let side = 16.0
    var free: Double { self == .half ? 90 : Self.side }
}

/// Where the list's title and its chat button are on the screen. Read only while the chat is more than its button.
@MainActor @Observable final class ChatPlace {
    var title = CGRect.zero
    /// The name's own room in it, and an iPad's ⋯.
    var name = CGRect.zero
    var options = CGRect.zero
    /// The button; empty in a list with nobody else on it.
    var button = CGRect.zero
    /// The title has scrolled away.
    var gone = false
}

/// What the button and the chat's header show of the people: who's here first, without you.
struct ChatFaces: Equatable {
    var people: [ListPeople.Person] = []
    var shown: [ListPeople.Person] { Array(people.prefix(FloatingChat.mostFaces)) }
    var more: Int { max(0, people.count - FloatingChat.mostFaces) }

    @MainActor static func of(_ listID: String, _ session: Session) -> ChatFaces {
        ChatFaces(people: (session.list(listID).flatMap { ListPeople.of($0, session) } ?? []).filter { $0.userID != session.me })
    }

    static let moreFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
    var moreWords: String { "+\(more)" }
    var moreWidth: Double { more > 0 ? 4 + ceil((moreWords as NSString).size(withAttributes: [.font: Self.moreFont]).width) : 0 }

    func width(unread: Int) -> Double {
        let digits = FloatingChat.count(unread).map { ($0 as NSString).size(withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: FloatingChat.phone.countText, weight: .bold)]).width }
        return FloatingChat.buttonWidth(faces: shown.count, more: moreWidth, count: digits.map { Double($0) }, FloatingChat.phone)
    }
}

/// The list's chat, closed: the other people's faces and a bubble, or how many messages you haven't read.
/// A tap opens it, and so does pulling it down.
struct ChatButton: View {
    @CurrentSession var session
    let listID: String
    let motion: ChatMotion
    let place: ChatPlace
    let stopTyping: () -> Void

    var body: some View {
        let _ = session.version
        let faces = ChatFaces.of(listID, session), unread = (try? session.store.unreadMessages(inList: listID).count) ?? 0
        let width = faces.width(unread: unread)
        Button { stopTyping(); session.openChat(listID) } label: {
            ChatShape(listID: listID, faces: faces, unread: unread, glance: nil, box: .init(x: 0, y: 0, width: width, height: FloatingChat.phone.button, top: FloatingChat.phone.button / 2, bottom: FloatingChat.phone.button / 2),
                      open: 0, preview: 0)
                .contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(PressScale())
        .gesture(ChatPan(way: .down, touched: motion.prepare) { motion.hold() } moved: { motion.drag($0, reach: FloatingChat.pull) } ended: { _, speed in
            if motion.letGo(speed: speed, reach: FloatingChat.pull) { stopTyping(); session.openChat(listID) }
        })
        .opacity(motion.active ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !session.deck.built { place.button = $0 } }
        .onDisappear { place.button = .zero }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Chat with \(faces.people.map { session.member($0.userID).plain }.formatted(.list(type: .and)))")
        .accessibilityValue(value(faces, unread: unread))
        .accessibilityIdentifier("listPeople")
    }

    /// What the count and the rings say.
    private func value(_ faces: ChatFaces, unread: Int) -> String {
        let here = faces.people.filter { $0.idle != nil }.map { p in
            let name = session.member(p.userID).plain
            return p.idle == true ? String(localized: "\(name) is here (idle)") : String(localized: "\(name) is here")
        }
        return ((unread > 0 ? [String(localized: "\(unread) unread")] : []) + here).joined(separator: ", ")
    }
}

/// The button, the new message or the chat, or anything between them: one shape, with the same faces in it all along.
struct ChatShape<Chat: View>: View {
    @CurrentSession var session
    @Environment(\.colorScheme) private var scheme
    let listID: String
    let faces: ChatFaces
    let unread: Int
    let glance: ChatGlance?
    let box: FloatingChat.Box
    let open: Double, preview: Double
    var compact = 0.0
    /// There's no button to come from (nobody else is on the list): it fades in.
    var alone = false
    /// How wide the new message is once it's all there.
    var said = 0.0
    /// How large the chat is once it's open. It's that size all along; the shape uncovers it.
    var chatSize = CGSize.zero
    var layout = ChatLayout.phone
    @ViewBuilder var chat: () -> Chat

    private var s: FloatingChat.Sizes { layout.sizes }

    var body: some View {
        let rows = session.swatch, card = rows.floating, parts = FloatingChat.parts(open: open, preview: preview, previewFloats: !layout.wide)
        let shape = UnevenRoundedRectangle(topLeadingRadius: box.top, bottomLeadingRadius: box.bottom, bottomTrailingRadius: box.bottom, topTrailingRadius: box.top, style: .continuous)
        let ground = rows.bgRaised.mix(with: card.bgRaised, by: parts.lift)
        ZStack(alignment: .topLeading) {
            chat()
                .frame(width: chatSize.width, height: chatSize.height)
                .offset(x: box.width - chatSize.width, y: parts.chatY)
                .opacity(parts.chat * (1 - FloatingChat.step(0, 0.5, compact)))
            if let glance, parts.words > 0 { words(glance, swatch: card).opacity(parts.words) }
            people
            end(rows).opacity(parts.icon)
        }
        .frame(width: box.width, height: box.height, alignment: .topLeading)
        .background(ground)
        .clipShape(shape)
        .background { if parts.lift > 0 { shadow(shape, lift: parts.lift, dark: rows.dark, ground: ground) } }
        .opacity(alone ? FloatingChat.step(0, 0.25, open) : 1)
    }

    /// WxCore's `FloatingShadow`. SwiftUI's have no spread: the wide one's shape is that much smaller, under the card.
    private func shadow(_ shape: UnevenRoundedRectangle, lift: Double, dark: Bool, ground: Color) -> some View {
        let strength = FloatingShadow.opacity(dark: dark), color = dark ? Color.black : Color(css: FloatingShadow.color)
        return ZStack {
            shape.inset(by: -FloatingShadow.wide.spread).fill(ground.shadow(.drop(color: color.opacity(strength.wide * lift), radius: FloatingShadow.wide.blur / 2, y: FloatingShadow.wide.y)))
            shape.fill(ground.shadow(.drop(color: color.opacity(strength.close * lift), radius: FloatingShadow.close.blur / 2, y: FloatingShadow.close.y)))
        }
    }

    // MARK: The faces

    private struct Shown: Identifiable {
        var id: String, idle: Bool?, at: FloatingChat.Face, agent: Bool
        /// The gap around it, and its ring's place in it.
        var gap: Double { 1.4 * at.size / 28 }
    }

    private var people: some View {
        let shown = faces.shown, writer = glance?.userID
        func agent(_ id: String) -> Bool { (try? session.store.fetch(UserRecord.self, id: id))??.isAgent == true }
        var all = shown.enumerated().map { i, p in
            Shown(id: p.userID, idle: p.idle, at: FloatingChat.face(i, writes: p.userID == writer, open: open, preview: preview, s), agent: agent(p.userID))
        }
        if let writer, preview > 0, !shown.contains(where: { $0.userID == writer }) {
            all.append(Shown(id: writer, idle: nil, at: FloatingChat.face(0, writes: true, extra: true, open: open, preview: preview, s), agent: agent(writer)))
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(all.enumerated()), id: \.element.id) { i, one in
                face(one, under: all[(i + 1)...].first { $0.at.opacity > 0 })
            }
            if faces.more > 0 {
                let last = FloatingChat.face(shown.count - 1, writes: false, open: open, preview: preview, s)
                Text(faces.moreWords).font(Font(ChatFaces.moreFont)).foregroundStyle(session.swatch.fgSecondary).fixedSize()
                    .frame(height: last.size)
                    .offset(x: last.x + last.size + 4, y: last.y)
                    .opacity(1 - FloatingChat.step(0.1, 0.75, preview))
            }
        }
    }

    /// The one over it is cut out of it, with a gap: what's behind them shows there. Someone who's here has a ring around
    /// them: green, or yellow while idle.
    private func face(_ one: Shown, under over: Shown?) -> some View {
        let at = one.at, gap = one.gap, live = one.id == glance?.userID ? glance?.liveUntil : nil
        return AvatarView(userID: one.id, size: at.size, initialSize: at.size * 0.36, initialWeight: .semibold,
                          agentStatus: live == nil ? nil : .working, agentTask: listID, agentLiveUntil: live)
            .background {
                if !one.agent, let idle = one.idle {
                    Circle().strokeBorder(idle ? Color(red: 0.96, green: 0.77, blue: 0.09) : Color(red: 0.2, green: 0.78, blue: 0.35), lineWidth: 1.2 * gap).padding(-2.2 * gap)
                }
            }
            .mask {
                ZStack(alignment: .topLeading) {
                    Rectangle().padding(-6)
                    if let over {
                        outline(over).offset(x: over.at.x - at.x, y: over.at.y - at.y).opacity(over.at.opacity).blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            .opacity(at.opacity)
            .offset(x: at.x, y: at.y)
            .accessibilityHidden(true)
    }

    /// All of a face with the gap around it.
    private func outline(_ one: Shown) -> some View {
        Group {
            if one.agent { HexagonRim(grow: one.gap) } else { Circle().padding(one.idle == nil ? -one.gap : -3.2 * one.gap) }
        }
        .frame(width: one.at.size, height: one.at.size)
    }

    // MARK: Its end, and a new message

    /// The bubble, or the count in its place.
    private func end(_ swatch: Swatch) -> some View {
        Group {
            if let count = FloatingChat.count(unread) {
                Text(count)
                    .font(.system(size: s.countText, weight: .bold)).monospacedDigit()
                    .foregroundStyle(swatch.buttons)
                    .padding(.horizontal, s.countPad)
                    .frame(minWidth: s.count, minHeight: s.count)
                    .background(Capsule().fill(swatch.bgBase))
                    .padding(.trailing, s.afterIcon - (s.count - s.icon) / 2)
            } else {
                WxImage("bubble.left", size: .icon).foregroundStyle(swatch.fgSecondary)
                    .padding(.trailing, s.afterIcon)
            }
        }
        .fixedSize()
        .frame(width: box.width, height: s.button, alignment: .trailing)
    }

    /// As the newest comment's bubble on a to-do.
    private func words(_ glance: ChatGlance, swatch: Swatch) -> some View {
        HStack(spacing: layout.wide ? 8 : 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(glance.words ?? "")
                    .font(layout.wide ? Font(Self.lineFont(swatch)) : .system(size: min(18, DetailFont.scaled(D.bubbleText))))
                    .foregroundStyle(glance.isStatus ? swatch.fgSecondary : swatch.fgPrimary)
                if !layout.wide {
                    session.member(glance.userID).text(ownerColor: swatch.fgTertiary)
                        .font(.system(size: min(15, DetailFont.scaled(D.commentMeta, .caption1))))
                        .foregroundStyle(swatch.fgSecondary)
                }
            }
            // (One height whatever the text size, so the words grow only as far as they fit.)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let count = FloatingChat.previewCount(glance.unread) {
                Text(count)
                    .font(.system(size: layout.wide ? s.countText : D.bubbleText, weight: .bold)).monospacedDigit()
                    .foregroundStyle(swatch.buttons)
                    .padding(.horizontal, layout.wide ? s.countPad : 12)
                    .frame(minWidth: s.previewCount, minHeight: s.previewCount)
                    .background(Capsule().fill(session.swatch.bgBase))
            }
        }
        .padding(.leading, s.previewInset + s.previewFace + (layout.wide ? 8 : 10))
        .padding(.trailing, layout.wide && FloatingChat.previewCount(glance.unread) == nil ? FloatingChat.afterWords : (s.preview - s.previewCount) / 2)
        // As wide as it will be, so the words aren't cut differently on the way.
        .frame(width: max(box.width, said), height: s.preview)
        .frame(width: box.width, height: s.preview, alignment: .leading)
    }
}

extension ChatShape {
    /// A new message's line beside a list's name, which is as wide as it.
    static func lineFont(_ swatch: Swatch) -> UIFont {
        let themed = WritingField.font(swatch.appearance.font.design)
        return themed.withSize(min(18, DetailFont.scaled(15)))
    }
}

extension ChatShape where Chat == EmptyView {
    init(listID: String, faces: ChatFaces, unread: Int, glance: ChatGlance?, box: FloatingChat.Box, open: Double, preview: Double) {
        self.init(listID: listID, faces: faces, unread: unread, glance: glance, box: box, open: open, preview: preview) { EmptyView() }
    }
}

/// An agent's hexagon, `grow` larger all round.
nonisolated private struct HexagonRim: Shape {
    let grow: Double
    nonisolated func path(in r: CGRect) -> Path {
        var path = Path()
        for segment in AgentAvatar.hexagon(x: r.minX, y: r.minY, side: r.width) {
            switch segment {
            case let .move(x, y): path.move(to: CGPoint(x: x, y: y))
            case let .line(x, y): path.addLine(to: CGPoint(x: x, y: y))
            case let .quad(cx, cy, x, y): path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
            case .close: path.closeSubpath()
            }
        }
        return path.union(path.strokedPath(StrokeStyle(lineWidth: 2 * grow, lineCap: .round, lineJoin: .round)))
    }
}

/// A list with its chat over it. The list stays as it is; this is over it, and under the bar at the bottom.
/// Which of the three it is comes from the state: the chat is in the path, or the glance has words.
struct FloatingChatLayer: View {
    @CurrentSession var session
    @Environment(\.scenePhase) private var phase
    let listID: String
    let layout: ChatLayout
    let motion: ChatMotion
    let place: ChatPlace
    /// A to-do is being added.
    let adding: Bool
    let stopAdding: () -> Void

    var body: some View {
        let _ = session.version
        ChatGlanceReader(listID: listID, moves: false) { glance in
            let open = session.path.contains(.chat(listID))
            // (Nothing new shows over a to-do's page, or a sheet.)
            let target = ChatMotion.Target(open: open, preview: !open && glance?.words != nil && (layout.wide ? session.path.first == .list(listID) && said(glance) != nil : session.path == [.list(listID)]),
                                           compact: !layout.wide && open && adding, tall: !layout.wide && session.chat.tall.contains(listID))
            GeometryReader { room in
                GeometryReader { screen in
                    ZStack(alignment: .topLeading) {
                        KeyboardFollower(motion: motion).accessibilityHidden(true)
                        if motion.active || target.open || target.preview || motion.prepared {
                            FloatingChatCard(listID: listID, layout: layout, motion: motion, place: place, glance: target.preview ? glance : motion.said, target: target, said: layout.wide ? said(target.preview ? glance : motion.said) : screen.size.width - 2 * FloatingChat.phoneSide,
                                             size: screen.size, safeTop: room.safeAreaInsets.top, origin: screen.frame(in: .global).origin, adding: adding, stopAdding: stopAdding)
                                .opacity(motion.active || target.open || target.preview ? 1 : 0)
                                .allowsHitTesting(motion.active || target.open || target.preview)
                                .accessibilityHidden(!(motion.active || target.open || target.preview))
                        }
                    }
                }
                // (Folded, an iPhone keeps its right side for the camera and the time: the card stays beside them, as the rows do.)
                .ignoresSafeArea(edges: .vertical)
            }
            .onChange(of: target, initial: true) { old, now in
                // Open from the start: it's just there.
                motion.go(now, at: old == now && now.open)
            }
            .onChange(of: glance, initial: true) { _, now in if let now, now.words != nil { motion.said = now } }
        }
        // Whether a notification says it already (PushSetting.shows).
        .task { await session.chat.followNotifications(session.transport) }
        .onReceive(NotificationCenter.default.publisher(for: .pushDidChange)) { _ in Task { await session.chat.followNotifications(session.transport) } }
        .onChange(of: phase) { _, now in if now == .active { Task { await session.chat.followNotifications(session.transport) } } }
    }
}

extension FloatingChatLayer {
    /// How wide the new message is beside the list's name; nil: no room for its words.
    private func said(_ glance: ChatGlance?) -> Double? {
        guard let glance, let words = glance.words, place.button != .zero else { return nil }
        let size = (words as NSString).size(withAttributes: [.font: ChatShape<EmptyView>.lineFont(session.swatch)])
        let digits = FloatingChat.previewCount(glance.unread).map { ($0 as NSString).size(withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: FloatingChat.pad.countText, weight: .bold)]).width }
        let count = digits.map { FloatingChat.countWidth($0, FloatingChat.pad) } ?? 0
        return FloatingChat.padPreviewWidth(words: ceil(size.width) + 2, count: count, room: place.button.maxX - place.nameEnd(session.list(listID)?.displayName ?? "") - 16)
    }
}

extension ChatPlace {
    /// Where the list's name ends on the screen.
    @MainActor func nameEnd(_ title: String) -> Double { name.minX + min(name.width, TitleRowLayout.width(of: title)) }
}

/// Hears of a tap beside an open chat in a wide list, which also does what it does there. One that begins in the chat
/// isn't one, wherever the chat is by the time it ends.
private struct ChatTapBeside: UIViewRepresentable {
    /// Whether the chat is there, from the layer's top left.
    let covers: (CGPoint) -> Bool
    let tapped: () -> Void

    func makeUIView(context: Context) -> Beside { Beside() }
    func updateUIView(_ view: Beside, context: Context) { (view.covers, view.tapped) = (covers, tapped) }
    static func dismantleUIView(_ view: Beside, coordinator: ()) { view.stop() }

    final class Beside: UIView, UIGestureRecognizerDelegate {
        var covers: (CGPoint) -> Bool = { _ in true }, tapped: () -> Void = {}
        private var taps: UITapGestureRecognizer?
        /// What was being written in as the finger came down.
        private weak var writing: UIView?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard let window else { return }
            let taps = UITapGestureRecognizer(target: self, action: #selector(tap))
            (taps.cancelsTouchesInView, taps.delegate) = (false, self)
            window.addGestureRecognizer(taps)
            self.taps = taps
        }

        func stop() {
            taps.map { $0.view?.removeGestureRecognizer($0) }
            taps = nil
        }

        /// (What's tapped may take the keyboard, a moment later. Else it goes.)
        @objc private func tap() {
            tapped()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak writing] in
                if writing?.isFirstResponder == true { writing?.resignFirstResponder() }
            }
        }

        private func first(in view: UIView) -> UIView? {
            view.isFirstResponder ? view : view.subviews.lazy.compactMap { self.first(in: $0) }.first
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // (Not in a menu or a sheet over it all.)
            guard let root = window?.rootViewController, root.presentedViewController == nil, touch.view?.isDescendant(of: root.view) == true else { return false }
            guard !covers(touch.location(in: self)) else { return false }
            writing = window.flatMap { first(in: $0) }
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// What's beside an open chat. The rows under it hear of no taps, but the list still scrolls: its own scrolling gesture is on
/// this view while the chat is open.
private struct ChatOutside: UIViewRepresentable {
    let tapped: () -> Void

    func makeUIView(context: Context) -> Outside { Outside() }
    func updateUIView(_ view: Outside, context: Context) { view.tapped = tapped }
    static func dismantleUIView(_ view: Outside, coordinator: ()) { view.giveBack() }

    final class Outside: UIView, UIGestureRecognizerDelegate {
        var tapped: () -> Void = {}
        private weak var list: UICollectionView?
        private var seeking = false

        init() {
            super.init(frame: .zero)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
            // Sideways nothing happens: no other list comes in under the chat.
            let sideways = UIPanGestureRecognizer()
            sideways.delegate = self
            addGestureRecognizer(sideways)
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func tap() { tapped() }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard !seeking else { return nil }
            let hit = super.hitTest(point, with: event)
            if hit === self { take(at: point) }
            return hit
        }

        /// The list under the finger.
        private func take(at point: CGPoint) {
            guard let window else { return }
            seeking = true
            var under = window.hitTest(convert(point, to: window), with: nil)
            seeking = false
            while let v = under, !(v is UICollectionView) { under = v.superview }
            guard let found = under as? UICollectionView, found.isScrollEnabled, found.panGestureRecognizer.view !== self else { return }
            giveBack()
            list = found
            addGestureRecognizer(found.panGestureRecognizer)
        }

        func giveBack() {
            guard let list, list.panGestureRecognizer.view === self else { return }
            list.addGestureRecognizer(list.panGestureRecognizer)
            self.list = nil
        }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            if window == nil { giveBack() }
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer, pan.delegate === self else { return true }
            let v = pan.velocity(in: self)
            return abs(v.x) > abs(v.y)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view !== self
        }
    }
}

/// A view that knows nothing of the keyboard and the screen's edges. The card makes its own room for both; told of them
/// too, its scroll view grew under the keyboard as they met, and lost its place.
private struct NoSafeArea<Content: View>: UIViewControllerRepresentable {
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let controller = UIHostingController(rootView: AnyView(EmptyView()))
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<AnyView>, context: Context) {
        // (Only what the chat reads. All of it has SwiftUI's own flags too: whether VoiceOver or a test reads the screen, as it
        // was then. Opened before that began, the chat had nothing in it for them.)
        let session = context.environment[Session.self], swatch = session?.swatch
        controller.rootView = AnyView(content().tint(swatch?.buttons).fontDesign(swatch?.appearance.font.design).environment(session).environment(\.scenePhase, context.environment.scenePhase))
    }
}

/// What the layer draws while there's more than the button.
private struct FloatingChatCard: View {
    @CurrentSession var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let listID: String
    let layout: ChatLayout
    let motion: ChatMotion
    let place: ChatPlace
    let glance: ChatGlance?
    let target: ChatMotion.Target
    /// How wide a new message is; nil: there's no room for one.
    let said: Double?
    let size: CGSize
    let safeTop: CGFloat
    /// Where the screen's top left is for the places measured.
    let origin: CGPoint
    let adding: Bool
    let stopAdding: () -> Void
    /// How tall a wide one was as a finger took its handle.
    @State private var held: Double?

    private var s: FloatingChat.Sizes { layout.sizes }

    var body: some View {
        let _ = session.version
        let now = motion.now, faces = ChatFaces.of(listID, session), pane = (try? session.store.chatPane(list: listID)) ?? nil
        let unread = (try? session.store.unreadMessages(inList: listID).count) ?? 0
        let top = top, button = button(faces, unread: unread), bare = pane?.isEmpty == true
        let tall = reduceMotion ? now.tall.rounded() : now.tall
        let rest = card(now, button, keyboard: 0, bare: bare, top: top, tall: tall), normal = card(now, button, keyboard: 0, bare: bare, top: top).height, up = card(now, button, keyboard: now.keyboardFull, bare: bare, top: top)
        let k = now.keyboardFull > 0 ? min(1, now.keyboard / now.keyboardFull) : 0
        let full = CGSize(width: rest.width, height: rest.height + (up.height - rest.height) * k)
        let small = FloatingChat.Box(x: rest.x, y: rest.y, width: rest.width, height: full.height + (FloatingChat.compactHeight - full.height) * now.compact, top: rest.top, bottom: rest.bottom)
        let preview = layout.wide ? line(button) : FloatingChat.phonePreview(width: size.width, top: top)
        ZStack(alignment: .topLeading) {
            if target.open {
                if layout.wide { beside(FloatingChat.Box(x: rest.x, y: rest.y, width: rest.width, height: full.height, top: 0, bottom: 0)) } else { outside }
            }
            let handled = !layout.wide && FloatingChat.phoneHandle(height: size.height, top: top, content: now.content, tall: target.tall, bare: bare, keyboard: motion.hasKeyboard, compact: target.compact || now.compact > 0)
            let pull = handled ? Pull(span: FloatingChat.phoneTall(height: size.height, top: top) - normal, reach: FloatingChat.reach(card: normal)) : nil
            if reduceMotion {
                // Only fades: each where it ends.
                if now.preview > 0 { shape(faces, unread, preview, open: 0, preview: 1, now, full, pane).opacity(now.preview) }
                if now.open > 0 || target.open {
                    let large = FloatingChat.Box(x: rest.x, y: rest.y, width: rest.width, height: full.height, top: rest.top, bottom: rest.bottom)
                    shape(faces, unread, large, open: 1, preview: 0, now.with(compact: 0), full, pane).opacity(now.open * (1 - now.compact) * min(1, abs(2 * now.tall - 1)))
                        .allowsHitTesting(!target.compact).accessibilityHidden(target.compact)
                    if now.compact > 0 {
                        let tiny = FloatingChat.Box(x: rest.x, y: rest.y, width: rest.width, height: FloatingChat.compactHeight, top: rest.top, bottom: rest.bottom)
                        shape(faces, unread, tiny, open: 1, preview: 0, now.with(compact: 1), full, pane, chat: false).opacity(now.open * now.compact)
                            .allowsHitTesting(target.compact).accessibilityHidden(!target.compact)
                    }
                }
                if now.open + now.preview < 1, !faces.people.isEmpty { shape(faces, unread, button, open: 0, preview: 0, now, full, nil).opacity(1 - now.open - now.preview) }
            } else {
                shape(faces, unread, FloatingChat.shape(button: button, preview: preview, card: small, open: now.open, preview: now.preview), open: now.open, preview: now.preview, now, full, pane)
            }
            if target.open, let pull {
                // (Beside the card, not in it: the chat under it would take its touches.)
                handle(pull).frame(width: rest.width)
                    .opacity(FloatingChat.step(0.45, 0.9, now.open) * (reduceMotion ? min(1, abs(2 * now.tall - 1)) : 1))
                    .offset(x: rest.x, y: (reduceMotion ? rest.maxY : rest.maxY * now.open + button.maxY * (1 - now.open)) - FloatingChat.phone.inside)
            }
            // (With a keyboard of its own the iPad shows at most a small bar: it can still be dragged.)
            if target.open, layout.wide, !bare, now.keyboard < 200 {
                sizeHandle(rest, most: card(now, button, keyboard: 0, bare: false, top: top, wanted: .greatestFiniteMagnitude).height).frame(width: rest.width)
                    .opacity(FloatingChat.step(0.45, 0.9, now.open) * min(1, (200 - now.keyboard) / 100))
                    .offset(x: rest.x, y: (reduceMotion ? rest.y + full.height : (rest.y + full.height) * now.open + button.maxY * (1 - now.open)) - s.inside)
            }
            if !layout.wide { done(button, shown: FloatingChat.step(0.45, 0.9, now.open)) }
        }
        .onChange(of: layout.wide ? ChatMotion.Wide(bare: bare, set: session.chat.height) : nil, initial: true) { _, wide in motion.wide = wide }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// `wanted`: how tall a wide one would be; nil: as its messages, or as you dragged it.
    private func card(_ now: ChatMotion.Now, _ button: FloatingChat.Box, keyboard: Double, bare: Bool, top: Double, tall: Double = 0, wanted: Double? = nil) -> FloatingChat.Box {
        guard layout.wide else {
            return FloatingChat.phoneCard(width: size.width, height: size.height, keyboard: keyboard, top: top, content: now.content > 0 ? now.content : 1000, box: 0, bare: bare, writing: keyboard > 0, tall: tall)
        }
        let wanted = wanted ?? (now.content > 0 ? s.header + now.content : FloatingChat.macTall(content: 1000, bare: bare, set: session.chat.height))
        return FloatingChat.padCard(width: size.width, height: size.height, keyboard: keyboard, side: ChatLayout.side, button: (button.maxX, button.y),
                                    title: place.gone && layout == .half ? .infinity : place.nameEnd(session.list(listID)?.displayName ?? "") - origin.x, under: top, free: layout.free, tall: wanted)
    }

    /// A new message, in the button's place and to the left of it.
    private func line(_ button: FloatingChat.Box) -> FloatingChat.Box {
        let width = said ?? button.width
        return FloatingChat.Box(x: button.maxX - width, y: button.y, width: width, height: s.preview, top: s.preview / 2, bottom: s.preview / 2)
    }

    /// Under the title; with that scrolled away, under the bar that has the name then. (A wide one's is its top where it doesn't fit
    /// beside the name: under the button, or the name where that has a line of its own.)
    private var top: Double {
        let bar = safeTop + DeckBarTitle.height
        if layout.wide {
            if layout == .half, place.gone { return safeTop + 8 }
            let button = place.button == .zero ? place.options : place.button
            return (place.name.minY >= button.midY ? place.name.maxY : button.midY + s.button / 2) + 10 - origin.y
        }
        return max(place.gone ? 0 : place.title.maxY - origin.y + ListEdges.underTitle - 7, bar + 4)
    }

    private func button(_ faces: ChatFaces, unread: Int) -> FloatingChat.Box {
        let width = faces.width(unread: unread)
        let alone = place.options == .zero ? place.title : CGRect(x: place.options.minX - 10 - width, y: place.options.minY, width: width, height: place.options.height)
        let at = place.button == .zero && layout.wide ? alone : place.button == .zero ? CGRect(x: size.width - D.navSide - width + origin.x, y: place.title.minY + (TitleRowLayout.line - s.button) / 2, width: width, height: s.button) : place.button
        // (Its width now: a count that comes or goes is measured a moment later.)
        return FloatingChat.Box(x: at.maxX - origin.x - width, y: place.gone && layout != .pad ? -2 * s.button : at.midY - origin.y - s.button / 2, width: width, height: s.button, top: s.button / 2, bottom: s.button / 2)
    }

    /// Everywhere else on the list. A tap there puts the keyboard away first, and then the chat; a drag scrolls the list.
    private var outside: some View {
        ChatOutside {
            if adding || motion.isWriting { stopAdding(); Self.endWriting() } else { close() }
        }
        .accessibilityHidden(true)
    }

    /// Beside a wide one: a tap closes it, and does what it does there.
    private func beside(_ box: FloatingChat.Box) -> some View {
        ChatTapBeside(covers: { $0.x >= box.x && $0.x <= box.maxX && $0.y >= box.y && $0.y <= box.maxY + 16 }) { session.closeChat(listID) }
            .accessibilityHidden(true)
    }

    static func endWriting() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

    private func close() {
        Self.endWriting()
        session.closeChat(listID)
    }

    /// In the button's place beside the title.
    private func done(_ button: FloatingChat.Box, shown: Double) -> some View {
        Button { stopAdding(); close() } label: {
            Text("Done").font(.system(size: 17, weight: .semibold)).foregroundStyle(session.swatch.title).fixedSize()
                .padding(.horizontal, 4)
                .frame(height: button.height)
                .touchArea(width: 48, height: button.height)
        }
        .buttonStyle(PressScale())
        .accessibilityIdentifier("chat-done")
        .frame(width: size.width, alignment: .trailing)
        .offset(x: button.maxX - size.width, y: place.gone ? safeTop + (DeckBarTitle.height - button.height) / 2 : button.y)
        .opacity(shown)
        .allowsHitTesting(target.open)
        .accessibilityHidden(!target.open)
    }

    private func shape(_ faces: ChatFaces, _ unread: Int, _ box: FloatingChat.Box, open: Double, preview: Double, _ now: ChatMotion.Now, _ full: CGSize, _ pane: ChatPane?, chat: Bool = true) -> some View {
        ChatShape(listID: listID, faces: faces, unread: unread, glance: glance, box: box, open: open, preview: preview, compact: now.compact,
                  alone: faces.people.isEmpty && preview == 0, said: said ?? 0, chatSize: full, layout: layout) {
            if chat, open > 0 || target.open || motion.prepared, pane != nil { NoSafeArea { ListChatView(listID: listID, motion: motion).id(listID) }.allowsHitTesting(target.open && !target.compact) }
        }
        .overlay(alignment: .topTrailing) { if target.open, !target.compact { header(full, open: open) } }
        .overlay(alignment: .topLeading) {
            if now.compact > 0, let message = pane?.messages.last { newest(message, width: box.width).opacity(FloatingChat.step(0.4, 1, now.compact) * open) }
        }
        .overlay { if !target.open || target.compact { whole(box) } }
        .offset(x: box.x, y: box.y)
        .accessibilityAction(.escape) { close() }
    }

    /// How far the handle goes: to tall, and up to closed.
    private struct Pull { let span: Double, reach: Double }

    /// Under the box: pulled down the card is tall, pushed up it's as before, and then it closes. It can be held a little below
    /// the card too.
    private func handle(_ pull: Pull) -> some View {
        let gap = FloatingChat.phone.inside
        return ChatGrip { motion.hold() } moved: { motion.pull($0, span: pull.span, reach: pull.reach) } ended: { y, speed in
            switch motion.letGoOfHandle(y, speed: speed, span: pull.span, reach: pull.reach) {
            case .closed: close()
            case .tall: session.chat.setTall(true, listID)
            case .normal: session.chat.setTall(false, listID)
            }
        }
        .frame(height: gap + 16)
        .overlay(alignment: .top) {
            handleMark
        }
        .accessibilityElement()
        .accessibilityLabel("Chat height")
        .accessibilityValue(target.tall ? "Tall" : "Normal")
        .accessibilityAdjustableAction { session.chat.setTall($0 == .increment, listID) }
        .accessibilityIdentifier("chat-height")
    }

    /// Under a wide one's box: it's as tall as you drag it, and twice tapped as tall as its messages again.
    private func sizeHandle(_ rest: FloatingChat.Box, most: Double) -> some View {
        ChatGrip { held = rest.height } moved: { y in
            guard let held else { return }
            motion.size(to: FloatingChat.macSet(held + y, most: most))
        } ended: { y, _ in
            if let held, y != 0 { session.chat.height = FloatingChat.macSet(held + y, most: most) }
            held = nil
            motion.wide?.set = session.chat.height
            motion.sized()
        } tappedTwice: { session.chat.height = nil }
        .frame(height: s.inside + 16)
        .overlay(alignment: .top) { handleMark }
        .accessibilityElement()
        .accessibilityLabel("Chat height")
        .accessibilityValue("\(Int(rest.height)) points")
        .accessibilityAdjustableAction { session.chat.height = FloatingChat.macSet(rest.height + ($0 == .increment ? 80 : -80), most: most) }
        .accessibilityIdentifier("chat-height")
    }

    private var handleMark: some View {
        Capsule().fill(session.swatch.floating.fgTertiary.opacity(0.6)).frame(width: 36, height: 4).frame(height: s.inside).allowsHitTesting(false)
    }

    /// The header: it's pushed up to close the chat. ⋯ is the list's sharing.
    private func header(_ full: CGSize, open: Double) -> some View {
        let swatch = session.swatch.floating, reach = layout.wide ? FloatingChat.leastReach : FloatingChat.reach(card: full.height)
        return Color.clear.contentShape(Rectangle())
            .frame(height: s.header)
            .gesture(ChatPan(way: .both) { motion.hold() } moved: { motion.drag($0, reach: reach) } ended: { _, speed in
                if !motion.letGo(speed: speed, reach: reach) { close() }
            })
            .overlay(alignment: .topTrailing) {
                HStack(spacing: FloatingChat.controlGap) {
                    Button { session.sharing = .list(listID) } label: { control("ellipsis", swatch) }
                        .accessibilityLabel("Share")
                        .accessibilityIdentifier("chat-share")
                    if layout.wide {
                        Button { stopAdding(); close() } label: { control("xmark", swatch) }
                            // (While a message is being changed, Esc stops that.)
                            .keyboardShortcut(session.chat.writing(listID).edit == nil ? .cancelAction : nil)
                            .accessibilityLabel("Close the chat")
                            .accessibilityIdentifier("chat-done")
                    }
                }
                .buttonStyle(PressScale())
                .padding([.top, .trailing], FloatingChat.controlGap)
                .opacity(FloatingChat.step(0.45, 0.9, open))
            }
            .frame(width: full.width)
            .accessibilityElement(children: .contain)
    }

    private func control(_ symbol: String, _ swatch: Swatch) -> some View {
        WxImage(symbol, size: .icon).foregroundStyle(swatch.ink(\.pills, on: \.fillOver))
            .frame(width: FloatingChat.control, height: FloatingChat.control)
            .modifier(ChatSurface(fill: \.fillOver, shape: Circle(), swatch: swatch))
            .touchArea(width: FloatingChat.control, height: FloatingChat.control)
    }

    /// While a to-do is being added: who wrote last, and what.
    private func newest(_ message: ChatPane.Message, width: Double) -> some View {
        let swatch = session.swatch.floating
        return Text("\(Text(message.author).fontWeight(.semibold)) \(session.store.chatLine(message.text))")
            .font(.system(size: min(17, DetailFont.scaled(15, .subheadline))))
            .foregroundStyle(swatch.fgPrimary)
            .lineLimit(2)
            .padding(.horizontal, 16)
            .frame(width: width, alignment: .leading)
            .offset(y: 47)
            .accessibilityHidden(true)
    }

    /// All of it is a button: a new message opens the chat, and so does the small one. Pushed up, a new message folds away.
    private func whole(_ box: FloatingChat.Box) -> some View {
        let who = glance.map { session.member($0.userID).spoken } ?? ""
        return Color.clear.contentShape(RoundedRectangle(cornerRadius: box.top))
            .onTapGesture { openIt() }
            .gesture(ChatPan(way: target.open ? .up : .both, touched: motion.prepare) { motion.hold() } moved: { y in
                if y > 0 { motion.drag(y, reach: FloatingChat.pull) }
            } ended: { y, speed in
                let opens = motion.letGo(speed: target.open ? 0 : max(0, speed), reach: FloatingChat.pull)
                if target.open { return }
                if opens, y > 0 { openIt() } else if FloatingChat.folds(moved: y, speed: speed) { session.chat.fold(listID); session.version += 1 }
            })
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(target.open ? "Open the chat" : "\(who): \(glance?.words ?? ""). \(glance?.unread ?? 0) unread. Open the chat")
            .accessibilityIdentifier(target.open ? "chat-small" : "chat-glance")
            .accessibilityAction { openIt() }
    }

    private func openIt() {
        stopAdding()
        if !target.open { session.openChat(listID) }
    }
}
