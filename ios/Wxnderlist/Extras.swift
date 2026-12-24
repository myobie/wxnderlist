import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WxCore

// MARK: - Avatars

/// A round profile picture, or initials on a colour.
struct AvatarView: View {
    @CurrentSession var session
    let userID: String?
    var size: CGFloat = 28
    /// The initials' size (nil: in step with the size).
    var initialSize: CGFloat? = nil
    /// The initials' weight when `initialSize` is given.
    var initialWeight: Font.Weight = .bold
    /// Whose initials to show when the person isn't in the store yet (an agent suggested
    /// before it's on any of your lists).
    var fallbackName: String? = nil
    /// An agent's status on the to-do this is for (rows): its eyes' shape. Nil elsewhere (still eyes).
    var agentStatus: AgentWorkStatus? = nil
    /// The to-do this is for (rows): where in their loop the eyes are.
    var agentTask: String? = nil
    /// Until when the agent is at work on that to-do now (AgentWorkState): its eyes move till then.
    var agentLiveUntil: Date? = nil
    @State private var image: UIImage?
    @State private var loadedKey: String?

    var body: some View {
        let _ = session.version
        // One of your own agents not synced here yet is still an agent (AvatarKind).
        let user = session.store.avatarUser(userID, ownAgents: session.ownAgents.map(\.user))
        if let user, user.isAgent {
            // People stay round; an agent is its hexagon with eyes (WxCore's AgentAvatar).
            AgentFaceView(color: AgentColor.of(user), status: agentStatus, phase: AgentAvatar.phase(agent: user.id, task: agentTask), size: size, dark: session.swatch.dark,
                          liveUntil: agentLiveUntil)
        } else {
            picture(user)
        }
    }

    func picture(_ user: UserRecord?) -> some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                // StableHash, not hashValue: the same colour on every launch.
                let name = user?.name ?? fallbackName ?? "?"
                Circle().fill(Color(hue: StableHash.hue(name), saturation: 0.45, brightness: 0.75))
                Text(initials(name)).font(initialSize.map { .system(size: $0, weight: initialWeight) } ?? .system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        // Keyed by person and picture: a different person or picture loads afresh,
        // and a failed load is retried at the next change or finished sync (only a loaded picture counts).
        .task(id: "\(userID ?? "")|\(user?.avatarKey ?? "")|\(session.version)|\(lastSync(whileMissing: user?.avatarKey))") {
            if loadedKey != user?.avatarKey || user == nil { image = nil }
            guard let user, let key = user.avatarKey, key != loadedKey else { return }
            if let url = try? await FileCache.shared.avatar(user, engine: session.engine), let picture = Thumbnail.image(at: url, maxPixelSize: 256) {
                image = UIImage(cgImage: picture)
                loadedKey = key
            }
        }
    }

    /// When the last sync finished, read only while `key`'s picture isn't here: with it loaded, a sync redraws nothing.
    func lastSync(whileMissing key: String?) -> String {
        guard let key, key != loadedKey, case .idle(let at) = session.status else { return "" }
        return "\(at.timeIntervalSinceReferenceDate)"
    }

    func initials(_ name: String) -> String { Initials.of(name) }
}

