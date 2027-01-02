import SwiftUI
import WxCore

/// An iPhone's open list, and what a pull down shows behind it: Search, and the other lists at hand as cards beside
/// it (ListDeck says where everything is). The list is the same view all along, moved and made smaller; the rest is
/// made when a pull starts, and gone when the list is back.
struct DeckView: View {
    @CurrentSession var session
    @Environment(\.hasStrip) private var hasStrip
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = session.version
        let deck = session.deck
        if let place = deck.place {
            // What's in it never makes it bigger: Search and the cards run off the bottom.
            Color.clear.overlay(alignment: .topLeading) { ZStack(alignment: .topLeading) {
                if deck.built {
                    session.swatch.bgSunken.ignoresSafeArea()
                    DeckSearch()
                }
                if deck.built { DeckNext() }
                let places = cards(place)
                ForEach(places, id: \.place) { card in
                    DeckCard(place: card.place, closes: places.count > 1 || card.closes)
                        .modifier(InDeck(offset: card.offset))
                        // One taken out fades; one that comes is off the screen.
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                if deck.built {
                    if let offset = allListsOffset(place), abs(offset) <= Double(deck.reach) {
                        AllLists().modifier(InDeck(offset: offset))
                    }
                    DeckDots()
                }
            } }
            // Search's keyboard goes over the cards.
            .ignoresSafeArea(deck.stage == .list ? [] : .keyboard, edges: .bottom)
            .background { DeckRoom() }
            .background { DeckPagerPlace(pager: deck.pager).frame(width: 1, height: 1) }
            .gesture(DeckPan(session: session))
            // A list that goes while the overview is open.
            .onChange(of: session.atHand?.open) { session.deckChanged() }
            .navigationBarBackButtonHidden(true)
            .navigationBarTitleDisplayMode(.inline)
            // The open list's, in a folding iPhone's strip. (Here, not in the list: the cards beside it are lists too.)
            .stripBar(hasStrip, empty: deck.stage != .list, back: ("Back", { dismiss() })) {
                ListOptionsMenu(selection: place.selection, swatch: session.swatch, bare: true)
            }
        }
    }

    struct Card { let place: LastPlace; let offset: Double; let closes: Bool }

    /// The open list, and while the overview is there, the ones beside it.
    private func cards(_ place: LastPlace) -> [Card] {
        let deck = session.deck
        guard deck.built, let lists = session.atHand?.open, let here = lists.firstIndex(of: place) else {
            return [Card(place: place, offset: 0, closes: false)]
        }
        let middle = deck.onAll ? lists.count : here
        return lists.enumerated().filter { abs($0.offset - middle) <= deck.reach }
            .map { Card(place: $0.element, offset: Double($0.offset - middle), closes: lists.count > 1) }
    }

    private func allListsOffset(_ place: LastPlace) -> Double? {
        guard let lists = session.atHand?.open, let here = lists.firstIndex(of: place) else { return nil }
        return session.deck.onAll ? 0 : Double(lists.count - here)
    }
}

/// The ground of the card after the one a swipe goes to: its edge comes into view just before the cards rest, when
/// the card itself is made.
private struct DeckNext: View {
    @CurrentSession var session

