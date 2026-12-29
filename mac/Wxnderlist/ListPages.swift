import AppKit
import WxCore

/// The window's middle: the open list filling it, or several lists side by side as cards (AppModel.pages),
/// with an open to-do's details as a page beside the list it was picked in. Drawn from the model; where
/// everything goes is WxCore's OpenListsLayout.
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
    let detailHost = NSView()
    private var shownDetail: TaskDetailViewController?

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

    /// The page whose to-do's details are open, when they're a page here.
    private var detailAfter: Int? { several ? model.pages.firstIndex { $0.selectedTaskIDs.count == 1 } : nil }

    override func loadView() {
        view = canvas
        canvas.controller = self
        detailHost.wantsLayer = true
        detailHost.isHidden = true
        canvas.addSubview(detailHost)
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
        place(at: progress)
        // Nothing to its left in the window: the sidebar is hidden.
        if view.window != nil { onSidebarShown?(view.convert(NSPoint.zero, to: nil).x >= 1) }
    }

    // MARK: Moving

    /// Where a page is, and how much of a card it is (0: it fills the pane; 1: a card).
    struct Pose: Equatable {
        var frame: NSRect
        var card: CGFloat
        var alpha: CGFloat = 1

        func toward(_ to: Pose, _ p: CGFloat) -> Pose {
            Pose(frame: Self.mix(frame, to.frame, p), card: Self.mix(card, to.card, p), alpha: Self.mix(alpha, to.alpha, p))
        }
        static func mix(_ a: CGFloat, _ b: CGFloat, _ p: CGFloat) -> CGFloat { p >= 1 ? b : a + (b - a) * p }
        static func mix(_ a: NSRect, _ b: NSRect, _ p: CGFloat) -> NSRect {
            NSRect(x: mix(a.minX, b.minX, p), y: mix(a.minY, b.minY, p), width: mix(a.width, b.width, p), height: mix(a.height, b.height, p))
        }
    }

    /// Where the move under way began, by page (nil: nothing moves), and how far it is (0 to 1).
    private var from: [ObjectIdentifier: Pose]?
    private var detailFrom: Pose?
    private(set) var progress: CGFloat = 1
    private var began: CFTimeInterval = 0
    private var link: CADisplayLink?
    /// Counts the moves: only the last one's end puts things away.
    private var moves = 0
    static let duration: CFTimeInterval = 0.5
    /// Lists that closed, fading under the others until the move ends: their views, and what keeps them.
    private var leaving: [(view: NSView, pose: Pose, page: TaskListViewController?)] = []
    /// Where the pages are as the open lists are about to change.
    private var before: [ObjectIdentifier: Pose]?
    private var detailBefore: Pose?

    /// The move ends with one list and its to-do's details, which go to the window's own pane then.
    private var endsInPane: Bool { !several && detailInPages && model.selectedTaskIDs.count == 1 }
    private(set) var detailInPages = false

    /// From rest to rest, quick in the middle.
    static func ease(_ t: CGFloat) -> CGFloat {
        guard t < 1 else { return 1 }
        let x = 9 * max(0, t)
        return (1 - (1 + x) * exp(-x)) / (1 - 10 * exp(-9))
    }

    /// Where the list's own header goes when it fills the pane (TaskListViewController.titleTop).
    private var fullTop: CGFloat {
        guard let window = view.window else { return TaskListViewController.titleInRow }
        return TaskListViewController.titleTop(listX: view.convert(NSPoint.zero, to: nil).x, belowToolbar: view.safeAreaInsets.top + 6,
                                               fullScreen: window.styleMask.contains(.fullScreen))
    }

    /// Where everything goes with these lists and details open.
    private func goal() -> (pages: [Pose], detail: Pose?, covers: Bool) {
        let size = canvas.bounds.size
        guard several else {
            guard endsInPane else { return ([Pose(frame: NSRect(origin: .zero, size: size), card: 0)], nil, false) }
            let pane = paneWidth?() ?? 380, inset = DetailLayout.paneInset
            return ([Pose(frame: NSRect(x: 0, y: 0, width: max(0, size.width - pane), height: size.height), card: 0)],
                    Pose(frame: NSRect(x: size.width - pane, y: inset, width: max(0, pane - inset), height: max(0, size.height - 2 * inset)), card: 1), false)
        }
        // Under the toolbar as the list's own header is when the sidebar is hidden.
        let gap = CGFloat(OpenListsLayout.gap), top = max(gap, fullTop - TaskListViewController.titleInRow + gap)
        let height = max(0, size.height - top - gap)
        let active = model.pages.firstIndex { $0 === model.activePage } ?? 0
        let layout = OpenListsLayout.make(width: size.width, lists: model.pages.count, active: active, detailAfter: detailAfter)
        func pose(_ place: OpenListsLayout.Place) -> Pose { Pose(frame: NSRect(x: place.x, y: top, width: max(0, place.width), height: height), card: 1, alpha: place.shown ? 1 : 0) }
        return (layout.lists.map(pose), layout.detail.map(pose), layout.detailCovers)
    }

    /// Puts everything where it is at this point of the move. Every step is laid out for its own width,
    /// so rows, fields and buttons narrow and widen with their page.
    func place(at p: CGFloat) {
        guard canvas.bounds.width > 0 else { return }
        progress = p
        let goal = goal(), many = model.pages.count > 2, top = fullTop
        for (page, end) in zip(pages, goal.pages) {
            // A list that just opened comes in from the right, at the width it will have.
            let start = from.map { $0[ObjectIdentifier(page.model)] ?? Pose(frame: end.frame.offsetBy(dx: canvas.bounds.width - end.frame.minX + 24, dy: 0), card: 1) }
            let pose = start?.toward(end, p) ?? end
            show(page.view, pose)
            page.view.isHidden = p >= 1 && end.alpha == 0
            page.place(card: pose.card, tight: many, fullTop: top)
        }
        for closed in leaving { closed.view.alphaValue = 1 - min(1, p * 1.6) }
        // The details appear at their place as the lists move off it, and fade where they were.
        if let end = goal.detail {
            show(detailHost, detailFrom.map { $0.alpha > 0 ? $0.toward(end, p) : Pose(frame: end.frame, card: 1, alpha: p) } ?? end)
            detailHost.isHidden = false
        } else {
            detailHost.alphaValue = detailFrom.map { $0.alpha * (1 - p) } ?? 0
            detailHost.isHidden = detailHost.alphaValue == 0
        }
        canvas.detailOver = goal.covers
    }

    private func show(_ view: NSView, _ pose: Pose) {
        // On whole pixels: between them, a table on a screen that isn't Retina loses its width and its rows stay too wide.
        let scale = canvas.window?.backingScaleFactor ?? 2, frame = pose.frame
        let x = frame.minX.onPixel(scale), y = frame.minY.onPixel(scale)
        let aligned = NSRect(x: x, y: y, width: frame.maxX.onPixel(scale) - x, height: frame.maxY.onPixel(scale) - y)
        if view.frame != aligned { view.frame = aligned }
        view.alphaValue = pose.alpha
        view.layer?.cornerRadius = DetailLayout.cardRadius * pose.card
    }

    private func pose(of page: TaskListViewController) -> Pose {
        Pose(frame: page.view.frame, card: page.card, alpha: page.view.isHidden ? 0 : page.view.alphaValue)
    }

    private func detailPose() -> Pose? {
        if detailInPages { return detailHost.isHidden ? nil : Pose(frame: detailHost.frame, card: 1, alpha: detailHost.alphaValue) }
        return paneCard?().map { Pose(frame: canvas.convert($0, from: nil), card: 1) }
    }

    private var moving: Bool { Motion.animates(in: view.window) && !Motion.reduced }

    /// The open lists are about to change: where they are now is where they move from.
    private func willArrange(_ lists: OpenLists<Selection>) {
        // To-dos on their way to their rows are there.
        for page in pages { page.endLanding() }
        before = Dictionary(uniqueKeysWithValues: pages.map { (ObjectIdentifier($0.model), pose(of: $0)) })
        detailBefore = detailPose()
        // The first list closes and the next takes its place in the same view: it fades as a picture.
        let staying = model.beside.first { $0.selection == lists.first }
        guard moving, let staying, lists.first != model.selection else { return }
        if let image = TaskListViewController.dragImage(of: tasks.view) {
            let still = NSImageView(image: image)
            still.frame = tasks.view.frame
            still.wantsLayer = true
            still.layer?.cornerRadius = DetailLayout.cardRadius
            still.layer?.masksToBounds = true
            canvas.addSubview(still, positioned: .below, relativeTo: nil)
            leaving.append((still, pose(of: tasks), nil))
        }
        before?[ObjectIdentifier(model)] = beside[ObjectIdentifier(staying)].map { pose(of: $0.tasks) }
    }

    @objc private func openListsChanged() {
        let open = Set(model.beside.map(ObjectIdentifier.init))
        for (id, closed) in beside where !open.contains(id) {
            beside[id] = nil
            if let detail = closed.detail {
                if shownDetail === detail { shownDetail = nil }
                detail.view.removeFromSuperview()
                detail.removeFromParent()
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
        for page in pages { page.drawChrome() }
        move()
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
    private var waiting = false
    private var movedTo: (pages: [Pose], detail: Pose?)?
    /// When the details last opened (`Canvas.hitTest`).
    fileprivate var openedAt: TimeInterval = 0

    /// Moves everything to where it goes now, or puts it there at once.
    private func move() {
        guard isViewLoaded else { return }
        let start = before ?? Dictionary(uniqueKeysWithValues: pages.filter { $0.view.frame.width > 0 }.map { (ObjectIdentifier($0.model), pose(of: $0)) })
        let detailStart = before == nil ? detailPose() : detailBefore
        before = nil
        detailBefore = nil
        if several, !detailInPages {
            detailInPages = true
            onDetail?(true)
            // The pane has closed: the lists have its room.
            view.superview?.layoutSubtreeIfNeeded()
        }
        if let at = detailAfter { put(detail(of: model.pages[at])) } else if endsInPane { put(firstDetail) }
        let end = goal()
        let same = movedTo.map { $0.pages == end.pages && $0.detail == end.detail } ?? false
        movedTo = (end.pages, end.detail)
        if same, leaving.isEmpty { return place(at: progress) }
        if end.detail != nil, detailStart == nil { openedAt = ProcessInfo.processInfo.systemUptime }
        moves += 1
        let move = moves
        guard moving, view.window != nil, canvas.bounds.width > 0 else { return arrive(move) }
        from = start
        detailFrom = detailStart ?? Pose(frame: .zero, card: 1, alpha: 0)
        began = CACurrentMediaTime()
        place(at: 0)
        canvas.layoutSubtreeIfNeeded()
        if link == nil {
            let new = canvas.displayLink(target: Ticker(self), selector: #selector(Ticker.tick))
            new.add(to: .main, forMode: .common)
            link = new
        }
        // A window that isn't on screen gets no frames: the move still ends.
        Deferred.after(Self.duration + 0.2, DispatchWorkItem { [weak self] in self?.arrive(move) })
    }

    /// A link keeps its target: this one lets the view go when its window closes in the middle of a move.
    private final class Ticker: NSObject {
        weak var pages: ListPagesViewController?
        init(_ pages: ListPagesViewController) { self.pages = pages }
        @objc @MainActor func tick(_ link: CADisplayLink) {
            guard let pages else { return link.invalidate() }
            let t = CGFloat((link.targetTimestamp - pages.began) / ListPagesViewController.duration)
            guard t < 1 else { return pages.arrive(pages.moves) }
            pages.place(at: ListPagesViewController.ease(t))
            pages.canvas.layoutSubtreeIfNeeded()
        }
    }

    /// The end of a move, unless it has ended or another has begun since.
    private func arrive(_ move: Int) {
        guard moves == move, from != nil || progress == 1 else { return }
        link?.invalidate()
        link = nil
        from = nil
        detailFrom = nil
        leaving.forEach { $0.view.removeFromSuperview() }
        leaving = []
        if !several, detailInPages {
            detailInPages = false
            shownDetail = nil
            detailHost.isHidden = true
            onDetail?(false)
            view.superview?.layoutSubtreeIfNeeded()
        }
        place(at: 1)
        canvas.layoutSubtreeIfNeeded()
    }

    private func put(_ detail: TaskDetailViewController) {
        guard shownDetail !== detail || detail.view.superview !== detailHost else { return }
        shownDetail?.view.removeFromSuperview()
        shownDetail = detail
        detail.inPages = true
        detail.view.removeFromSuperview()
        detail.view.translatesAutoresizingMaskIntoConstraints = true
        detail.view.autoresizingMask = [.width, .height]
        detail.view.frame = detailHost.bounds
        detailHost.addSubview(detail.view)
    }

    /// The first list's details go back to the window's own pane.
    func releaseDetail() { firstDetail.inPages = false }

    // MARK: For the checks

    /// The open lists as they show, left to right: "Groceries 16+440", the details' place after theirs.
    var report: [String: Any] {
        ["lists": pages.map { $0.titleLabel.stringValue }, "active": activeTasks.titleLabel.stringValue, "rows": pages.map(\.rowLines),
         "frames": pages.map { $0.view.isHidden ? "hidden" : "\(Int($0.view.frame.minX))+\(Int($0.view.frame.width))" },
         "detail": detailHost.isHidden ? "" : "\(Int(detailHost.frame.minX))+\(Int(detailHost.frame.width))"]
    }

    /// The ground the cards lie on.
    final class Canvas: NSView {
        weak var controller: ListPagesViewController?
        /// The details lie under the lists, which slide off them, or over the one they cover.
        var detailOver = false {
            didSet {
                guard detailOver != oldValue, let host = controller?.detailHost else { return }
                // (Sorted, not taken out and put back: that would end what's being typed.)
                let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(host).toOpaque())
                let front: @convention(c) (NSView, NSView, UnsafeMutableRawPointer?) -> ComparisonResult = { a, b, host in
                    let a = Unmanaged.passUnretained(a).toOpaque() == host, b = Unmanaged.passUnretained(b).toOpaque() == host
                    return a == b ? .orderedSame : a ? .orderedDescending : .orderedAscending
                }
                let back: @convention(c) (NSView, NSView, UnsafeMutableRawPointer?) -> ComparisonResult = { a, b, host in
                    let a = Unmanaged.passUnretained(a).toOpaque() == host, b = Unmanaged.passUnretained(b).toOpaque() == host
                    return a == b ? .orderedSame : a ? .orderedAscending : .orderedDescending
                }
                sortSubviews(detailOver ? front : back, context: context)
            }
        }
        var ground: NSColor = .clear { didSet { if ground != oldValue { needsDisplay = true } } }
        override var isFlipped: Bool { true }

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
            let inside = superview.map { convert(point, from: $0) } ?? point
            // The edge of a list the details cover: a click there closes them.
            if detailOver, NSApp.currentEvent?.type == .leftMouseDown, bounds.contains(inside), !controller.detailHost.frame.contains(inside) { return self }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let controller else { return super.mouseDown(with: event) }
            if event.clickCount == 2, let id = controller.model.activePage.selectedTaskIDs.first {
                (NSApp.delegate as? AppDelegate)?.openDetailWindow(taskID: id)
                return
            }
            // The ground between the cards: nothing stays selected.
            for page in controller.model.pages { page.selectedTaskIDs = [] }
        }
    }
}

extension CGFloat {
    /// The nearest whole pixel, on a screen with `scale` pixels to a point.
    func onPixel(_ scale: CGFloat) -> CGFloat { (self * scale).rounded() / scale }
}