/// An agent's face (WxCore's AgentAvatar): a rounded hexagon in its colour and two
/// eyes, scaled from the 20-unit grid. The eyes move, from the clock, only while the agent
/// is at work now (until `liveUntil`, AgentAvatar.moves), it's drawn and the app is active;
/// still otherwise, with Reduce Motion (and in the checks).
struct AgentFaceView: View {
    let color: AgentColor
    let status: AgentWorkStatus?
    /// Where in their loop the eyes are (AgentAvatar.phase): faces side by side move out of step.
    var phase: Double = 0
    var size: CGFloat = 20
    let dark: Bool
    /// Without eyes: Settings' colour swatches not chosen.
    var showsEyes = true
    /// Until when the agent is at work now (AgentWorkState): the eyes move till then.
    var liveUntil: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Drawn again at liveUntil, when the eyes stop.
        TimelineView(.explicit(liveUntil.map { [$0] } ?? [])) { _ in
            // Still for the checks too (WX_NO_ANIMATIONS: they wait for the screen to stop changing).
            let moves = AgentAvatar.moves(status, liveUntil: liveUntil, at: Date(), reducedMotion: reduceMotion || Automation.noAnimations) && scenePhase == .active
            TimelineView(.animation(paused: !moves)) { context in
                Canvas { gc, canvas in
                    let t = moves ? context.date.timeIntervalSinceReferenceDate : 0
                    Self.draw(in: &gc, size: canvas, color: color, eyes: showsEyes ? AgentAvatar.eyes(status, t: t, reducedMotion: !moves, phase: phase) : [], dark: dark)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func draw(in gc: inout GraphicsContext, size: CGSize, color: AgentColor, eyes: [AgentAvatar.Eye], dark: Bool) {
        let s = min(size.width, size.height) / 20
        let ox = size.width / 2 - 10 * s, oy = size.height / 2 - 10 * s
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var hexagon = Path()
        for segment in AgentAvatar.hexagon {
            switch segment {
            case let .move(x, y): hexagon.move(to: p(x, y))
            case let .line(x, y): hexagon.addLine(to: p(x, y))
            case let .quad(cx, cy, x, y): hexagon.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .close: hexagon.closeSubpath()
            }
        }
        gc.fill(hexagon, with: .color(Color(css: color.hex(dark: dark))))
        for eye in eyes {
            let r = eye.rect
            let rect = CGRect(x: ox + r.x * s, y: oy + r.y * s, width: r.width * s, height: r.height * s)
            gc.fill(Path(roundedRect: rect, cornerRadius: eye.radius * s), with: .color(Color(css: AgentColor.eyesHex(dark: dark))))
        }
    }
}

// MARK: - Toast

struct ToastOverlay: View {
    @CurrentSession var session

    var body: some View {
        if let toast = session.toast {
            HStack {
                Text(toast.message).lineLimit(1)
                if toast.undo != nil {
                    Button("Undo") { session.undoToast() }.bold()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 70)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Tags

/// Titles with #tags tinted; the tags themselves are links to a tag search.
/// A title with its #tags as links in the theme's colour.
func taggedTitle(_ title: String, color: Color = .accentColor) -> AttributedString {
    var s = AttributedString(title)
    for tag in QuickAdd.hashtags(in: title) {
        var search = s.startIndex
        while let range = s[search...].range(of: "#\(tag)", options: .caseInsensitive) {
            s[range].foregroundColor = color
            s[range].link = URL(string: "wxnderlist://tag/\(tag)")
            search = range.upperBound
        }
    }
    return s
}

// MARK: - Search

/// The search field at the bottom of the lists: commands and search in one,
/// like ⌘K (WxCore CommandSearch): commands first, then lists, then items,
/// then "Show all results". A #tag shows its to-dos; ">" shows commands only.
struct SearchResultsView: View {
    @CurrentSession var session
    let query: String
    @State private var showingAll: String?

    var body: some View {
        let _ = session.version
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.hasPrefix("#") && !q.contains(" ") {
            everything(q, tagged: true)
        } else if showingAll == q {
            everything(q, tagged: false)
        } else {
            let results = session.commandResults(q)
            // The quick add row is always there: "nothing found" is when it's all there is.
            if results.allSatisfy({ if case .add = $0 { true } else { false } }) {
                ContentUnavailableView.search(text: q)
            } else {
                let commands = results.compactMap { if case .command(let c) = $0 { c } else { nil } }
                let found = results.compactMap { if case .list(let id, let title) = $0 { (id: id, title: title) } else { nil } }
                let items = results.compactMap { if case .item(let id, _, _, _, _) = $0 { session.task(id) } else { nil } }
                if !commands.isEmpty {
                    Section(heading: "Commands") {
                        ForEach(commands) { c in
                            Button {
                                session.searchQuery = ""
                                session.runCommand(c.id)
                            } label: {
                                HStack {
                                    Text(c.glyph).font(.caption.bold()).frame(width: 22, height: 22)
                                        .background(session.swatch.buttons.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                                    Text(c.label)
                                }
                            }
                        }
                    }
                }
                if !found.isEmpty {
                    Section(heading: "Lists") {
                        ForEach(found, id: \.id) { l in
                            NavigationLink(value: Destination.list(l.id)) { Label(l.title, icon: "list.bullet") }
                        }
                    }
                }
                if !items.isEmpty {
                    Section(heading: "Items") {
                        ForEach(items, id: \.id) { TaskRow(content: session.rowContent($0, showList: true)) }
                        // Like "Show completed": a link under the rows, no card.
                        Button("Show All Results") { showingAll = q }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(session.swatch.buttons)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
    }

    /// Every match, grouped by list (a #tag's to-dos, or the full search).
    @ViewBuilder func everything(_ q: String, tagged: Bool) -> some View {
        let results: [TaskRecord] = tagged ? ((try? session.store.tagged(q)) ?? []) : ((try? session.store.search(q)) ?? []).map(\.task)
        if results.isEmpty {
            ContentUnavailableView.search(text: q)
        } else {
            ForEach((try? session.store.groupedByList(results)) ?? [], id: \.list.id) { group in
                Section {
                    ForEach(group.tasks, id: \.id) { TaskRow(content: session.rowContent($0, showList: false)) }
                } header: {
                    Heading(verbatim: group.list.displayName)
                }
            }
        }
    }
}

// MARK: - Activity and conversations

/// What others did on your lists, as events (WxCore's `ActivityFeed`, like the
/// Mac and the web): invitations pinned, then days, each event a sentence (who,
/// what, where, when) with what it's about nested under it as cards, a timeline
/// joining the day's events. `A` holds its numbers. Closing marks it read.
///
/// Given `history`, it draws a to-do's or list's history the same way (HistoryView):
/// `ActivityFeed.items(history:)`, without its sheet's chrome, and a line's menu goes back.
struct ActivityView: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss

    /// A history drawn as the activity: its entries (newest first) and going back from one.
    struct History {
        var entries: [HistoryEntry]
        var isList: Bool
        var restore: (HistoryEntry) -> Void
        var restoreList: (HistoryEntry) -> Void
    }
    var history: History? = nil

    /// The design's numbers (points), from an event's avatar top; its text starts 3 below.
    enum A {
        static let margin: CGFloat = 20, avatar: CGFloat = 24, textX: CGFloat = 56
        /// Cards 44 high, the box 18, titles 15 (a step smaller than a list's, as on Mac and web).
        static let cardHeight: CGFloat = 44, cardGap: CGFloat = 2, box: CGFloat = 18, cardPadding: CGFloat = 11, titleSize: CGFloat = 15
        static let referenceX: CGFloat = 85, bubblePadding: CGFloat = 11, bubbleLine: CGFloat = 19.5
        /// From an event's bottom to the next one's text (or the next day's name).
        static let eventGap: CGFloat = 16
        /// The title bar: "Activity" 30 from the top, "Done" 24.5 from the right, the divider at 60.
        static let headHeight: CGFloat = 60, doneRight: CGFloat = 24.5
    }

    /// The system's grouped colours, so the sheet reads as iOS in light and dark: a grouped
    /// ground with raised cards (the theme's ground and raised cards all but merged in light).
    enum C {
        static let ground = Color(.systemGroupedBackground)
        static let card = Color(.secondarySystemGroupedBackground)
        static let line = Color(.separator)
        static let emptyBox = Color(.tertiarySystemFill)
    }

    var body: some View {
        let _ = session.version
        let swatch = session.swatch
        let feed = history.map { ActivityFeed.build(ActivityFeed.items(history: $0.entries)) } ?? ActivityFeed.build((try? session.store.activity()) ?? [])
        if history != nil {
            // In HistoryView's navigation: its title, no Done, nothing to mark read.
            days(feed, swatch: swatch).background(C.ground)
                // Every text in the theme's font style (rounded, serif…), as the to-do rows.
                .fontDesign(swatch.appearance.font.design)
        } else {
            NavigationStack {
                days(feed, swatch: swatch)
                    .safeAreaInset(edge: .top, spacing: 0) { titleBar(swatch: swatch) }
                    .background(C.ground)
                    .toolbar(.hidden, for: .navigationBar)
                    .onDisappear { markAllRead() }
            }
            .presentationBackground(C.ground)
            .presentationDragIndicator(.visible)
            // Every text in the theme's font style (rounded, serif…), as the to-do rows.
            .fontDesign(swatch.appearance.font.design)
            .reportSheet(session, host: .activity)
        }
    }

    /// Invitations, then the days and their events.
    func days(_ feed: ActivityFeed.Feed, swatch: Swatch) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if feed.invitations.isEmpty && feed.days.isEmpty && history == nil {
                    Text("Nothing new.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 60)
                }
                ForEach(feed.invitations, id: \.id) { item in
                    invitation(item, swatch: swatch).padding(.top, item.id == feed.invitations.first?.id ? 12 : 2)
                }
                ForEach(Array(feed.days.enumerated()), id: \.element.id) { n, day in
                    // 15 under the divider (the first) or 16 under the event above, then 13 to the first event's text.
                    Text(dayText(day)).headingStyle(swatch)
                        .padding(.leading, A.margin)
                        .padding(.top, n == 0 ? 15 : 3)
                        .padding(.bottom, 10)
                    ForEach(Array(day.events.enumerated()), id: \.element.id) { i, event in
                        eventView(event, joined: i < day.events.count - 1, swatch: swatch)
                    }
                }
            }
            .padding(.bottom, 20)
        }
    }

    /// A history line's menu: Restore This Version, and in a list's, Restore List to Here.
    /// Nothing on the newest entry (how things are now), or anywhere in the activity.
    @ViewBuilder func historyMenu(_ line: ActivityFeed.Line?) -> some View {
        if let history, let id = line?.historyID, let i = history.entries.firstIndex(where: { $0.id == id }), i > 0 {
            let entry = history.entries[i]
            if entry.restorable {
                Button("Restore This Version", icon: "arrow.uturn.backward") { history.restore(entry) }
            }
            if history.isList {
                Button("Restore List to Here", icon: "clock.arrow.circlepath") { history.restoreList(entry) }
            }
        }
    }

    /// The title bar: "Activity" centred, plain "Done" at the right, a 1 divider at 60.
    /// Mark All as Read and Notification Settings: a long press on the title (and closing marks all read anyway).
    func titleBar(swatch: Swatch) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Activity").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                    .contextMenu {
                        Button("Mark All as Read", icon: "checkmark.circle") { markAllRead() }
                        Button("Notification Settings", icon: "bell") { openSettings() }
                    }
                    .accessibilityHint("Touch and hold for Mark All as Read and Notification Settings")
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .font(.system(size: 17, weight: .medium)).foregroundStyle(swatch.link)
                        .buttonStyle(.plain)
                        .padding(.trailing, A.doneRight)
                }
            }
            .padding(.top, 25)
            .frame(height: A.headHeight - 1, alignment: .top)
            Rectangle().fill(C.line).frame(height: 1)
        }
        .background(C.ground)
    }

    // MARK: An event

    /// From the avatar's top: the sentence, what it's about, then 16 to the next one's text.
    /// The timeline runs from 8 under the avatar to 5 above the next one of the day.
    func eventView(_ e: ActivityFeed.Event, joined: Bool, swatch: Swatch) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open(task: e.taskID, list: e.listID) } label: { header(e, swatch: swatch) }
                .buttonStyle(.plain)
            switch e.kind {
            case .commented, .mentioned: comment(e, swatch: swatch)
            case .created, .completed, .assigned, .deleted, .changed: cards(e, swatch: swatch)
            case .joined, .invited: EmptyView()
            }
        }
        .padding(.bottom, A.eventGap - 3)
        .background(alignment: .topLeading) {
            if joined {
                Rectangle().fill(C.line).frame(width: 1)
                    .padding(.top, A.avatar + 8).padding(.bottom, 5)
                    .padding(.leading, A.margin + A.avatar / 2 - 0.5)
            }
        }
    }

    /// The avatar at the day name's x, "Name verb place" at 56 on one line (14), the unread dot 7 left of the time (13).
    func header(_ e: ActivityFeed.Event, swatch: Swatch) -> some View {
        HStack(alignment: .top, spacing: 0) {
            AvatarView(userID: e.actorID, size: A.avatar)
            sentence(actor: e.actorID, via: e.via, verb: e.verb, place: [.commented, .mentioned].contains(e.kind) ? "" : e.place, swatch: swatch)
                .padding(.leading, A.textX - A.margin - A.avatar)
                .padding(.top, 3)
            Spacer(minLength: 8)
            // The name's size; no unread dot (the bell's badge says what's new).
            Text(timeText(e.time)).font(.system(size: 14)).foregroundStyle(.secondary).monospacedDigit()
                .padding(.top, 3)
        }
        .padding(.horizontal, A.margin)
        .frame(height: A.avatar, alignment: .top)
        .contentShape(Rectangle())
    }

    /// A card per to-do (44 high, 2 apart, the first 26 under the sentence's text), then "Show N more".
    func cards(_ e: ActivityFeed.Event, swatch: Swatch) -> some View {
        let open = session.activityExpanded.contains(e.id)
        return VStack(alignment: .leading, spacing: A.cardGap) {
            ForEach(open ? e.allLines : e.lines) { line in
                Button { self.open(task: line.taskID, list: e.listID) } label: { card(line, swatch: swatch) }
                    .buttonStyle(.plain)
                    .contextMenu { historyMenu(line) }
            }
            if e.more > 0 {
                Button {
                    if open { session.activityExpanded.remove(e.id) } else { session.activityExpanded.insert(e.id) }
                } label: {
                    note(open ? String(localized: "Show less") : String(localized: "Show \(e.more) more"), lead: open ? "chevron.up" : "chevron.down", trailing: nil)
                }
                .buttonStyle(.plain)
                .padding(.leading, A.cardPadding)
                .padding(.top, 6 - A.cardGap)
            }
        }
        .padding(.leading, A.textX)
        .padding(.trailing, A.margin)
        .padding(.top, 5)
    }

    /// A to-do: its 18 box at 11, the title 15 medium at 37 on one line. Done: the card at 60%, the box checked, the title struck through.
    /// In a history, what changed follows the title in grey ("starred"), and a list's own line has no box.
    func card(_ line: ActivityFeed.Line, swatch: Swatch) -> some View {
        HStack(spacing: 8) {
            if line.taskID != nil || line.historyID == nil { box(line.done, swatch: swatch) }
            Text(line.text)
                .font(.system(size: A.titleSize, weight: .regular))
                .foregroundStyle(line.done ? .secondary : .primary)
                .strikethrough(line.done, color: .secondary)
                .lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
            if let detail = line.detail, !detail.isEmpty {
                Text(detail).font(.system(size: A.titleSize - 1)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, A.cardPadding)
        .frame(height: A.cardHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card).opacity(line.done ? 0.6 : 1))
        .contentShape(Rectangle())
    }

    /// Checked: the theme's box, as in the list. Empty: a system fill, no outline.
    @ViewBuilder func box(_ checked: Bool, swatch: Swatch) -> some View {
        if checked {
            ThemeCheckbox(checked: true, swatch: swatch, side: A.box)
        } else {
            RoundedRectangle(cornerRadius: A.box * 7 / 24, style: .continuous).fill(C.emptyBox)
                .frame(width: A.box, height: A.box)
        }
    }

    /// A comment: its to-do (box, title 14 on up to two lines of 18), the comment in a bubble 10 under it
    /// (15 medium, three lines at most), an elbow from the box into the bubble, then "N comments ›" 7.5 under.
    func comment(_ e: ActivityFeed.Event, swatch: Swatch) -> some View {
        let line = e.lines.first
        return VStack(alignment: .leading, spacing: 0) {
            Button { open(task: e.taskID, list: e.listID) } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: A.referenceX - A.textX - A.box - 1) {
                        box(line?.done ?? false, swatch: swatch)
                            .padding(.leading, 1).padding(.top, 1)
                            .anchorPreference(key: ElbowEnds.self, value: .bounds) { ["box": $0] }
                        Text(e.place).font(.system(size: 14)).foregroundStyle(.primary)
                            .lineSpacing(18 - 16.7).lineLimit(2).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(line?.text ?? "")
                        .font(.system(size: A.titleSize, weight: .regular)).foregroundStyle(.primary)
                        .lineSpacing(A.bubbleLine - 17.9).lineLimit(3).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(A.bubblePadding)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card))
                        .anchorPreference(key: ElbowEnds.self, value: .bounds) { ["bubble": $0] }
                        .padding(.leading, A.referenceX - A.textX)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { historyMenu(line) }
            .backgroundPreferenceValue(ElbowEnds.self) { ends in
                GeometryReader { g in
                    if let box = ends["box"].map({ g[$0] }), let bubble = ends["bubble"].map({ g[$0] }) {
                        Elbow(from: CGPoint(x: box.midX, y: box.maxY + 6),
                              to: CGPoint(x: bubble.minX - 4.5, y: bubble.minY + A.bubblePadding + A.bubbleLine / 2))
                            .stroke(C.line, lineWidth: 1)
                    }
                }
            }
            if e.comments > 0 {
                Button { open(task: e.taskID, list: e.listID) } label: {
                    note(e.comments == 1 ? String(localized: "1 comment") : String(localized: "\(e.comments) comments"))
                }
                .buttonStyle(.plain)
                .padding(.leading, A.referenceX - A.textX + A.bubblePadding)
                .padding(.top, 6)
            }
        }
        .padding(.leading, A.textX)
        .padding(.trailing, A.margin)
        .padding(.top, 5)
    }

