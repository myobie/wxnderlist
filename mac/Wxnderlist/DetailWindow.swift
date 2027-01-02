import AppKit
import WxCore

/// An item's detail as a window of its own (double-click a row). Its own model
/// keeps the item selected, so the window draws that item from the store like
/// the pane does, and closes if the item goes away.
final class DetailWindowController: NSWindowController, NSWindowDelegate {
    let model: AppModel
    let taskID: String
    let detail: TaskDetailViewController

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        detail = TaskDetailViewController(model: model)
        detail.fillsWindow = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        // The item's title is the card's heading: the title bar doesn't repeat it
        // (the Window menu still names the window by it).
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = model.task(taskID)?.title ?? ""
        window.contentViewController = detail
        window.setContentSize(NSSize(width: 420, height: 640))
        window.center()
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .storeDidChange, object: model)
        changed()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func changed() {
        guard let task = model.task(taskID) else { return close() }
        if window?.title != task.title { window?.title = task.title }
        // The to-do fills the window (no card): the window is the card's colour.
        window?.backgroundColor = model.palette.bgRaised
    }
}

/// A list's chat as a window of its own: pulled out by its header, a double-click on the list's people, or the list's menu.
/// Its own model keeps the chat open, so the window draws it from the store as the list does (FloatingChatView, as large as
/// the window), and closes if the list, or its chat, goes away.
final class ChatWindowController: NSWindowController, NSWindowDelegate {
    let model: AppModel
    let listID: String
    let floating: FloatingChatView
    var chat: ListChatView { floating.chat }
    /// A to-do in a message opens where the lists are.
    var openTask: ((TaskRecord) -> Void)? {
        get { chat.openTask }
        set { chat.openTask = newValue }
    }

