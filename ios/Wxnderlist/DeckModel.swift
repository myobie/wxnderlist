import SwiftUI
import WxCore

/// A list pulled down on an iPhone (ListDeck): which stage it's at, and where the cards are now. The views place
/// themselves from `depth` and `shift` in modifiers of their own, so a finger moving redraws no list.
@Observable
final class DeckModel {
    /// The list you're in (or were, while going back to the home screen).
    var place: LastPlace?
    /// All lists is the card in the middle.
    var onAll = false
    /// A swipe let go that hasn't come to rest. Only the dots, and what takes taps, follow it before then.
    private(set) var going: DeckMove<LastPlace>?
    private(set) var stage = ListDeck.Stage.list
    /// Search, the other cards and the ground behind them are there: from a pull's start until the list is back at rest.
    private(set) var built = false
    /// How often the list has come back to rest (TasksView draws itself again then).
    private(set) var rests = 0
    /// The results are under the search line: from a second pull's start.
    private(set) var showsResults = false
    /// How many cards at each side are made (more while going to a dot further off).
    private(set) var reach = 1
    private(set) var depth = 0.0
    private(set) var shift = 0.0
    /// What's typed in Search.
    var query = CommandQuery()

    /// The screen, as measured.
    var layout = ListDeck(width: 390, height: 844, safeTop: 47, searchHeight: 143)
    var sides = EdgeInsets()

    /// The card in the middle, counted from the first list; All lists is after the last.
    @ObservationIgnored private var page = 0
    /// Swipes the cards: iOS's own scrolling, a page at a time (DeckPager).
    @ObservationIgnored let pager = DeckPager()

    /// `depth` on its way to `stage`, on SwiftUI's own spring.
    @ObservationIgnored private var deep = (value: 0.0, speed: 0.0)
    private static let deepening = Spring.snappy(duration: 0.3)
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    /// Where a finger took hold.
    @ObservationIgnored private var held: (depth: Double, y: Double)?

    /// The cards rest where they were going (nil), or go on past the cards made, to this one.
    @ObservationIgnored var arrived: (Int?) -> Void = { _ in }

    init() { pager.moved = { [weak self] in self?.follow() } }

    /// Nothing moves by itself: Reduce Motion, and the checks.
    static var still: Bool { UIAccessibility.isReduceMotionEnabled || Automation.noAnimations }
    static var spring: Animation? { still ? nil : .snappy(duration: 0.3) }

    // MARK: A finger

    func hold(at y: Double) {
        stop()
        held = (depth, y)
        if !built { built = true }
    }

    func pull(_ drag: Double) {
        guard let held, !UIAccessibility.isReduceMotionEnabled else { return }
        deep.value = layout.depth(from: held.depth, drag: drag, at: held.y)
        draw()
    }

    /// Where it goes when let go after `drag` points down.
    func stageAfter(_ drag: Double, speed: Double) -> ListDeck.Stage {
        guard let held else { return stage }
        // Hardly moved: on to where it was going.
        if abs(drag) < 8 { return stage }
        let from = ListDeck.stage(at: held.depth)
        return ListDeck.letGo(from: from, drag: drag, speed: speed, depth: deep.value)
    }

    // MARK: Going somewhere

    /// To a stage, at the speed a finger left it with (points a second).
    func go(_ stage: ListDeck.Stage, speed: Double = 0) {
        if self.stage != stage { self.stage = stage }
        if stage != .search, query != CommandQuery() { query = CommandQuery() }
        if stage != .list, !built { built = true }
        deep.speed = held.map { layout.depthSpeed(speed, depth: deep.value, at: $0.y) } ?? deep.speed
        held = nil
        pager.isScrollEnabled = stage == .overview
        draw()
        move()
    }

    /// Let go, on the way to card `page`.
    func go(to page: Int, of lists: [LastPlace]) {
        let next = page == self.page ? nil : DeckMove(to: page, of: lists)
        if going != next { going = next }
    }

    /// The middle is now card `page` of `count`: from where the cards are they slide there, or `slides` already does it.
    func middle(_ page: Int, of count: Int, slides: Bool = false) {
        // As many as show on the way there.
        let far = max(1, Int((abs(Double(page) - pager.contentOffset.x / layout.pitch) - 0.02).rounded(.up)))
        if reach != far { reach = far }
        self.page = page
        if going != nil { going = nil }
        pager.fit(pitch: layout.pitch, pages: count)
        if !slides { pager.setContentOffset(CGPoint(x: Double(page) * layout.pitch, y: 0), animated: !Self.still && built) }
        follow()
        if !pager.isMoving { rested() }
    }