    /// "Show 5 more" or "2 comments ›": a 16 symbol, the text 15 medium 6 after it, in the accent.
    func link(_ symbol: String, _ text: String, trailing: String?, swatch: Swatch) -> some View {
        HStack(spacing: 6) {
            WxImage(symbol, size: .iconMeta)
            Text(text).font(.system(size: 15, weight: .medium))
            if let trailing { WxImage(trailing, size: .iconMeta) }
        }
        .foregroundStyle(swatch.link)
        .contentShape(Rectangle())
    }

    /// "2 comments ›" and "Show 5 more": footnotes, 13 regular (a step under the cards' 15), small symbols 4 apart;
    /// both secondary, so they read as one kind of thing.
    func note(_ text: String, lead: String = "bubble.left", trailing: String? = "chevron.right") -> some View {
        HStack(spacing: 4) {
            WxImage(lead, size: .iconMeta)
            Text(text).font(.system(size: 13))
            if let trailing { WxImage(trailing, size: .iconMeta) }
        }
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
    }

    /// Pinned: a card like a to-do's, the avatar at the day name's x, Join on the right.
    func invitation(_ item: Store.ActivityItem, swatch: Swatch) -> some View {
        HStack(spacing: 0) {
            AvatarView(userID: item.actorID, size: A.avatar)
            sentence(actor: item.actorID, verb: String(localized: "invited you to"), place: item.listTitle ?? item.text, swatch: swatch)
                .padding(.leading, A.textX - A.margin - A.avatar)
            Spacer(minLength: 8)
            Button("Join") { join(item) }
                .buttonStyle(.borderedProminent)
                .tint(swatch.link)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
        .padding(.leading, A.margin - 8)
        .padding(.trailing, 8)
        .frame(height: A.cardHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card))
        // Press and hold: Report or Block… whoever sent it.
        .contextMenu {
            if let prompt = invitationPrompt(item) {
                Button(prompt.menuTitle, icon: "exclamationmark.bubble") { session.report(prompt, from: .activity) }
            }
        }
        .padding(.horizontal, 8)
    }