    var body: some View {
        let deck = session.deck
        if let going = deck.going, let lists = session.atHand?.open, let here = deck.place.flatMap(lists.firstIndex) {
            let middle = deck.onAll ? lists.count : here, to = going.page(in: lists)
            let next = to + (to > middle ? 1 : -1)
            if (0...lists.count).contains(next), abs(next - middle) > deck.reach {
                ListBackground(ground: session.swatch.colors.bgBase)
                    .modifier(InDeck(offset: Double(next - middle)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Measures the screen for ListDeck.
private struct DeckRoom: View {
    @CurrentSession var session
    private nonisolated struct Room: Equatable { var size: CGSize; var insets: EdgeInsets }

    var body: some View {
        Color.clear
            .onGeometryChange(for: Room.self) { Room(size: $0.size, insets: $0.safeAreaInsets) } action: { room in
                let deck = session.deck, i = room.insets
                var layout = deck.layout
                layout.width = room.size.width + i.leading + i.trailing
                layout.height = room.size.height + i.top + i.bottom
                layout.safeTop = i.top
                if deck.layout != layout { deck.layout = layout }
                if deck.sides != i { deck.sides = i }
            }
            .ignoresSafeArea(.keyboard)
    }
}

/// Keeps the pager in the window, so it moves.
private struct DeckPagerPlace: UIViewRepresentable {
    let pager: DeckPager
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.alpha = 0
        view.addSubview(pager)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Puts a list where its card is: cut, scaled and moved, never drawn another way.
private struct InDeck: ViewModifier, Animatable {
    @CurrentSession var session
    /// How many cards to the right of the middle.
    var offset: Double
    var animatableData: Double {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        let deck = session.deck, sides = deck.sides
        let card = deck.layout.card(offset: offset, depth: deck.depth, shift: deck.shift)
        content
            // Moved, the list's own ground no longer reaches under the status bar and off the bottom.
            .background {
                session.swatch.bgBase
                    .padding(.top, -sides.top).padding(.horizontal, -max(sides.leading, sides.trailing)).padding(.bottom, -1000)
            }
            .clipShape(CardShape(cut: card.cut, radius: card.radius / card.scale, sides: sides))
            // From the screen's corner, and not the view's own, which starts under the status bar.
            .scaleEffect(card.scale, anchor: .topLeading)
            .offset(x: card.x + sides.leading * (card.scale - 1), y: card.y + sides.top * (card.scale - 1))
    }
}

/// A card: the screen without `cut` at its top, round there. It runs off the bottom.
private nonisolated struct CardShape: Shape {
    let cut: Double, radius: Double
    let sides: EdgeInsets
    func path(in rect: CGRect) -> Path {
        let whole = CGRect(x: rect.minX - sides.leading, y: rect.minY - sides.top + cut,
                           width: rect.width + sides.leading + sides.trailing, height: rect.height + sides.top + 1000)
        return UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous).path(in: whole)
    }
}

/// A list in the deck. As a card it takes no taps of its own: one opens it, and its × takes it out.
struct DeckCard: View {
    @CurrentSession var session
    /// What a list's name leaves free at its row's end for the ×: a long one wraps before it, as a card and full
    /// screen, so it never wraps anew on the way.
    static let closeRoom: CGFloat = 42
    let place: LastPlace
    /// There are others: it has an ×.
    let closes: Bool

    var body: some View {
        let deck = session.deck
        let isCard = deck.stage != .list
        TasksView(selection: place.selection)
            .environment(\.inDeck, true)
            // The cards slide and fade; what's in one doesn't. (Made in an animation, as a list switched on in All
            // lists is, its Back took no taps later.)
            .transaction { if deck.built { $0.animation = nil } }
            .allowsHitTesting(!isCard)
            // One group, hidden and shown whole: without it, a list shown again can be over its own bar for VoiceOver,
            // which then doesn't find the bar's buttons.
            .accessibilityElement(children: .contain)
            // Those beside the open one are off the screen until they go.
            .accessibilityHidden(isCard || place != deck.place)
            .overlay {
                if deck.built {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { open() }
                        .accessibilityElement()
                        .accessibilityLabel(session.name(of: place))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { open() }
                        .accessibilityAction(.escape) { session.pullDeck(to: deck.stage.back) }
                        .accessibilityIdentifier("deck-card")
                        .overlay(alignment: .topTrailing) { if closes { close } }
                        .allowsHitTesting(isCard)
                        .accessibilityHidden(!isCard)
                }
            }
    }

    private func open() {
        session.finishMove()
        // One beside it slides to the middle as it grows.
        if place != session.deck.place || session.deck.onAll, let page = session.atHand?.open.firstIndex(of: place) {
            session.moveDeck(to: page)
        }
        session.pullDeck(to: .list)
    }

    private var close: some View {
        Button { session.changeAtHand { $0.close(place) } } label: {
            // The filters' ×. In light its fill is the ground around the card: fillArea is made for white, and vanishes here.
            RoundPill(symbol: "xmark", ink: session.swatch.fgPrimary, fill: session.swatch.dark ? session.swatch.fillArea : session.swatch.bgSunken)
                // 44 to tap, as a card's is smaller than the screen's.
                .frame(width: 54, height: 54)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("Take \(session.name(of: place)) out")
        .accessibilityIdentifier("deck-close")
        // As far from the card's top as from its side, where the rows end: 16, of which the room to tap takes 12.
        .padding(.top, 4 - ListDeck.overTitle)
        .padding(.trailing, 4)
        .modifier(ShownInOverview())
    }
}

extension EnvironmentValues {
    /// The list is an iPhone's (DeckView): pulled down it shows Search and the other lists, and doesn't refresh.
    @Entry var inDeck = false
}

/// There as the list shrinks into its card.
private struct ShownInOverview: ViewModifier {
    @CurrentSession var session
    func body(content: Content) -> some View { content.opacity(min(1, max(0, session.deck.depth * 2 - 1))) }
}

/// What a list has only while it's the screen (its people, its bar): gone as it shrinks.
struct HiddenInOverview: ViewModifier {
    @CurrentSession var session
    @Environment(\.inDeck) private var inDeck
    func body(content: Content) -> some View { content.opacity(inDeck ? max(0, 1 - session.deck.depth * 2) : 1) }
}

/// The list's name in a bar once its big one has scrolled away. It can be pulled down as the list's top can.
struct DeckBarTitle: ViewModifier {
    @CurrentSession var session
    @Environment(\.inDeck) private var inDeck
    let title: String
    @State private var shown = false
    static let height: CGFloat = 44

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { shown = $1 }
            .overlay(alignment: .top) {
                if inDeck {
                    Text(title).font(.headline).lineLimit(1)
                        .foregroundStyle(session.swatch.title)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, minHeight: Self.height)
                        .background(session.swatch.bgBase.ignoresSafeArea(edges: .top))
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("bar-title")
                        .accessibilityAction(named: "Search and switch lists") { session.pullDeck(to: .overview) }
                        .opacity(shown ? 1 : 0)
                        .animation(.easeInOut(duration: 0.15), value: shown)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                }
            }
    }
}

/// A list's pull to refresh, where pulling it down does nothing else.
struct RefreshedByPulling: ViewModifier {
    @CurrentSession var session
    @Environment(\.inDeck) private var inDeck
    func body(content: Content) -> some View {
        if inDeck { content } else { content.refreshable { await session.syncNow() } }
    }
}

/// VoiceOver's way to the overview, on the list's name.
struct DeckAction: ViewModifier {
    @CurrentSession var session
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.accessibilityAction(named: "Search and switch lists") { session.pullDeck(to: .overview) } } else { content }
    }
}

// MARK: - Search

/// The Search card: the command bar's line and four buttons, and pulled further, its results down to the cards.
private struct DeckSearch: View {
    @CurrentSession var session
    @FocusState private var focused: Bool
    @State private var keyboard: CGFloat = 0
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        let _ = session.version
        @Bindable var deck = session.deck
        let swatch = session.swatch
        let recent = deck.showsResults ? session.recentLists : []
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    CommandField(command: $deck.query, focused: $focused, recent: recent, run: run)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                        .onTapGesture { focused = true }
                    if deck.stage == .search {
                        Button(deck.query.drill == nil ? "Cancel" : "Back") {
                            if deck.query.drill != nil { deck.query.open(drill: nil) } else { session.pullDeck(to: .overview) }
                        }
                        .foregroundStyle(swatch.buttons)
                        .padding(.leading, 8)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("deck-cancel")
                    }
                }
                .padding(.horizontal, 16)
                Divider()
                if deck.query == CommandQuery() { buttons(swatch) }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                // The overview's: full search is wider, where large text may take fewer lines.
                if deck.query == CommandQuery(), deck.depth <= 1, deck.layout.searchHeight != height { deck.layout.searchHeight = height }
            }
            if deck.showsResults {
                CommandResults(sections: deck.query.sections(session, recent: recent), ground: swatch.bgRaised, run: run)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    // Its headings and icons under the magnifying glass.
                    .contentMargins(.horizontal, 8, for: .scrollContent)
                    .contentMargins(.bottom, keyboardOver, for: .scrollContent)
                    .contentMargins(.bottom, keyboardOver, for: .scrollIndicators)
                    .environment(\.defaultMinListRowHeight, 48)
            }
            Spacer(minLength: 0)
        }
        .modifier(SearchPlace())
        // Full search has the cursor in its field, and a tap in the field opens full search.
        .onChange(of: deck.stage, initial: true) { _, stage in focused = stage == .search }
        .onChange(of: focused) { _, now in if now, deck.stage == .overview { session.pullDeck(to: .search) } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            keyboard = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY ?? 0
        }
        .accessibilityAction(.escape) { session.pullDeck(to: deck.stage.back) }
        // The home screen's.
        .alert("New List", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") {
                session.newListFromDeck(named: name)
                name = ""
            }
            Button("Cancel", role: .cancel) { name = "" }
        }
    }

    /// How much of the card is under the keyboard.
    private var keyboardOver: CGFloat {
        let bottom = session.deck.layout.searchedTop - ListDeck.gap
        return keyboard > 0 && keyboard < bottom ? bottom - keyboard : 0
    }

    private func run(_ result: CommandSearch.Result) {
        session.finishMove()
        if session.deck.query.drills(result) { return }
        let before = session.path
        session.open(result)
        // Anything but a place to go to: back to the list, where it shows.
        if session.path == before { session.pullDeck(to: .list) }
    }

    private func buttons(_ swatch: Swatch) -> some View {
        HStack(alignment: .top, spacing: 0) {
            button("New to-do", "plus", swatch) { session.newToDoFromDeck() }
            button("New page", "doc.text", swatch) { session.newPageFromDeck() }
            button("New list", "list.bullet", swatch) { naming = true }
            button(swatch.dark ? "Light" : "Dark", "circle.lefthalf.filled", swatch) {
                session.runCommand(swatch.dark ? "appearance:light" : "appearance:dark")
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ swatch: Swatch, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                WxImage(symbol, size: .iconSmall)
                    .foregroundStyle(swatch.fgSecondary)
                    .frame(width: 44, height: 44)
                    .background(swatch.fillArea, in: Circle())
                Text(title).font(.footnote).foregroundStyle(swatch.fgPrimary)
                    .lineLimit(1)
                    // Four fit beside each other up to here; held, a button shows its words large, as in a tab bar.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityShowsLargeContentViewer { Label { Text(title) } icon: { Image(icon: symbol) } }
    }
}

/// The Search card's place, size and how far it's faded in.
private struct SearchPlace: ViewModifier {
    @CurrentSession var session
    func body(content: Content) -> some View {
        let deck = session.deck, layout = deck.layout, place = layout.search(depth: deck.depth)
        content
            // (Not under a folding iPhone's strip.)
            .frame(width: min(place.width, layout.width - place.x - max(place.x, deck.sides.trailing)), height: place.height, alignment: .top)
            .background(session.swatch.bgRaised)
            .clipShape(RoundedRectangle(cornerRadius: ListDeck.radius, style: .continuous))
            .scaleEffect(place.scale)
            .opacity(place.opacity)
            .offset(x: place.x - deck.sides.leading, y: layout.searchTop - deck.sides.top)
    }
}

// MARK: - All lists

/// Every list, after the last card: a tap on one puts it at hand or takes it out.
private struct AllLists: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        let deck = session.deck, swatch = session.swatch
        let atHand = Set(session.atHand?.open ?? [])
        List {
            Section {
                let smart = (try? session.store.visibleSmartLists()) ?? [], saved = (try? session.store.countedSearches()) ?? []
                if let inbox = session.inbox {
                    row(.list(inbox.id), symbol: "tray", title: "Inbox", count: session.openCount(inbox.id), atHand, first: true, last: smart.isEmpty && saved.isEmpty)
                }
                ForEach(Array(smart.enumerated()), id: \.element.0) { i, entry in
                    row(.smart(entry.0), symbol: entry.0.symbol, title: entry.0.title, count: entry.0 == .completed ? 0 : entry.1, atHand,
                        first: i == 0 && session.inbox == nil, last: i == smart.count - 1 && saved.isEmpty)
                }
                ForEach(Array(saved.enumerated()), id: \.element.search.id) { i, entry in
                    row(.saved(entry.search.id), symbol: "magnifyingglass", title: entry.search.name, count: entry.count, emoji: entry.search.emoji, atHand,
                        first: i == 0 && smart.isEmpty && session.inbox == nil, last: i == saved.count - 1)
                }
            } header: {
                ScreenTitle(text: String(localized: "All lists"), color: swatch.title)
                    .textCase(nil)
                    .padding(.bottom, ListEdges.underTitle + PhoneRow.gap)
                    .listRowInsets(EdgeInsets(top: 0, leading: ListEdges.title - ListEdges.row, bottom: 0, trailing: 0))
            }
            Section {
                let rows = HomeView.sidebarRows(HomeView.topLevelItems(session), open: session.openFolders)
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, item in
                    let (first, last) = (i == 0, i == rows.count - 1)
                    switch item {
                    case .item(.list(let l, _)): list(l, atHand, first: first, last: last)
                    case .child(let l, _, _): list(l, atHand, inFolder: true, first: first, last: last)
                    case .item(.privateFolder(let f, let lists)): folder(item.id, f.title, lists.count, first: first, last: last)
                    case .item(.sharedFolder(let f, _, let lists)): folder(item.id, f.title, lists.count, first: first, last: last)
                    }
                }
            } header: {
                Heading("Lists").padding(.bottom, 2.5).padding(.top, -9.5).listRowInsets(.leading, Heading.leading - ListEdges.row)
            }
        }
        .modifier(HomeListStyle(pane: false))
        .scrollContentBackground(.hidden)
        // Its rows scroll up to the card's top, which is over where a list's start.
        .contentMargins(.top, ListDeck.overTitle, for: .scrollContent)
        .padding(.top, -ListDeck.overTitle)
        .contentMargins(.horizontal, ListEdges.row, for: .scrollContent)
        // Its bottom is off the screen, and the dots are over it.
        .contentMargins(.bottom, 190, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 52)
        .background(ListBackground(ground: swatch.colors.bgBase))
        .modifier(TakesTapsInMiddle())
        .accessibilityAction(.escape) { session.pullDeck(to: .list) }
    }

    private func folder(_ id: String, _ title: String, _ count: Int, first: Bool, last: Bool) -> some View {
        FolderRow(title: title, count: count, open: session.openFolders.contains(id), toggle: {
            withAnimation(DeckModel.spring) { session.openFolders.formSymmetricDifference([id]) }
        })
        .modifier(HomeRowBack(pane: false, open: false, lifts: false, first: first, last: last))
    }

    private func list(_ l: ListRecord, _ atHand: Set<LastPlace>, inFolder: Bool = false, first: Bool, last: Bool) -> some View {
        row(.list(l.id), symbol: l.symbol, title: l.sidebarName, count: session.openCount(l.id), emoji: l.emoji, atHand, inFolder: inFolder, first: first, last: last)
    }

    private func row(_ place: LastPlace, symbol: String, title: String, count: Int, emoji: String? = nil, _ atHand: Set<LastPlace>,
                     inFolder: Bool = false, first: Bool, last: Bool) -> some View {
        Toggle(isOn: Binding(get: { atHand.contains(place) }, set: { _ in session.changeAtHand { $0.toggle(place) } })) {
            Row(symbol: symbol, title: title, count: count, emoji: emoji, dimmed: !atHand.contains(place))
        }
        .toggleStyle(CheckedRow(indent: inFolder ? FolderRow.childIndent : 0))
        .modifier(HomeRowBack(pane: false, open: false, lifts: false, first: first, last: last))
    }
}

