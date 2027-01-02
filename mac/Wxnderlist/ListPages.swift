import AppKit
import SwiftUI
import WxCore

/// The window's middle: the open list filling it, or several lists side by side as cards (AppModel.pages),
/// with an open to-do's details as a page beside the list it was picked in. Drawn from the model; where
/// everything goes is WxCore's OpenListsLayout. More than fit scroll sideways, a list at a time.
final class ListPagesViewController: NSViewController {
    let model: AppModel
    /// The first list's, which is there with one open too.
    let tasks: TaskListViewController
    private let firstDetail: TaskDetailViewController
    private let makeDetail: (AppModel) -> TaskDetailViewController
    /// A list beside the first, with its details once one of its to-dos has been open.
    private struct Beside {
        let tasks: TaskListViewController
        var detail: TaskDetailViewController?
    }
    private var beside: [ObjectIdentifier: Beside] = [:]
    /// Told whether the sidebar is showing (the window moves back and forward to match).
    var onSidebarShown: ((Bool) -> Void)?
    /// The first list's details move between here and the window's own pane.
    var onDetail: ((_ inPages: Bool) -> Void)?
    /// Where the window's own detail pane has the details' card, in the window's coordinates (nil: it's closed);
    /// and where it will, when it opens again beside one list.
    var paneCard: (() -> NSRect?)?
    var paneWidth: (() -> CGFloat)?

    private let canvas = Canvas()
    /// Each list's own details, by list: they come out from under its right edge, and go back there.
    private var hosts: [ObjectIdentifier: DetailHost] = [:]