    func invitationPrompt(_ item: Store.ActivityItem) -> ReportPrompt? {
        guard let id = item.membershipID else { return nil }
        if let m = ((try? session.store.myMemberships()) ?? []).first(where: { $0.id == id }) { return session.invitationPrompt(listMembership: m) }
        if let m = ((try? session.store.myFolderMemberships()) ?? []).first(where: { $0.id == id }) { return session.invitationPrompt(folderMembership: m) }
        return nil
    }

    /// "Name verb place" on one line (14), with the full name: a long place truncates, the time stays.
    func sentence(actor: String?, via: String? = nil, verb: String, place: String, swatch: Swatch) -> some View {
        // An agent's name, then whose it is in grey ("Claude" Ann).
        let who = actor.map(session.member) ?? MemberName(name: session.userName(actor), isAgent: false, ownerName: nil)
        let owner = who.owner.map { Text(" " + $0).foregroundStyle(.secondary) } ?? Text("")
        let name = Text("\(Text(who.name).fontWeight(.semibold).foregroundStyle(.primary))\(owner)\(Text(via.map { " via " + $0 } ?? "").fontWeight(.semibold).foregroundStyle(.primary))")
        let verbText = Text(" \(verb)").foregroundStyle(.secondary)
        let placeText = Text(place.isEmpty ? "" : " \(place)").foregroundStyle(.primary)
        return Text("\(name)\(verbText)\(placeText)")
            .font(.system(size: 14))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    func timeText(_ time: ActivityFeed.Time) -> String {
        switch time {
        case .relative(let text): text
        }
    }

    func dayText(_ day: ActivityFeed.Day) -> String {
        switch day.label {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .date: day.start.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
    }

    func markAllRead() {
        let now = ISO8601DateFormatter().string(from: Date())
        session.perform { try await $0.setSetting("activity_read_at", now) }
    }

    func openSettings() {
        dismiss()
        // One sheet at a time: Settings once this one has gone.
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            session.showSettings = true
        }
    }

    /// What Accept on the invitation does: a list opens, a shared folder's lists arrive in the sidebar.
    func join(_ item: Store.ActivityItem) {
        guard let id = item.membershipID else { return }
        if let list = item.listID {
            session.perform { try await $0.acceptInvite(membershipID: id) }
            dismiss()
            session.path = [.list(list)]
        } else {
            session.perform { try await $0.acceptFolderInvite(membershipID: id) }
        }
    }

    func open(task: String?, list: String?) {
        dismiss()
        if let task, let t = session.task(task) { session.path = [.list(t.listID), .task(task)] } else if let list, session.list(list) != nil { session.path = [.list(list)] }
    }
}

/// Where a comment's elbow starts (its to-do's box) and ends (the bubble).
struct ElbowEnds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Down from under the box, round (radius 8) into the bubble's first line.
nonisolated struct Elbow: Shape {
    let from: CGPoint, to: CGPoint
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r: CGFloat = 8
        p.move(to: from)
        p.addLine(to: CGPoint(x: from.x, y: to.y - r))
        p.addQuadCurve(to: CGPoint(x: from.x + r, y: to.y), control: CGPoint(x: from.x, y: to.y))
        p.addLine(to: to)
        return p
    }
}