/// All lists takes taps as the card in the middle, from when a swipe to it is let go. (A modifier of its own: letting
/// go doesn't draw its rows again.)
private struct TakesTapsInMiddle: ViewModifier {
    @CurrentSession var session

    func body(content: Content) -> some View {
        let deck = session.deck
        let middle = deck.stage == .overview && (deck.going.map { $0.place == nil } ?? deck.onAll)
        content
            .allowsHitTesting(middle)
            .overlay {
                // At a side, a tap brings it to the middle.
                if !middle {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture {
                            session.finishMove()
                            if !deck.onAll { session.moveDeck(to: openListsMost) }
                            session.pullDeck(to: .overview)
                        }
                        .allowsHitTesting(deck.stage != .list)
                }
            }
            .accessibilityHidden(!middle)
    }
}

/// A row that's on or off: a filled circle with a check at its end, or an empty one. All of it is the toggle.
private struct CheckedRow: ToggleStyle {
    @CurrentSession var session
    let indent: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label
                // One circle, filled or not.
                let on = configuration.isOn, swatch = session.swatch
                Circle().fill(swatch.solidBase.opacity(on ? 1 : 0))
                    .overlay { Circle().strokeBorder(on ? swatch.solidBase : swatch.fgTertiary, lineWidth: 1.5) }
                    .overlay { WxImage("checkmark", size: .iconMeta).foregroundStyle(swatch.onSolid).opacity(on ? 1 : 0) }
                    .frame(width: 22, height: 22)
                    .padding(.horizontal, -1)
                    .padding(.vertical, -5)
                    .accessibilityHidden(true)
            }
            .padding(.leading, indent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The system's page control for the lists at hand, and a ring for All lists, on the app's glass at the bottom.
private struct DeckDots: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        let deck = session.deck, swatch = session.swatch
        let lists = session.atHand?.open ?? []
        // A swipe that was let go shows where it's going.
        let onAll = deck.going.map { $0.place == nil } ?? deck.onAll
        let here = (deck.going?.place ?? deck.place).flatMap(lists.firstIndex) ?? 0
        HStack(spacing: 0) {
            PageDots(names: lists.map(session.name(of:)), page: here, current: UIColor(onAll ? swatch.fgTertiary : swatch.fgPrimary),
                     others: UIColor(swatch.fgTertiary)) { session.moveDeck(to: $0) }
                .fixedSize()
            // Its own button: past ten pages the control shows only some, and a last one among them would go.
            Button { session.moveDeck(to: lists.count) } label: {
                // As big as a dot, and as far from the last one as they are from each other.
                Circle().strokeBorder(onAll ? swatch.fgPrimary : swatch.fgTertiary, lineWidth: 1.75)
                    .frame(width: 7.67, height: 7.67)
                    .frame(height: 48)
                    .padding(.leading, 9.25)
                    .padding(.trailing, 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -28)
            .accessibilityLabel("All lists")
            .accessibilityAddTraits(onAll ? .isSelected : [])
            .accessibilityIdentifier("deck-all")
        }
        // 48 to tap and slide on, where the glass is 30. 12 from its ends to the first dot (the control has some room itself) and the ring.
        .padding(.leading, PageDots.end)
        .padding(.trailing, 12)
        .background { Color.clear.frame(height: 30).navGlass(Capsule(), swatch: swatch) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, D.navBottom(homeIndicator: HomeIndicator.height))
        .modifier(DotsShown())
        .allowsHitTesting(deck.stage == .overview)
        .accessibilityHidden(deck.stage != .overview)
    }
}