    /// `card`: one that may be pulled out. The window gets ready for that, step by step, and is its list's only once it takes
    /// over (`isListsWindow`).
    init(model: AppModel, listID: String, from card: FloatingChatView? = nil) {
        self.model = model
        self.listID = listID
        model.selection = .list(listID)
        model.chatOpen = true
        floating = FloatingChatView(model: model, fillsWindow: true)
        let size = card.map { FloatingChat.window(pulled: $0.shape.frame).size } ?? FloatingChat.windowSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        // The chat's header has the list's name: only the Window menu names the window by it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // (Empty: it makes the title bar as high as the chat's header, as in the lists' window.)
        window.toolbar = NSToolbar(identifier: "Chat")
        window.toolbarStyle = .unified
        super.init(window: window)
        chat.isLookedAt = { [weak self] in self?.isLookedAt == true }
        floating.frame = NSRect(origin: .zero, size: size)
        window.contentView = floating
        window.setContentSize(size)
        window.minSize = NSSize(width: FloatingChat.leastWindow, height: FloatingChat.leastWindow)
        // You can write at once.
        window.initialFirstResponder = chat.field
        floating.onLights = { [weak self] in self?.drawLights($0) }
        window.delegate = self
        for name in [Notification.Name.storeDidChange, .taskSelectionDidChange] { NotificationCenter.default.addObserver(self, selector: #selector(modelChanged), name: name, object: model) }
        guard let card else {
            isListsWindow(true)
            changed()
            placeLights()
            return
        }
        self.card = card
        if let lists = card.window { NotificationCenter.default.addObserver(self, selector: #selector(cardsWindowCloses), name: NSWindow.willCloseNotification, object: lists) }
        window.isExcludedFromWindowsMenu = true
        chat.speaks = { [weak self] in self?.isOpen == true }
        chat.frame = floating.bounds
        chat.isHidden = false
        let pane = (try? model.store.chatPane(list: listID)) ?? nil
        for count in stride(from: 3, to: pane?.messages.count ?? 0, by: 3) { steps.append { [weak self] in if let pane { self?.prepare(pane, last: count) } } }
        steps += [{ [weak self] in if let pane { self?.prepare(pane, last: .max) } }] + last
        goOn()
    }

    // MARK: Made ahead

    /// The card it's for.
    private(set) weak var card: FloatingChatView?
    /// What's left to do until it's ready, each less than a frame.
    private(set) var steps: [() -> Void] = []
    private var last: [() -> Void] {
        [{ [weak self] in self?.changed() },
         { [weak self] in self?.placeLights() },
         { [weak self] in if let self, let card { floating.arrive(from: card) } },
         { [weak self] in self?.window?.displayIfNeeded() }]
    }

    private func prepare(_ pane: ChatPane, last count: Int) {
        chat.prepare(pane, last: count)
        chat.displayIfNeeded()
    }

    private func goOn() {
        guard !steps.isEmpty else { return }
        Deferred.after(0.02, DispatchWorkItem { [weak self] in
            guard let self, !steps.isEmpty else { return }
            steps.removeFirst()()
            if steps.isEmpty, again { cardChanged() } else { goOn() }
        })
    }

    /// All that's left at once: it's wanted now.
    func finish() {
        while !steps.isEmpty { steps.removeFirst()() }
        if again { changed() }
        again = false
    }
    private var again = false

    /// Nobody can pull the card out any more. (Once it's pulled out, its window stays.)
    @objc private func cardsWindowCloses() { if !isOpen { close() } }

    /// The card came to rest again: nothing to do, unless it's another size.
    func cardRests() {
        if let card, window?.frame.size != FloatingChat.window(pulled: card.shape.frame).size { cardChanged() }
    }

    /// The card is another size, or says something else.
    func cardChanged() {
        guard !isOpen, let card else { return }
        again = !steps.isEmpty
        guard !again else { return }
        let size = FloatingChat.window(pulled: card.shape.frame).size
        if window?.frame.size != size { steps.append { [weak self] in self?.window?.setContentSize(size) } }
        steps += last
        goOn()
    }

    private var isOpen = false
    /// It's the window of its list's chat, or isn't any more.
    func isListsWindow(_ now: Bool) {
        guard now != isOpen else { return }
        isOpen = now
        window?.isExcludedFromWindowsMenu = !now
        model.setChatWindow(now ? self : nil, for: listID)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// It shows, at least in part (not behind other windows, nor in the Dock). (The checks answer for it: they open no window.)
    var isSeen: Bool { seen() }
    lazy var seen: () -> Bool = { [weak self] in self?.window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } == true }
    /// What comes in is read.
    var isLookedAt: Bool { NSApp.isActive && isSeen }

    @objc private func modelChanged() { if isOpen { changed() } else { cardChanged() } }

    func changed() {
        guard model.openChat == listID, let list = model.list(listID) else { return close() }
        if window?.title != list.displayName { window?.title = list.displayName }
        // The chat fills the window: the window is its colour.
        window?.backgroundColor = model.palette.floating.bgRaised
        var shown = FloatingChatView.Shown(listID: listID, faces: model.chatFaces(listID))
        shown.open = true
        shown.bare = (try? model.store.messages(inList: listID).isEmpty) == true
        floating.draw(shown, animated: false)
    }

    // MARK: Where it is

    /// Where you left it, or beside the lists.
    func place(beside lists: NSWindow?) {
        let screens = ([lists?.screen].compactMap { $0 } + NSScreen.screens).map(\.visibleFrame)
        let others = model.openChatWindows.filter { $0 !== self && $0.window?.isVisible == true }.compactMap { $0.window?.frame }
        window?.setFrame(FloatingChat.window(kept: model.chatWindowFrame, lists: lists?.frame, screens: screens, taken: others), display: false)
    }

    /// In the place of a card that was pulled out, which goes on here: as far scrolled, with the caret where it was.
    func take(_ card: FloatingChatView, card frame: NSRect) {
        finish()
        window?.animationBehavior = .none
        window?.setFrame(FloatingChat.window(pulled: frame), display: false)
        floating.arrive(from: card)
        window?.displayIfNeeded()
    }

    private var follows: Any?, held: (pointer: NSPoint, frame: NSRect)?

    /// The same drag goes on with the window. (Its events still go to the window it began in.)
    func follow(from pointer: NSPoint) {
        guard let window else { return }
        held = (pointer, window.frame)
        follows = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.follow(event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation, ends: event.type == .leftMouseUp)
            }
            return event
        }
    }

    func follow(_ pointer: NSPoint, ends: Bool) {
        guard let held, let window else { return }
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }?.visibleFrame
        window.setFrameOrigin(FloatingChat.window(held.frame, movedBy: pointer.x - held.pointer.x, pointer.y - held.pointer.y, screen: screen).origin)
        if ends { letGo() }
    }

    private func letGo() {
        held = nil
        follows.map(NSEvent.removeMonitor)
        follows = nil
        window?.animationBehavior = .default
        keep()
    }

    private func keep() {
        guard held == nil, let window, window.isVisible, !window.isMiniaturized, !window.styleMask.contains(.fullScreen) else { return }
        model.chatWindowFrame = window.frame
    }

    /// To the front, out of the Dock too.
    func comeForward() { forward() }
    lazy var forward: () -> Void = { [weak self] in
        if self?.window?.isMiniaturized == true { self?.window?.deminiaturize(nil) }
        self?.showWindow(nil)
    }

    // MARK: The window's own buttons

    private var lights: [NSButton] { [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) } }
    private func drawLights(_ much: Double) { for b in lights where b.alphaValue != much { b.alphaValue = much } }

    /// The faces begin after them, and are as high as they are. (In full screen there are none.)
    private func placeLights() {
        guard let window, let last = lights.last, !window.styleMask.contains(.fullScreen) else { return floating.lights = .zero }
        let at = floating.convert(last.bounds, from: last)
        floating.lights = NSSize(width: max(0, at.maxX + FloatingChat.afterLights - FloatingChat.mac.inside), height: at.midY - FloatingChat.mac.header / 2)
    }

    // MARK: NSWindowDelegate

    func windowDidChangeOcclusionState(_ notification: Notification) {
        chat.redraw()
        NotificationCenter.default.post(name: AppModel.chatWindowsDidChange, object: nil)
    }
    func windowDidMiniaturize(_ notification: Notification) { NotificationCenter.default.post(name: AppModel.chatWindowsDidChange, object: nil) }
    func windowDidDeminiaturize(_ notification: Notification) { NotificationCenter.default.post(name: AppModel.chatWindowsDidChange, object: nil) }
    func windowDidMove(_ notification: Notification) { keep() }
    func windowDidResize(_ notification: Notification) { placeLights() }
    func windowDidEndLiveResize(_ notification: Notification) { keep() }
    func windowDidEnterFullScreen(_ notification: Notification) { placeLights() }
    func windowDidExitFullScreen(_ notification: Notification) { placeLights() }
    func windowWillClose(_ notification: Notification) {
        letGo()
        steps = []
        isListsWindow(false)
    }
}