// MARK: - Files: attach from Photos, the camera or Files; open with Quick Look

struct AttachButtons: View {
    @CurrentSession var session
    let taskID: String
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var camera = false

    var body: some View {
        HStack {
            PhotosPicker(selection: $photos, maxSelectionCount: PickedMedia.most, selectionBehavior: .ordered,
                         matching: PickedMedia.kinds) { Label("Photo", icon: "photo") }
            Spacer()
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label("Camera", icon: "camera") }
                Spacer()
            }
            Button { importing = true } label: { Label("File", icon: "doc") }
        }
        .buttonStyle(.borderless)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            Task {
                await Self.attach(session, taskID: taskID, picked: items)
                photos = []
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                Self.attach(session, taskID: taskID, copying: url, type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
            }
        }
        .sheet(isPresented: $camera) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.85) { attach(data: data, name: "Photo.jpg", type: "image/jpeg") }
            }
            .ignoresSafeArea()
        }
    }

    func attach(data: Data, name: String, type: String) { Self.attach(session, taskID: taskID, data: data, name: name, type: type) }

    /// Photos and videos picked together, attached one after another in the order they were picked.
    static func attach(_ session: Session, taskID: String, picked items: [PhotosPickerItem]) async {
        for item in items { await attach(session, taskID: taskID, picked: item) }
    }

    /// A photo or video from the photo library, as the file it is (a video isn't read into memory).
    static func attach(_ session: Session, taskID: String, picked item: PhotosPickerItem) async {
        guard let picked = try? await item.loadTransferable(type: PickedMedia.self) else { return }
        let id = taskID, path = picked.url.path
        session.perform { _ = try await $0.attachFile(to: id, path: path, contentType: picked.type) } then: {
            try? FileManager.default.removeItem(at: picked.url.deletingLastPathComponent())
        }
    }

    /// Copies the bytes into the app's own folder (the upload reads them at sync time).
    static func attach(_ session: Session, taskID: String, data: Data, name: String, type: String) {
        guard let url = keep(data, name: name) else { return }
        let id = taskID, path = url.path
        // WxCore keeps its own copy until it's sent: this one, in a folder of its own, can go.
        session.perform { _ = try await $0.attachFile(to: id, path: path, contentType: type) } then: { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    /// The bytes as a file in a folder of its own, so it keeps its name ("Pasted Image.png", not "<id>-Pasted Image.png").
    static func keep(_ data: Data, name: String) -> URL? {
        let url = uploadFolder().appendingPathComponent(name)
        return (try? data.write(to: url)) != nil ? url : nil
    }

    /// A new folder under Uploads for one file: the file's name is what the file is called
    /// (FileRecord takes the name from the path).
    nonisolated static func uploadFolder() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uploads").appendingPathComponent(UUIDv7.generate())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Copies a chosen file into the app's own folder on disk (never into
    /// memory: a file can be up to 1 GB).
    static func attach(_ session: Session, taskID: String, copying source: URL, type: String) {
        let url = uploadFolder().appendingPathComponent(source.lastPathComponent)
        guard (try? FileManager.default.copyItem(at: source, to: url)) != nil else { return }
        let id = taskID, path = url.path
        // WxCore keeps its own copy until it's sent: this one, in a folder of its own, can go.
        session.perform { _ = try await $0.attachFile(to: id, path: path, contentType: type) } then: { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }
}

/// What the photo library gives: a video or a photo, copied into a folder of its own under Uploads,
/// named for what it is and when ("Video Dec 4 at 5.30 PM.mov") with its MIME type.
nonisolated struct PickedMedia: Transferable {
    /// What the pickers offer: photos and videos (Live Photos come as their photo).
    static let kinds: PHPickerFilter = .any(of: [.images, .videos])
    /// How many can be picked at once (a to-do holds up to 200 files: docs/limits.md).
    static let most = 50

    let url: URL
    let type: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try kept($0.file, video: true) }
        FileRepresentation(importedContentType: .image) { try kept($0.file, video: false) }
    }

    /// The name and MIME type for a picked file: "Video" or "Photo" and when, with the file's own
    /// extension (mov or jpg for a file without one).
    static func named(_ file: URL, video: Bool) -> (name: String, type: String) {
        let ext = file.pathExtension.isEmpty ? (video ? "mov" : "jpg") : file.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)?.preferredMIMEType ?? (video ? "video/quicktime" : "image/jpeg")
        return (AddedFile.name(video ? "Video" : "Photo", ext: ext), type)
    }

    /// The picker's file is gone once this returns: a copy is kept.
    static func kept(_ file: URL, video: Bool) throws -> PickedMedia {
        let (name, type) = named(file, video: video)
        let url = AttachButtons.uploadFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: file, to: url)
        return PickedMedia(url: url, type: type)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