/// UIPageControl: a dot for each name. Holding and sliding goes through them; a tap goes to the one tapped, where the
/// control's own goes only one on. Past ten it shows ten, the ends smaller, and a tap is its own.
private struct PageDots: UIViewRepresentable {
    let names: [String]
    let page: Int
    let current: UIColor, others: UIColor
    let go: (Int) -> Void

    static let end: CGFloat = 10
    static let most = 10

    func makeCoordinator() -> Coordinator { Coordinator() }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView dots: UIPageControl, context: Context) -> CGSize? {
        CGSize(width: dots.size(forNumberOfPages: min(Self.most, names.count)).width, height: 48)
    }

    func makeUIView(context: Context) -> UIPageControl {
        let dots = UIPageControl()
        dots.backgroundStyle = .minimal
        dots.accessibilityIdentifier = "deck-dots"
        dots.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        dots.addGestureRecognizer(tap)
        return dots
    }

    func updateUIView(_ dots: UIPageControl, context: Context) {
        context.coordinator.go = go
        if dots.numberOfPages != names.count { dots.numberOfPages = names.count }
        if dots.currentPage != page { dots.currentPage = page }
        dots.currentPageIndicatorTintColor = current
        dots.pageIndicatorTintColor = others
        dots.accessibilityValue = names.indices.contains(page) ? names[page] : nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var go: (Int) -> Void = { _ in }
        @objc func changed(_ dots: UIPageControl) { go(dots.currentPage) }
        func gestureRecognizerShouldBegin(_ tap: UIGestureRecognizer) -> Bool { (tap.view as? UIPageControl)?.numberOfPages ?? 0 <= PageDots.most }
        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let dots = tap.view as? UIPageControl else { return }
            // They're evenly apart, the first and the last half a dot's room from the ends.
            let count = dots.numberOfPages, one = dots.size(forNumberOfPages: 1).width, wide = dots.size(forNumberOfPages: count).width
            guard count > 1 else { return go(0) }
            let x = tap.location(in: dots).x - (dots.bounds.width - wide) / 2 - one / 2
            go(min(count - 1, max(0, Int((x / ((wide - one) / CGFloat(count - 1))).rounded()))))
        }
    }
}