    init(model: AppModel, tasks: TaskListViewController, detail: TaskDetailViewController, makeDetail: @escaping (AppModel) -> TaskDetailViewController = { TaskDetailViewController(model: $0) }) {
        self.model = model
        self.tasks = tasks
        firstDetail = detail
        self.makeDetail = makeDetail
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Several lists are open.
    var several: Bool { !model.beside.isEmpty }

    /// Every open list's, left to right.
    var pages: [TaskListViewController] { [tasks] + model.beside.compactMap { beside[ObjectIdentifier($0)]?.tasks } }

    /// The one in use: commands act on it.
    var activeTasks: TaskListViewController { pages.first { $0.model === model.activePage } ?? tasks }

    var activeDetail: TaskDetailViewController { detail(of: model.activePage) }

    private func detail(of page: AppModel) -> TaskDetailViewController {
        let id = ObjectIdentifier(page)
        guard page !== model, beside[id] != nil else { return firstDetail }
        if let made = beside[id]?.detail { return made }
        let new = makeDetail(page)
        beside[id]?.detail = new
        addChild(new)
        return new
    }

    /// Where a list's details are drawn.
    func detailHost(of page: AppModel) -> DetailHost {
        let id = ObjectIdentifier(page)
        if let made = hosts[id] { return made }
        let new = DetailHost()
        hosts[id] = new
        canvas.addSubview(new, positioned: canvas.detailOver ? .above : .below, relativeTo: nil)
        return new
    }

    /// The open to-do's (nil: none is open here).
    var openHost: DetailHost? { detailInPages ? openPage.flatMap { hosts[ObjectIdentifier($0)] } : nil }
    /// The list whose to-do's details are open.
    private var openPage: AppModel? { several ? model.pages.first(where: \.showsDetail) : endsInPane ? model : nil }

    /// The page whose to-do's (or item of the Trash's) details are open, when they're a page here.
    private var detailAfter: Int? { several ? model.pages.firstIndex(where: \.showsDetail) : nil }

    override func loadView() {
        view = canvas
        canvas.controller = self
        add(tasks)
    }

    private func add(_ page: TaskListViewController) {
        page.listPages = self
        addChild(page)
        let view = page.view
        view.wantsLayer = true
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        canvas.addSubview(view)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.willArrange = { [weak self] in self?.willArrange($0) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(openListsChanged), name: .openListsDidChange, object: model)
        // A to-do opened or closed in any of the lists.
        center.addObserver(self, selector: #selector(taskSelectionChanged(_:)), name: .taskSelectionDidChange, object: nil)
        center.addObserver(self, selector: #selector(drawTheme), name: .storeDidChange, object: model)
        drawTheme()
        openListsChanged()
    }

    @objc func drawTheme() { canvas.ground = model.palette.bgSunken }

    override func viewDidLayout() {
        super.viewDidLayout()
        place(at: progress, carry: carried)
        // Nothing to its left in the window: the sidebar is hidden.
        if view.window != nil { onSidebarShown?(view.convert(NSPoint.zero, to: nil).x >= 1) }
    }

    // MARK: Moving

    /// Where a page is, and how much of a card it is (0: it fills the pane; 1: a card).
    struct Pose: Equatable {
        var frame: NSRect
        var card: CGFloat
        var alpha: CGFloat = 1
        /// How much of a cut side each is (0 or 1, in between on the way): a list's right, its open to-do's left.
        var cutLeft: CGFloat = 0
        var cutRight: CGFloat = 0
        /// How wide what's in it is laid out: an open to-do keeps its width while it comes out and goes in.
        var full: CGFloat = 0

        func toward(_ to: Pose, _ p: CGFloat) -> Pose {
            Pose(frame: Self.mix(frame, to.frame, p), card: Self.mix(card, to.card, p), alpha: Self.mix(alpha, to.alpha, p),
                 cutLeft: Self.mix(cutLeft, to.cutLeft, p), cutRight: Self.mix(cutRight, to.cutRight, p), full: Self.mix(full, to.full, p))
        }
        static func mix(_ a: CGFloat, _ b: CGFloat, _ p: CGFloat) -> CGFloat { p >= 1 ? b : a + (b - a) * p }
        static func mix(_ a: NSRect, _ b: NSRect, _ p: CGFloat) -> NSRect {
            NSRect(x: mix(a.minX, b.minX, p), y: mix(a.minY, b.minY, p), width: mix(a.width, b.width, p), height: mix(a.height, b.height, p))
        }
    }

    /// Where the move under way began, by page (nil: nothing moves), and how far it is (0 to 1).
    private var from: [ObjectIdentifier: Pose]?
    private var detailsFrom: [ObjectIdentifier: Pose] = [:]
    private(set) var progress: CGFloat = 1
    private var began: CFTimeInterval = 0
    /// How far into the move the last frame was, and how much of the speed it began with has gone into it (Glide.carry).
    private var elapsed: CFTimeInterval = 0
    private var carried: CGFloat = 0
    /// Where each page and its details go from and to, as last drawn, and how fast they were as the move began (points a
    /// second): a move that starts during another goes on from there.
    private struct Way { var from: NSRect, to: NSRect }
    private struct Speed { var x: CGFloat = 0, width: CGFloat = 0 }
    private var ways: [ObjectIdentifier: Way] = [:]
    private var speeds: [ObjectIdentifier: Speed] = [:]
    private var link: CADisplayLink?
    /// Counts the moves: only the last one's end puts things away.
    private var moves = 0
    /// Lists that closed, and their details, fading under the others until the move ends: their views, and what keeps them.
    private var leaving: [(view: NSView, pose: Pose, keeps: NSViewController?)] = []
    /// Where the pages are as the open lists are about to change.
    private var before: [ObjectIdentifier: Pose]?
    private var detailsBefore: [ObjectIdentifier: Pose]?

    /// The move ends with one list and its to-do's details, which go to the window's own pane then.
    private var endsInPane: Bool { !several && detailInPages && model.showsDetail }
    private(set) var detailInPages = false

    /// Where the list's own header goes when it fills the pane (TaskListViewController.titleTop).
    private var fullTop: CGFloat {
        guard let window = view.window else { return TaskListViewController.titleInRow }
        return TaskListViewController.titleTop(listX: view.convert(NSPoint.zero, to: nil).x, belowToolbar: view.safeAreaInsets.top + 6,
                                               fullScreen: window.styleMask.contains(.fullScreen))
    }

    // MARK: Scrolling sideways

    /// The list at the left edge, when there are more than fit. Session state, like how far a list is scrolled.
    private weak var leading: AppModel?
    /// While it's being scrolled, or on its way to rest: how far (else it's at `leading`'s stop).
    private var pulled: Double?
    private var settling: (Settling, began: CFTimeInterval)?
    private var settleLink: CADisplayLink?
    /// The gesture under way: sideways (ours) or not (the list's under the pointer), and where it's got to.
    private var gesture: (sideways: Bool, start: Double, at: Double)?
    private var steps: [(time: TimeInterval, by: Double)] = []
    private var lastNotch: TimeInterval = 0
    private var wheel: Any?

    private func layout() -> OpenListsLayout {
        OpenListsLayout.make(width: canvas.bounds.width, lists: model.pages.count, detailAfter: detailAfter)
    }

    /// How far the row is scrolled.
    private func offset(_ layout: OpenListsLayout) -> Double {
        guard layout.scrolls else { return 0 }
        return pulled ?? model.pages.firstIndex { $0 === leading }.map { layout.stops[$0] } ?? 0
    }

    private func rest(_ layout: OpenListsLayout, at stop: Double) {
        pulled = nil
        leading = layout.stops.firstIndex(of: stop).map { model.pages[$0] }
    }

    /// What was in use, and open, when the row last moved to show it.
    private struct Shown: Equatable { var lists: [ObjectIdentifier], active: ObjectIdentifier, detail: Int? }
    private var shown: Shown?

    /// Whether a mouse button is held, for tests (someone may be using this Mac while they run).
    var mouseIsDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    /// The list now in use comes into view, with its open to-do.
    private func revealActive() {
        let now = Shown(lists: model.pages.map(ObjectIdentifier.init), active: ObjectIdentifier(model.activePage), detail: detailAfter)
        guard now != shown else { return }
        let was = shown
        // A click in a list that's partly past the edge: the row moves once the click is over, not under it.
        if let was, was.lists == now.lists, was.detail == now.detail, mouseIsDown() {
            return Deferred.after(0.05, DispatchWorkItem { [weak self] in self?.move() })
        }
        shown = now
        stopSettling()
        let layout = layout(), active = model.pages.firstIndex { $0 === model.activePage } ?? 0
        let at = was?.active == now.active ? detailAfter ?? active : active
        rest(layout, at: layout.revealing(at, from: offset(layout)))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // The lists and the details scroll by themselves and keep every wheel event: the sideways ones are taken first.
        guard wheel == nil else { return }
        wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let wheel { NSEvent.removeMonitor(wheel) }
        wheel = nil
        stopSettling()
    }

    /// Whether a scroll is the row's: sideways, over it, with more lists than fit.
    private func takes(_ event: NSEvent) -> Bool {
        guard event.window === view.window, several else { return false }
        let starts = event.phase.contains(.began) || event.phase.contains(.mayBegin)
        if starts { gesture = nil }
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            // A mouse's wheel, held with Shift.
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), over(event) else { return false }
            if event.timestamp - lastNotch > 0.2 {
                lastNotch = event.timestamp
                step(forward: event.scrollingDeltaX < 0)
            }
            return true
        }
        if gesture == nil {
            guard event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return false }
            gesture = (abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && over(event), 0, 0)
            if gesture!.sideways { grab() }
        }
        guard gesture!.sideways else { return false }
        // Let go: it comes to rest its own way.
        guard event.momentumPhase.isEmpty else { return true }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let since = event.timestamp - 0.08, recent = steps.filter { $0.time >= since }
            letGo(speed: recent.count > 1 ? recent.reduce(0) { $0 + $1.by } / 0.08 : 0)
        } else {
            steps.append((event.timestamp, -event.scrollingDeltaX))
            if steps.count > 20 { steps.removeFirst() }
            pull(by: -event.scrollingDeltaX)
        }
        return true
    }

    private func over(_ event: NSEvent) -> Bool {
        let layout = layout(), point = canvas.convert(event.locationInWindow, from: nil)
        guard layout.scrolls, canvas.bounds.contains(point), let content = view.window?.contentView else { return false }
        // A list's filter pills scroll sideways themselves when they don't fit.
        var under = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        while let view = under, view !== canvas {
            if let strip = view as? SidewaysScrollView, let pills = strip.documentView, pills.frame.width > strip.contentSize.width { return false }
            under = view.superview
        }
        return under != nil
    }

    /// A finger takes hold of the row, wherever it is on its way to.
    func grab() {
        if from != nil { arrive(moves) }
        let layout = layout(), at = offset(layout)
        stopSettling()
        pulled = at
        steps = []
        let start = layout.stops.min { abs($0 - at) < abs($1 - at) } ?? 0
        gesture = (true, start, at)
    }

    func pull(by distance: Double) {
        guard gesture != nil else { return }
        gesture!.at += distance
        pulled = layout().pulled(to: gesture!.at)
        place(at: 1)
    }

    func letGo(speed: Double) {
        guard let held = gesture else { return }
        // (What's left of the gesture still comes here: `gesture` stays until the next begins.)
        let layout = layout()
        settle(layout, at: layout.resting(from: held.start, at: held.at, speed: speed), speed: speed)
    }

    /// To the next list or the one before.
    func step(forward: Bool) {
        if from != nil { arrive(moves) }
        let layout = layout(), at = settling?.0.to ?? offset(layout)
        settle(layout, at: layout.step(forward, from: at), speed: 0)
    }

    private func settle(_ layout: OpenListsLayout, at stop: Double, speed: Double) {
        let now = offset(layout)
        settleLink?.invalidate()
        settleLink = nil
        settling = nil
        guard now != stop, moving, view.window != nil else { return settled(layout, at: stop) }
        pulled = now
        settling = (Settling(from: now, to: stop, speed: speed), CACurrentMediaTime())
        let link = canvas.displayLink(target: Ticker(self), selector: #selector(Ticker.settle))
        link.add(to: .main, forMode: .common)
        settleLink = link
        // A window that isn't on screen gets no frames: it still comes to rest.
        let mine = link
        Deferred.after(1.2, DispatchWorkItem { [weak self] in
            guard let self, settleLink === mine else { return }
            settled(self.layout(), at: stop)
        })
    }

    fileprivate func settleTick(_ now: CFTimeInterval) {
        guard let (way, began) = settling else { return stopSettling() }
        let t = max(0, now - began)
        if way.rests(after: t) { return settled(layout(), at: way.to) }
        pulled = way.offset(after: t)
        place(at: 1)
    }

    private func settled(_ layout: OpenListsLayout, at stop: Double) {
        settleLink?.invalidate()
        settleLink = nil
        settling = nil
        // (The window may have another width by now.)
        rest(layout, at: layout.stops.min { abs($0 - stop) < abs($1 - stop) } ?? 0)
        place(at: 1)
        let now = goal()
        movedTo = (now.pages, now.detail)
        useOneInView(self.layout())
    }

    private func stopSettling() {
        settleLink?.invalidate()
        settleLink = nil
        if let to = settling?.0.to {
            settling = nil
            rest(layout(), at: to)
        }
    }

    /// The list in use is off screen now: the first that's whole is, so that keys go to one you see.
    /// Not while you have a to-do open or are typing in it.
    private func useOneInView(_ layout: OpenListsLayout) {
        let at = offset(layout), pages = pages
        func whole(_ i: Int) -> Bool { layout.lists[i].x >= at && layout.lists[i].end <= at + layout.width }
        guard layout.scrolls, let active = pages.firstIndex(where: { $0 === activeTasks }), !whole(active),
              model.activePage.selectedTaskIDs.isEmpty, !model.activePage.showsDetail, !holdsFocus(pages[active].view), let next = pages.indices.first(where: whole) else { return }
        pages[next].model.activate()
        if view.window?.firstResponder === pages[active].table { view.window?.makeFirstResponder(pages[next].table) }
    }

    /// Something is being typed in it.
    private func holdsFocus(_ page: NSView) -> Bool {
        guard let editor = view.window?.firstResponder as? NSText else { return false }
        return editor.isDescendant(of: page)
    }

    /// To-dos dragged to the edge of the row: the next list there comes in, one at a time.
    func dragged(over point: NSPoint, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard several else { return }
        let x = canvas.convert(point, from: nil).x
        let side = x > canvas.bounds.width - OpenListsLayout.edge ? 1 : x < OpenListsLayout.edge ? -1 : 0
        // (Asked again and again while a drag is over the lists: a pause means it's another drag.)
        if side != edgeSide || now - edgeLast > 0.3 { (edgeSide, edgeSince) = (side, now) }
        edgeLast = now
        guard side != 0, now - edgeSince > 0.5 else { return }
        edgeSince = now
        step(forward: side > 0)
    }
    private var edgeSide = 0
    private var edgeSince: TimeInterval = 0
    private var edgeLast: TimeInterval = 0

    // MARK: Where everything goes

    /// Where everything goes with these lists and details open.
    private func goal() -> (pages: [Pose], detail: Pose?, covers: Bool) {
        let size = canvas.bounds.size
        guard several else {
            guard endsInPane else { return ([Pose(frame: NSRect(origin: .zero, size: size), card: 0)], nil, false) }
            let pane = paneWidth?() ?? 380, inset = DetailLayout.paneInset
            return ([Pose(frame: NSRect(x: 0, y: 0, width: max(0, size.width - pane), height: size.height), card: 0)],
                    Pose(frame: NSRect(x: size.width - pane, y: inset, width: max(0, pane - inset), height: max(0, size.height - 2 * inset)), card: 1, full: max(0, pane - inset)), false)
        }
        // Under the toolbar as the list's own header is when the sidebar is hidden.
        let gap = CGFloat(OpenListsLayout.gap), top = max(gap, fullTop - TaskListViewController.titleInRow + gap)
        let height = max(0, size.height - top - gap)
        let layout = layout(), scrolled = offset(layout)
        func pose(_ place: OpenListsLayout.Place) -> Pose { Pose(frame: NSRect(x: place.x - scrolled, y: top, width: max(0, place.width), height: height), card: 1) }
        var pages = layout.lists.map(pose), detail = layout.detail.map(pose)
        if let width = detail?.frame.width { detail?.full = width }
        if let at = layout.detailAfter, !layout.detailCovers {
            pages[at].cutRight = 1
            detail?.cutLeft = 1
        }
        return (pages, detail, layout.detailCovers)
    }

    /// An open to-do before it comes out of its list, and once it's back in: nothing of it, at the list's right edge.
    private func closed(at list: Pose, full: CGFloat, covers: Bool) -> Pose {
        Pose(frame: NSRect(x: list.frame.maxX, y: list.frame.minY, width: 0, height: list.frame.height), card: 1, cutLeft: covers ? 0 : 1, full: full)
    }

    /// Puts everything where it is at this point of the move. Every step is laid out for its own width,
    /// so rows, fields and buttons narrow and widen with their page. `carry`: how far the speed it began with has taken it.
    func place(at p: CGFloat, carry: CGFloat = 0) {
        guard canvas.bounds.width > 0, !waiting else { return }
        progress = p
        carried = carry
        let goal = goal(), many = model.pages.count > 2, top = fullTop, room = canvas.bounds.width
        let open = goal.detail == nil ? nil : openPage
        // Details over their list stay over it until they're gone.
        let covers = goal.covers || (open == nil && from != nil && canvas.detailOver)
        ways = [:]
        /// On the way from `start` to `end`.
        func on(_ view: NSView, _ start: Pose?, _ end: Pose, _ speed: Speed) -> Pose {
            guard let start else { return end }
            ways[ObjectIdentifier(view)] = Way(from: start.frame, to: end.frame)
            var pose = start.toward(end, p)
            pose.frame.origin.x += speed.x * carry
            pose.frame.size.width = max(0, pose.frame.width + speed.width * carry)
            return pose
        }
        // Lists that just opened come in from the right together, at the widths they will have.
        let opening = from.map { from in zip(pages, goal.pages).filter { from[ObjectIdentifier($0.0.model)] == nil }.map(\.1.frame.minX).min() ?? 0 } ?? 0
        for (page, end) in zip(pages, goal.pages) {
            let id = ObjectIdentifier(page.model)
            let start = from.map { $0[id] ?? Pose(frame: end.frame.offsetBy(dx: max(0, room - opening) + 24, dy: 0), card: 1) }
            let speed = speeds[ObjectIdentifier(page.view)] ?? Speed()
            let pose = on(page.view, start, end, speed)
            show(page.view, pose)
            // Past the edge there's nothing to draw. (What's being typed there goes on: a hidden view loses the keys.)
            page.view.isHidden = (pose.frame.maxX <= 0 || pose.frame.minX >= room) && !holdsFocus(page.view)
            page.place(card: pose.card, tight: many, fullTop: top)
            // Its details follow its right edge: out from under it, or back in.
            guard let host = hosts[id] else { continue }
            let was = start == nil ? nil : detailsFrom[id], opens = page.model === open
            guard opens || was != nil else { host.isHidden = true; continue }
            let last = opens ? goal.detail! : closed(at: end, full: was!.full, covers: covers)
            let first = start.map { was ?? closed(at: $0, full: last.full, covers: covers) }
            // Setting off with its list, it's as fast as the list's edge.
            var detail = on(host, first, last, speeds[ObjectIdentifier(host)] ?? Speed(x: speed.x + speed.width))
            if start != nil { detail.alpha = OpenListsLayout.seen(out: detail.frame.width) }
            host.fromLeft = covers
            host.full = detail.full
            show(host, detail)
            host.arrange()
            host.isHidden = !opens && detail.frame.width < 1
        }
        for closed in leaving { closed.view.alphaValue = 1 - min(1, p * 1.6) }
        canvas.detailOver = covers
    }

    private func show(_ view: NSView, _ pose: Pose) {
        // On whole pixels: between them, a table on a screen that isn't Retina loses its width and its rows stay too wide.
        let scale = canvas.window?.backingScaleFactor ?? 2, frame = pose.frame
        let x = frame.minX.onPixel(scale), y = frame.minY.onPixel(scale)
        let aligned = NSRect(x: x, y: y, width: frame.maxX.onPixel(scale) - x, height: frame.maxY.onPixel(scale) - y)
        if view.frame != aligned { view.frame = aligned }
        view.alphaValue = pose.alpha
        cuts[ObjectIdentifier(view)] = (pose.cutLeft, pose.cutRight)
        let round = DetailLayout.cardRadius * pose.card, less = (DetailLayout.cardRadius - DetailLayout.cutRadius) * pose.card
        guard let layer = view.layer else { return }
        guard pose.cutLeft > 0 || pose.cutRight > 0 else {
            layer.mask = nil
            layer.cornerRadius = round
            return
        }
        // A layer has one radius: with a cut side, a shape rounds the corners.
        let left = round - less * pose.cutLeft, right = round - less * pose.cutRight
        let mask = layer.mask as? CAShapeLayer ?? CAShapeLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left, bottomTrailingRadius: right, topTrailingRadius: right, style: .continuous)
            .path(in: CGRect(origin: .zero, size: aligned.size)).cgPath
        if layer.mask !== mask { layer.mask = mask }
        layer.cornerRadius = 0
        CATransaction.commit()
    }
    /// How cut each page is drawn now (where the next move starts from).
    private var cuts: [ObjectIdentifier: (left: CGFloat, right: CGFloat)] = [:]

    private func pose(of page: TaskListViewController) -> Pose {
        let cut = cuts[ObjectIdentifier(page.view)] ?? (0, 0)
        return Pose(frame: page.view.frame, card: page.card, alpha: page.view.isHidden ? 0 : page.view.alphaValue, cutLeft: cut.left, cutRight: cut.right)
    }

    /// The details that show, by list.
    private func detailPoses() -> [ObjectIdentifier: Pose] {
        guard detailInPages else {
            return paneCard?().map { [ObjectIdentifier(model): Pose(frame: canvas.convert($0, from: nil), card: 1, full: $0.width)] } ?? [:]
        }
        return hosts.filter { !$0.value.isHidden }.mapValues { host in
            let cut = cuts[ObjectIdentifier(host)] ?? (0, 0)
            return Pose(frame: host.frame, card: 1, alpha: host.alphaValue, cutLeft: cut.left, cutRight: cut.right, full: host.full)
        }
    }

    /// How fast everything is now.
    private func speedsNow() -> [ObjectIdentifier: Speed] {
        guard from != nil, link != nil else { return [:] }
        return Dictionary(uniqueKeysWithValues: ways.map { id, way in
            let was = speeds[id] ?? Speed()
            func now(_ from: CGFloat, _ to: CGFloat, _ speed: CGFloat) -> CGFloat { Glide.speed(from: from, to: to, speed: speed, after: elapsed) }
            return (id, Speed(x: now(way.from.minX, way.to.minX, was.x), width: now(way.from.width, way.to.width, was.width)))
        })
    }

    private var moving: Bool { Motion.animates(in: view.window) && !Motion.reduced }

    /// The open lists are about to change: where they are now is where they move from.
    private func willArrange(_ lists: OpenLists<Selection>) {
        // To-dos on their way to their rows are there.
        for page in pages { page.endLanding() }
        before = Dictionary(uniqueKeysWithValues: pages.map { (ObjectIdentifier($0.model), pose(of: $0)) })
        detailsBefore = detailPoses()
        // The first list closes and the next takes its place in the same view: it fades as a picture.
        let staying = model.beside.first { $0.selection == lists.first }
        guard moving, let staying, lists.first != model.selection else { return }
        func fade(_ view: NSView, _ pose: Pose) {
            guard let image = TaskListViewController.dragImage(of: view) else { return }
            let still = NSImageView(image: image)
            still.frame = view.frame
            still.wantsLayer = true
            still.layer?.cornerRadius = DetailLayout.cardRadius
            still.layer?.masksToBounds = true
            canvas.addSubview(still, positioned: .below, relativeTo: nil)
            leaving.append((still, pose, nil))
        }
        fade(tasks.view, pose(of: tasks))
        let first = ObjectIdentifier(model), next = ObjectIdentifier(staying)
        if detailInPages, let pose = detailsBefore?[first], let host = hosts[first] { fade(host, pose) }
        before?[first] = beside[next].map { pose(of: $0.tasks) }
        let nextDetail = detailsBefore?[next]
        detailsBefore?[first] = nextDetail
    }

    @objc private func openListsChanged() {
        let open = Set(model.beside.map(ObjectIdentifier.init))
        // The keys were in a list that closes, or in its open to-do: they go to the one in use.
        let keys = view.window?.firstResponder as? NSView
        let lost = beside.contains { id, page in
            !open.contains(id) && [page.tasks.view, page.detail?.view].contains { $0.map { keys?.isDescendant(of: $0) == true } ?? false }
        }
        for (id, closed) in beside where !open.contains(id) {
            beside[id] = nil
            closed.detail?.removeFromParent()
            if let host = hosts.removeValue(forKey: id) {
                if before != nil, moving, !host.isHidden, closed.tasks.model.selection != model.selection {
                    leaving.append((host, detailsBefore?[id] ?? Pose(frame: host.frame, card: 1), closed.detail))
                } else {
                    host.removeFromSuperview()
                }
            }
            closed.tasks.removeFromParent()
            if closed.tasks.model.selection == model.selection, before != nil {
                // It's the first now: the first's view goes on where this one was.
                tasks.takeOver(closed.tasks)
                closed.tasks.view.removeFromSuperview()
            } else if before != nil, moving, !closed.tasks.view.isHidden {
                canvas.addSubview(closed.tasks.view, positioned: .below, relativeTo: nil)
                leaving.append((closed.tasks.view, pose(of: closed.tasks), closed.tasks))
            } else {
                closed.tasks.view.removeFromSuperview()
            }
        }
        for page in model.beside where beside[ObjectIdentifier(page)] == nil {
            let new = TaskListViewController(model: page)
            beside[ObjectIdentifier(page)] = Beside(tasks: new)
            add(new)
        }
        canvas.sortDetails()
        for page in pages { page.drawChrome() }
        move()
        if lost { view.window?.makeFirstResponder(activeTasks.table) }
    }

    @objc private func taskSelectionChanged(_ note: Notification) {
        guard several, let changed = note.object as? AppModel, changed.windowModel === model else { return }
        // Going from one list's to-do to another's is two changes: one move.
        guard !waiting else { return }
        waiting = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            waiting = false
            if several { move() }
        }
    }
    /// Another to-do was picked, and the move to it is about to begin: until then everything stays where it's drawn, which is
    /// where that move starts. (Placed now, it would jump to where it goes, and the closed to-do would be gone.)
    private var waiting = false
    private var movedTo: (pages: [Pose], detail: Pose?)?
    /// When the details last opened (`Canvas.hitTest`), and in which list.
    fileprivate var openedAt: TimeInterval = 0
    private weak var openedIn: AppModel?

    /// Moves everything to where it goes now, or puts it there at once.
    private func move() {
        guard isViewLoaded else { return }
        waiting = false
        let start = before ?? Dictionary(uniqueKeysWithValues: pages.filter { $0.view.frame.width > 0 }.map { (ObjectIdentifier($0.model), pose(of: $0)) })
        let detailsStart = detailsBefore ?? detailPoses()
        // The same lists, sent elsewhere on the way: they keep their speed. (When lists come or go they set off anew.)
        let speedsStart = before == nil && pages.allSatisfy({ from?[ObjectIdentifier($0.model)] != nil }) ? speedsNow() : [:]
        before = nil
        detailsBefore = nil
        if several, !detailInPages {
            detailInPages = true
            onDetail?(true)
            // The pane has closed: the lists have its room.
            view.superview?.layoutSubtreeIfNeeded()
        }
        let open = openPage
        if let open { put(detail(of: open), in: detailHost(of: open)) }
        if several { revealActive() } else { shown = nil; stopSettling(); pulled = nil; leading = nil }
        let end = goal()
        let same = movedTo.map { $0.pages == end.pages && $0.detail == end.detail } ?? false
        movedTo = (end.pages, end.detail)
        if same, leaving.isEmpty { return place(at: progress, carry: carried) }
        let opens = open != nil && open !== openedIn
        openedIn = open
        if opens { openedAt = ProcessInfo.processInfo.systemUptime }
        moves += 1
        let move = moves
        guard moving, view.window != nil, canvas.bounds.width > 0 else {
            arrive(move)
            if opens, Motion.reduced, Motion.animates(in: view.window), let host = openHost { fadeIn(host) }
            return
        }
        from = start
        detailsFrom = detailsStart
        speeds = speedsStart
        began = CACurrentMediaTime()
        elapsed = 0
        place(at: 0)
        canvas.layoutSubtreeIfNeeded()
        if link == nil {
            let new = canvas.displayLink(target: Ticker(self), selector: #selector(Ticker.tick))
            new.add(to: .main, forMode: .common)
            link = new
        }
        // A window that isn't on screen gets no frames: the move still ends.
        Deferred.after(Glide.duration + 0.2, DispatchWorkItem { [weak self] in self?.arrive(move) })
    }

    /// With Reduce Motion nothing slides: the details fade in at their place.
    private func fadeIn(_ host: NSView) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.15
        host.layer?.add(fade, forKey: "fadeIn")
    }

    /// A link keeps its target: this one lets the view go when its window closes in the middle of a move.
    private final class Ticker: NSObject {
        weak var pages: ListPagesViewController?
        init(_ pages: ListPagesViewController) { self.pages = pages }
        @objc @MainActor func tick(_ link: CADisplayLink) {
            guard let pages else { return link.invalidate() }
            let t = link.targetTimestamp - pages.began
            guard t < Glide.duration else { return pages.arrive(pages.moves) }
            pages.elapsed = t
            pages.place(at: Glide.share(after: t), carry: Glide.carry(after: t))
            pages.canvas.layoutSubtreeIfNeeded()
        }
        @objc @MainActor func settle(_ link: CADisplayLink) {
            guard let pages else { return link.invalidate() }
            pages.settleTick(link.targetTimestamp)
        }
    }

    /// The end of a move, unless it has ended or another has begun since.
    private func arrive(_ move: Int) {
        guard moves == move, from != nil || progress == 1 else { return }
        // The next move is about to begin from here. (If it turns out there's none, this one ends then.)
        if waiting { return Deferred.after(0, DispatchWorkItem { [weak self] in self?.arrive(move) }) }
        link?.invalidate()
        link = nil
        from = nil
        detailsFrom = [:]
        speeds = [:]
        leaving.forEach { $0.view.removeFromSuperview() }
        leaving = []
        if !several, detailInPages {
            detailInPages = false
            hosts.values.forEach { $0.isHidden = true }
            onDetail?(false)
            view.superview?.layoutSubtreeIfNeeded()
        }
        place(at: 1)
        for host in hosts.values where host.isHidden { host.picture = nil }
        canvas.layoutSubtreeIfNeeded()
    }

    private func put(_ detail: TaskDetailViewController, in host: DetailHost) {
        host.picture = nil
        guard detail.view.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        detail.inPages = true
        detail.view.removeFromSuperview()
        detail.view.translatesAutoresizingMaskIntoConstraints = true
        detail.view.autoresizingMask = []
        host.addSubview(detail.view)
        // Closing, it goes back into its list as it was.
        detail.willEmpty = { [weak self, weak host, weak detail] in
            guard let self, let host, let detail, detailInPages, moving, !host.isHidden, detail.view.superview === host, host.picture == nil else { return }
            host.picture = TaskListViewController.dragImage(of: detail.view).map(NSImageView.init(image:))
        }
    }

    /// The first list's details go back to the window's own pane.
    func releaseDetail() { firstDetail.inPages = false }

    // MARK: For the checks

    /// The open lists as they show, left to right: "Groceries 16+440", the details' place after theirs.
    var report: [String: Any] {
        ["lists": pages.map { $0.titleLabel.stringValue }, "active": activeTasks.titleLabel.stringValue, "rows": pages.map(\.rowLines),
         "frames": pages.map { $0.view.isHidden ? "hidden" : "\(Int($0.view.frame.minX))+\(Int($0.view.frame.width))" },
         "detail": openHost.map { "\(Int($0.frame.minX))+\(Int($0.frame.width))" } ?? ""]
    }

    /// A list's open to-do, or as much of it as is out: what's in it keeps its width, and is cut off at the list's edge.
    final class DetailHost: NSView {
        var full: CGFloat = 0
        /// Over its list (there's no room beside it) it comes in from the right with its left side first.
        var fromLeft = false
        /// What it showed, once that's closed: its to-do isn't open any more as it goes back in.
        var picture: NSImageView? {
            didSet {
                oldValue?.removeFromSuperview()
                guard let picture else { return }
                picture.imageScaling = .scaleNone
                picture.setAccessibilityElement(false)
                addSubview(picture)
                arrange()
            }
        }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            isHidden = true
        }
        required init?(coder: NSCoder) { fatalError() }

        func arrange() {
            let frame = NSRect(x: fromLeft ? 0 : bounds.width - full, y: 0, width: full, height: bounds.height)
            for view in subviews where view.frame != frame { view.frame = frame }
        }
    }

    /// The ground the cards lie on.
    final class Canvas: NSView {
        weak var controller: ListPagesViewController?
        /// The details lie under the lists, which slide off them, or over the one they cover.
        var detailOver = false {
            didSet {
                if detailOver != oldValue { sortDetails() }
            }
        }
        /// (Sorted, not taken out and put back: that would end what's being typed.)
        func sortDetails() {
            sortSubviews({ a, b, over in
                MainActor.assumeIsolated {
                    let a = a is DetailHost, b = b is DetailHost
                    return a == b ? .orderedSame : a == (over != nil) ? .orderedDescending : .orderedAscending
                }
            }, context: detailOver ? Unmanaged.passUnretained(self).toOpaque() : nil)
        }
        var ground: NSColor = .clear { didSet { if ground != oldValue { needsDisplay = true } } }
        nonisolated override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            ground.setFill()
            dirtyRect.fill()
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            needsLayout = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let controller else { return super.hitTest(point) }
            // A double-click's second click, on what moved under the pointer as the first opened the details: it's the row's.
            if controller.detailInPages, let event = NSApp.currentEvent, event.type == .leftMouseDown, event.clickCount == 2,
               event.timestamp - controller.openedAt < NSEvent.doubleClickInterval { return self }
            // Or as the first closed them.
            if TaskTableView.closedByFirstClick(NSApp.currentEvent) != nil { return self }
            let inside = superview.map { convert(point, from: $0) } ?? point
            // The edge of a list the details cover: a click there closes them.
            if detailOver, let open = controller.openHost, NSApp.currentEvent?.type == .leftMouseDown, bounds.contains(inside), !open.frame.contains(inside) { return self }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let controller else { return super.mouseDown(with: event) }
            if event.clickCount == 2, let id = TaskTableView.closedByFirstClick(event) ?? controller.model.activePage.selectedTaskIDs.first {
                (NSApp.delegate as? AppDelegate)?.openDetailWindow(taskID: id)
                return
            }
            // An open chat closes, and that's all.
            if FloatingChatView.closes(controller.model, event) { return }
            // The ground between the cards: nothing stays selected.
            for page in controller.model.pages { page.selectedTaskIDs = []; page.openInTrash = nil }
        }
    }
}

extension CGFloat {
    /// The nearest whole pixel, on a screen with `scale` pixels to a point.
    func onPixel(_ scale: CGFloat) -> CGFloat { (self * scale).rounded() / scale }
}