    /// The cards changed around the middle one, which stays where it is. `still`: a swipe on its way ends here.
    func sit(_ page: Int, of count: Int, still: Bool = false) {
        if still, going != nil { going = nil }
        guard still || page != self.page || !pager.fits(pitch: layout.pitch, pages: count) else { return }
        self.page = page
        pager.fit(pitch: layout.pitch, pages: count)
        pager.setContentOffset(CGPoint(x: Double(page) * layout.pitch, y: 0), animated: false)
        follow()
    }

    /// The cards go where the pager is.
    private func follow() {
        let now = pager.contentOffset.x / layout.pitch - Double(page)
        let next = abs(now) < 0.0005 ? 0 : now
        if pager.isSwiped, let on = ListDeck.onward(shift: next, reach: reach) {
            // Not past the ends, where the cards only give.
            let to = max(0, min(pager.pages - 1, page + on))
            if to != page { return arrived(to) }
        }
        if shift != next { shift = next }
        if !pager.isMoving, going != nil { return arrived(nil) }
        if !pager.isMoving, link == nil, held == nil { rested() }
    }

    /// The list, at once: its screen has gone.
    func reset() {
        stop()
        deep = (0, 0)
        pager.isScrollEnabled = false
        held = nil
        if going != nil { sit(page, of: pager.pages, still: true) }
        if stage != .list { stage = .list }
        if onAll { onAll = false }
        if query != CommandQuery() { query = CommandQuery() }
        draw()
        rested()
    }

    private func move() {
        if Self.still {
            stop()
            deep = (stage.depth, 0)
            draw()
            return rested()
        }
        guard link == nil else { return }
        last = 0
        let link = CADisplayLink(target: Ticks(self), selector: #selector(Ticks.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let time = last == 0 ? link.targetTimestamp - link.timestamp : link.targetTimestamp - last
        last = link.targetTimestamp
        // A frame that took long (cards being made) doesn't skip the way there.
        let step = min(max(time, 0), 1.0 / 30)
        var (value, speed) = deep
        Self.deepening.update(value: &value, velocity: &speed, target: stage.depth, deltaTime: step)
        deep = (value, speed)
        let rests = abs(deep.value - stage.depth) < 0.0005 && abs(deep.speed) < 0.01
        if rests { deep = (stage.depth, 0) }
        draw()
        if rests { stop(); rested() }
    }

    private func draw() {
        if depth != deep.value { depth = deep.value }
        let results = stage == .search || depth > 1.02
        if showsResults != results { showsResults = results }
    }

    private func rested() {
        guard !pager.isMoving else { return }
        if reach != 1 { reach = 1 }
        if stage == .list {
            if built { (built, rests) = (false, rests + 1) }
            if onAll { onAll = false }
        }
    }

    /// The display link keeps its target: this one, not the model.
    private final class Ticks: NSObject {
        weak var model: DeckModel?
        init(_ model: DeckModel) { self.model = model }
        @objc func tick(_ link: CADisplayLink) {
            guard let model else { return link.invalidate() }
            model.tick(link)
        }
    }
}

/// The cards' sideways movement: a scroll view a card wide, seen by nobody, whose finger is the overview's (DeckPan
/// adds its pan to the deck). Snapping, rubber banding and speeds are the system's; the cards follow its offset.
final class DeckPager: UIScrollView, UIScrollViewDelegate {
    var moved: () -> Void = {}
    /// Let go: it will rest at this page.
    var willRest: (Int) -> Void = { _ in }
    private var going = false
    /// Where a swipe that was let go rests.
    private var rest = 0.0
    var isMoving: Bool { isSwiped || going }
    /// A finger moves it, or let go of it.
    var isSwiped: Bool { isTracking || isDragging || isDecelerating }
    var pages: Int { Int((contentSize.width / max(1, bounds.width)).rounded()) }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: 1))
        isPagingEnabled = true
        isScrollEnabled = false
        alwaysBounceHorizontal = true
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        (showsHorizontalScrollIndicator, showsVerticalScrollIndicator) = (false, false)
        isAccessibilityElement = false
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func fits(pitch: Double, pages: Int) -> Bool { bounds.width == pitch && contentSize.width == pitch * Double(pages) }
    func fit(pitch: Double, pages: Int) {
        guard !fits(pitch: pitch, pages: pages) else { return }
        let moved = moved
        self.moved = {}
        bounds.size.width = pitch
        contentSize = CGSize(width: pitch * Double(pages), height: 1)
        self.moved = moved
    }

    override func setContentOffset(_ offset: CGPoint, animated: Bool) {
        // With nowhere to go there's no end to hear of.
        going = animated && offset != contentOffset
        super.setContentOffset(offset, animated: animated)
    }

    /// A finger comes down while the cards slide: they slide on, but as an animation. In a swipe's own slide the pan would
    /// begin at once, before it moves sideways, be refused below, and this finger's swipe would be lost.
    func touched() {
        if isDecelerating { setContentOffset(CGPoint(x: rest, y: 0), animated: true) }
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gesture) }
        let v = panGestureRecognizer.velocity(in: nil)
        return isScrollEnabled && abs(v.x) > abs(v.y)
    }

    func scrollViewDidScroll(_ view: UIScrollView) { moved() }
    func scrollViewWillBeginDragging(_ view: UIScrollView) { going = false }
    func scrollViewWillEndDragging(_ view: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        rest = target.pointee.x
        willRest(Int((target.pointee.x / max(1, bounds.width)).rounded()))
    }
    func scrollViewDidEndDragging(_ view: UIScrollView, willDecelerate: Bool) { if !willDecelerate { DispatchQueue.main.async { self.moved() } } }
    func scrollViewDidEndDecelerating(_ view: UIScrollView) { DispatchQueue.main.async { self.moved() } }
    func scrollViewDidEndScrollingAnimation(_ view: UIScrollView) { going = false; moved() }
}