private struct DotsShown: ViewModifier {
    @CurrentSession var session
    func body(content: Content) -> some View { content.opacity(ListDeck.dots(depth: session.deck.depth)) }
}

// MARK: - The finger

/// One finger on the deck: down from the list's top (or its small title), and in the overview up and down. Sideways is
/// DeckPager's; everything else (scrolling, a row's own drags, the swipe back) keeps its own.
private struct DeckPan: UIGestureRecognizerRepresentable {
    let session: Session

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.session = session
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let move = pan.translation(in: nil), speed = pan.velocity(in: nil), deck = session.deck
        switch pan.state {
        case .began:
            session.finishMove()
            deck.hold(at: pan.location(in: nil).y - move.y)
        case .changed: deck.pull(move.y)
        case .ended: session.pullDeck(to: deck.stageAfter(move.y, speed: speed.y), speed: speed.y)
        case .cancelled, .failed:
            deck.go(deck.stage)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var session: Session?
        private var touched: TimeInterval = 0

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touched = touch.timestamp
            // Sideways is the pager's, from anywhere on the deck.
            if let session, let view = gesture.view, session.deck.pager.panGestureRecognizer.view !== view {
                view.addGestureRecognizer(session.deck.pager.panGestureRecognizer)
                session.followSwipes()
            }
            session?.deck.pager.touched()
            return true
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let session, let pan = gesture as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let v = pan.velocity(in: nil), at = pan.location(in: nil), deck = session.deck
            let upright = abs(v.y) > abs(v.x)
            if deck.stage == .list {
                // The chat is over it: that's pushed and pulled instead.
                if case .chat? = session.path.last { return false }
                // Not while typing, nor an invitation, and not sideways (a row's swipe, the way back).
                guard v.y > abs(v.x) * 1.5, !KeyboardUp.shared.now, let place = deck.place, session.atHand?.current == place else { return false }
                // On its way back up, it can be taken hold of anywhere.
                if deck.built || at.y < deck.layout.safeTop + DeckBarTitle.height { return true }
                // Held first: a row is being lifted.
                if ProcessInfo.processInfo.systemUptime - touched > 0.4 { return false }
                return Self.isAtTop(view, pan)
            }
            guard upright else { return false }
            // All lists and the results scroll, until they're at their top and pulled down.
            return Self.scroll(view, pan) == nil || v.y > 0 && Self.isAtTop(view, pan)
        }

        /// The scrolling view under the finger, that goes up and down.
        private static func scroll(_ view: UIView, _ pan: UIPanGestureRecognizer) -> UIScrollView? {
            var under = view.hitTest(pan.location(in: view), with: nil)
            while let v = under {
                if let scroll = v as? UICollectionView, scroll.isScrollEnabled { return scroll }
                if v === view { return nil }
                under = v.superview
            }
            return nil
        }

        private static func isAtTop(_ view: UIView, _ pan: UIPanGestureRecognizer) -> Bool {
            guard let scroll = scroll(view, pan) else { return true }
            return scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
        }

        /// Scrolling waits until it's clear this isn't a pull; in the overview, so does iOS's own swipe back.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && (other.view is UIScrollView || session?.deck.stage != .list)
        }
    }
}