// MARK: - Folders

struct FolderActions: View {
    @CurrentSession var session
    /// At the bottom of an iPad's lists: + Add List, which makes one at a tap (the rest on a press and hold).
    var footer = false
    @State private var joining = false
    @State private var link = ""
    @State private var naming: String?
    @State private var name = ""

    var body: some View {
        SwiftUI.Group {
            if footer {
                Menu { choices } label: {
                    Label("Add List", icon: "plus").labelStyle(PaneRowLabel())
                        .frame(minHeight: 44).contentShape(Rectangle())
                } primaryAction: { naming = "list" }
            } else {
                Menu { choices } label: { Image(icon: "plus") }
            }
        }
            .alert("Join with Invite Link", isPresented: $joining) {
                TextField("https://…/join/…", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Join") { let text = link; link = ""; session.join(inviteLink: text) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Paste the link someone sent you.") }
            .alert(naming == "list" ? "New List" : naming == "shared" ? "New Shared Folder" : "New Folder", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $name)
                Button("Create") {
                    let (kind, title) = (naming, name)
                    name = ""
                    session.perform { engine in
                        switch kind {
                        case "folder": _ = try await engine.createPrivateFolder(title: title)
                        case "shared": _ = try await engine.createSharedFolder(title: title)
                        default: _ = try await engine.createList(title: title)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    @ViewBuilder private var choices: some View {
        Button("New List") { naming = "list" }
        Button("New Folder") { naming = "folder" }
        Button("New Shared Folder") { naming = "shared" }
        Divider()
        Button("Sort Lists A–Z") { session.perform { try await $0.sortSidebarAlphabetically() } }
        Button("Join with Invite Link…") { joining = true }
    }
}