extension LastPlace {
    var destination: Destination { switch self { case .list(let id): .list(id); case .smart(let kind): .smart(kind); case .saved(let id): .saved(id) } }
    var selection: TaskSelection { switch self { case .list(let id): .list(id); case .smart(let kind): .smart(kind); case .saved(let id): .saved(id) } }
}

extension Destination {
    var place: LastPlace? { switch self { case .list(let id): .list(id); case .smart(let kind): .smart(kind); case .saved(let id): .saved(id); default: nil } }

    /// The rows it shows, when it's a list's, a smart list's or a search's.
    var selection: TaskSelection? { if self == .search { .search } else { place?.selection } }
}

/// The lists at hand (KeptLists): kept on this iPhone, for the next launch.
extension Session {
    static let keptOpenKey = "keptLists", keptUsedKey = "keptListsUsed", recentKey = "recentLists"
    static var hasDeck: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    static func readKept() -> KeptLists<LastPlace>? {
        func places(_ key: String) -> [LastPlace] { (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(LastPlace.init(saved:)) }
        return KeptLists(open: places(keptOpenKey), used: places(keptUsedKey))
    }

    static func forgetKept() {
        for key in [keptOpenKey, keptUsedKey, recentKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    func saveKept() {
        UserDefaults.standard.set(kept?.open.map(\.saved), forKey: Self.keptOpenKey)
        UserDefaults.standard.set(kept?.used.map(\.saved), forKey: Self.keptUsedKey)
    }

    /// The lists at hand that are still there.
    var atHand: KeptLists<LastPlace>? {
        _ = version
        let there = Set(((try? store.lists()) ?? []).map(\.id))
        return kept?.keeping {
            switch $0 {
            case .list(let id): there.contains(id)
            case .smart: true
            case .saved(let id): store.kept(.saved(id)) != nil
            }
        }
    }

    func name(of place: LastPlace) -> String {
        switch place {
        case .list(let id): list(id)?.displayName ?? ""
        case .smart(let kind): kind.title
        case .saved(let id): ((try? store.savedSearch(id)) ?? nil)?.title ?? ""
        }
    }

    /// The path changed: the list that's open is at hand, and the overview makes way for it.
    func followPath() {
        guard Self.hasDeck else { return }
        // Opened from elsewhere while the cards slide: they don't go on.
        let stops = deck.going != nil
        guard let place = path.first?.place else {
            if path.isEmpty { deck.reset() }
            return
        }
        // Not an invitation you haven't answered.
        let mine: Bool = switch place {
        case .list(let id): ((try? store.lists()) ?? []).contains { $0.id == id }
        case .smart: true
        case .saved(let id): store.kept(.saved(id)) != nil
        }
        if mine, kept?.current != place || !(kept?.open.contains(place) ?? false) {
            var lists = atHand ?? KeptLists(place)
            lists.open(place)
            kept = lists
            saveKept()
            remember(place)
        }
        if deck.place != place { deck.place = place }
        guard !movingInDeck else { return }
        if stops, let pages = deckPages { deck.sit(pages.list, of: pages.count, still: true) }
        if deck.onAll { deck.onAll = false }
        if deck.built { deck.go(.list) }
    }

    /// Recent, in Search: ids as CommandBarSections keeps them.
    private func remember(_ place: LastPlace) {
        let id: String
        switch place {
        case .list(let list): id = "list:" + list
        case .smart(let kind): id = "command:go:" + kind.rawValue
        // Search has no result for one.
        case .saved: return
        }
        let recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        UserDefaults.standard.set(CommandBarSections.remember(id, in: recent), forKey: Self.recentKey)
    }

    /// The lists opened last, but the one you're in.
    var recentLists: [CommandSearch.Result] {
        let here = deck.place.map { if case .list(let id) = $0 { "list:" + id } else { "" } }
        return CommandBarSections.recent((UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []).filter { $0 != here },
                                         commands: allCommands, lists: (try? store.lists()) ?? [], item: { _ in nil })
    }

    /// Goes to a list without leaving the overview.
    private func show(_ place: LastPlace) {
        guard path.first != place.destination else { return }
        movingInDeck = true
        path = [place.destination]
        movingInDeck = false
    }

    /// The overview, from the list (a pull, or VoiceOver's action). Pulling is also how a list is refreshed.
    func pullDeck(to stage: ListDeck.Stage, speed: Double = 0) {
        finishMove()
        if deck.stage == .list, stage != .list { Task { await syncNow() } }
        // From All lists there's only the list it was opened from to go to.
        if stage == .list, deck.onAll, let pages = deckPages {
            deck.onAll = false
            deck.middle(pages.list, of: pages.count)
        }
        if stage != .list, deck.stage == .list, let pages = deckPages { deck.sit(pages.list, of: pages.count) }
        deck.go(stage, speed: speed)
    }

    /// The open list's page, and how many there are with All lists.
    var deckPages: (list: Int, count: Int)? {
        guard let lists = atHand?.open, let here = deck.place.flatMap(lists.firstIndex) else { return nil }
        return (here, lists.count + 1)
    }

    /// The pager's swipes move the overview. Let go, only the dots change: the open list, and the cards made beside it,
    /// wait until the cards rest, as making one takes longer than a frame.
    func followSwipes() {
        deck.pager.willRest = { [weak self] page in
            guard let self, let lists = atHand?.open else { return }
            deck.go(to: page, of: lists)
        }
        deck.arrived = { [weak self] page in
            guard let self else { return }
            guard let page else { return finishMove() }
            let going = deck.going
            middleIs(page, slides: true)
            // Let go already, and going further.
            if let going, let lists = atHand?.open { deck.go(to: going.page(in: lists), of: lists) }
        }
    }

    /// A swipe that's still sliding is where it's going: whatever is done next is done to the card you see.
    func finishMove() {
        guard let going = deck.going, let lists = atHand?.open else { return }
        middleIs(going.page(in: lists), slides: true)
    }

    /// To the overview's card `page`, All lists last.
    func moveDeck(to page: Int) {
        finishMove()
        middleIs(page, slides: false)
    }

    /// The lists at hand changed (one gone on another device).
    func deckChanged() {
        let sliding = deck.going != nil
        finishMove()
        if let pages = deckPages { deck.sit(deck.onAll ? pages.count - 1 : pages.list, of: pages.count, still: sliding) }
    }

    /// `slides`: the finger that swiped there still moves it.
    private func middleIs(_ page: Int, slides: Bool) {
        guard let lists = atHand?.open else { return }
        let to = min(lists.count, max(0, page))
        deck.middle(to, of: lists.count + 1, slides: slides)
        deck.onAll = to == lists.count
        if to < lists.count { show(lists[to]) }
    }

    /// A tap in All lists, or a card's ×.
    func changeAtHand(_ change: (inout KeptLists<LastPlace>) -> Void) {
        finishMove()
        guard var lists = atHand else { return }
        change(&lists)
        // From All lists the cards that come and go are off the screen, and one made in an animation may take no taps.
        withAnimation(deck.onAll ? nil : DeckModel.spring) {
            kept = lists
            saveKept()
            show(lists.current)
            if let pages = deckPages { deck.sit(deck.onAll ? pages.count - 1 : pages.list, of: pages.count) }
        }
    }

    /// The overview's four buttons. New to-do, New page and New list go to the list they add to.
    func newToDoFromDeck() {
        finishMove()
        // Nothing is added to a search: it goes to the Inbox.
        if case .saved? = deck.place, let inbox { path = [.list(inbox.id)] }
        pullDeck(to: .list)
        focusAdd = true
    }

    func newPageFromDeck() {
        finishMove()
        guard let list = commandContext.addTo else { return }
        runCommand("new-page")
        if deck.place != .list(list.id) { showToast(.done("Added", message: "Added “Untitled page” to \(CommandBar.name(list))")) }
        pullDeck(to: .list)
    }

    func newListFromDeck(named title: String) {
        finishMove()
        let title = title.trimmingCharacters(in: .whitespaces)
        perform { engine in
            let list = try await engine.createList(title: title.isEmpty ? "New List" : title)
            await MainActor.run { self.path = [.list(list.id)] }
        }
    }
}
