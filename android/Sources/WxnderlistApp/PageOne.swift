import Foundation
import Observation
import SwiftUI
import WxCore
#if SKIP
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
#endif

/// The page in the to-do: one text field, with a link's or file's menu and a photo full screen.
struct PageOneView: View {
    let session: Session
    /// Each new value: an untitled subtask at the end (the to-do's + menu).
    var subtaskRequest = 0
    /// Link, Photo or File chosen from the "/" menu: the to-do opens its picker.
    var chose: (PageSlashItem) -> Void = { _ in }
    /// The page while the caret is in a bullet or numbered item (else nil): the to-do shows Outdent and Indent.
    var inList: (PageOne?) -> Void = { _ in }
    @State var page: PageOne
    /// A link's address or name being changed.
    @State var editing: Editing?

    init(session: Session, taskID: String, subtaskRequest: Int = 0, inList: @escaping (PageOne?) -> Void = { _ in }, chose: @escaping (PageSlashItem) -> Void = { _ in }) {
        self.session = session
        self.subtaskRequest = subtaskRequest
        self.chose = chose
        self.inList = inList
        _page = State(initialValue: PageOne(session: session, taskID: taskID))
    }

    var body: some View {
        // Read here so a change to the store reaches onChange below.
        let _ = session.version
        let _ = page.drawn
        let _ = page.styled
        let _ = page.photos
        let colors = session.colors
        let palette = [colors.fgPrimary, colors.fgSecondary, colors.fgTertiary, colors.solidBase, colors.borderBase, colors.fillBase, colors.onSolid, colors.link].joined(separator: "|")
        VStack(alignment: .leading, spacing: 6) {
            PageEditorView(page: page, palette: palette)
            // The "/" menu, under the page as on the iPhone (its items: WxCore PageSlashItem).
            if let command = page.slash {
                SlashMenu(session: session, items: PageSlashItem.matching(command.query)) { item in
                    page.chooseSlash(item)
                    if item.shortcut == nil { chose(item) }
                }
            }
        }
            .onChange(of: subtaskRequest) { _, _ in page.subtaskAtEnd() }
            .onChange(of: session.version) { _, _ in page.storeChanged() }
            .onChange(of: page.inItem) { _, now in inList(now ? page : nil) }
            .onDisappear { page.flush(); inList(nil) }
            .confirmationDialog(menuTitle, isPresented: Binding(get: { page.menu != nil }, set: { if !$0 { page.menu = nil } })) {
                if let line = page.menu { menuItems(line) }
            }
            .sheet(item: $editing) { e in
                NameSheet(title: e.title, initial: e.text, placeholder: e.what == .linkTitle ? "Name" : "Address") {
                    if e.what == .linkTitle { session.renameLink(e.id, $0) } else { session.editLinkAddress(e.id, $0) }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { page.viewing != nil }, set: { if !$0 { page.viewing = nil } })) {
                if let file = page.viewing {
                    FileViewer(session: session, file: file)
                }
            }
    }

    var menuTitle: String {
        guard let line = page.menu else { return "" }
        return page.link(line)?.title ?? page.link(line)?.url ?? page.file(line)?.name ?? ""
    }

    @ViewBuilder func menuItems(_ line: Int) -> some View {
        Button("Open") { page.open(line) }
        if let link = page.link(line) {
            Button("Copy Address") { UIPasteboard.general.string = link.url }
            Button("Edit Address…") { editing = Editing(id: link.id, title: "Edit Address", text: link.url, what: .linkAddress) }
            Button("Rename…") { editing = Editing(id: link.id, title: "Rename Link", text: link.title ?? "", what: .linkTitle) }
        }
        if page.step(line, up: true) { Button("Move Up") { page.move(line, up: true) } }
        if page.step(line, up: false) { Button("Move Down") { page.move(line, up: false) } }
        Button("Delete", role: .destructive) { page.delete(line) }
    }
}

/// The "/" menu's choices, each with the iPhone's icon.
struct SlashMenu: View {
    let session: Session
    let items: [PageSlashItem]
    let choose: (PageSlashItem) -> Void

    var body: some View {
        let colors = session.colors
        VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text("No matches").foregroundStyle(Color(css: colors.fgSecondary)).padding(10)
            }
            ForEach(items, id: \.self) { item in
                Button { choose(item) } label: {
                    HStack(spacing: 10) {
                        WxImage(item.symbol, size: 24).foregroundStyle(Color(css: colors.fgSecondary))
                        Text(item.title).foregroundStyle(Color(css: colors.fgPrimary))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                }
                .buttonStyle(.plain)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(css: colors.bgBase)))
    }
}

/// The Kotlin page field (`Skip/WxPageEditor.kt`), drawn from the page's lines.
struct PageEditorView: View {
    let page: PageOne
    let palette: String

    var body: some View {
        #if os(Android)
        ComposeView {
            PageEditorComposer(text: page.text, kinds: page.kinds, levels: page.levels, looks: page.looks, labels: page.labels, photos: page.photoPaths, drawn: page.drawn,
                               caret: page.caretAt, caretEnd: page.caretEnd, focusAsks: page.focusAsks, palette: palette, edit: { a, b, put, back in page.edit(a, b, put, back: back) },
                               place: { a, b, step in page.place(a, b, step: step) },
                               tap: { line, spot in spot > 1 ? page.openAddress(at: spot - 2) : page.tap(line, more: spot == 1) })
        }
        #else
        Text(page.text)
        #endif
    }
}

#if SKIP
struct PageEditorComposer: ContentComposer {
    let text: String
    let kinds: String
    let levels: String
    let looks: String
    let labels: String
    let photos: String
    let drawn: Int
    let caret: Int
    let caretEnd: Int
    let focusAsks: Int
    let palette: String
    let edit: (Int, Int, String, Bool) -> String
    let place: (Int, Int, Int) -> Bool
    let tap: (Int, Int) -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(text: String, kinds: String, levels: String, looks: String, labels: String, photos: String, drawn: Int, caret: Int, caretEnd: Int, focusAsks: Int, palette: String,
         edit: @escaping (Int, Int, String, Bool) -> String, place: @escaping (Int, Int, Int) -> Bool, tap: @escaping (Int, Int) -> Void) {
        self.text = text
        self.kinds = kinds
        self.levels = levels
        self.looks = looks
        self.labels = labels
        self.photos = photos
        self.drawn = drawn
        self.caret = caret
        self.caretEnd = caretEnd
        self.focusAsks = focusAsks
        self.palette = palette
        self.edit = edit
        self.place = place
        self.tap = tap
    }

    @Composable func Compose(context: ComposeContext) {
        WxPageEditor(text, kinds, levels, looks, labels, photos, drawn, caret, caretEnd, focusAsks, palette, edit, place, tap, context.modifier.fillMaxWidth())
    }
}
#endif

/// A to-do's page edited as one text field (`Skip/WxPageEditor.kt`): its lines, the page's rules for
/// each change (WxCore `PageFlat`), and what's written (WxCore `PageOneWrites`), after a pause and
/// when the page is left. The field keeps its own text: a key typed doesn't draw anything again here.
@MainActor @Observable final class PageOne {
    let session: Session
    let taskID: String
    /// Counts the times the page drew again from elsewhere (the store, a tick, a delete): the field
    /// then shows `text`.
    private(set) var drawn = 0
    /// Counts the changes the page's rules made to what was typed: the field already shows them (the
    /// answer to `edit`), and only the lines' kinds draw again. (Taking `text` then could take it from
    /// before a key typed since, and lose that key.)
    private(set) var styled = 0
    /// Downloaded photos: file id → path.
    private(set) var photos: [String: String] = [:]
    /// A link's or file's menu, open (its line).
    var menu: Int?
    /// A photo open full screen.
    var viewing: FileRecord?
    /// The "/" command the caret ends (WxCore PageSlashLines): the menu under the page shows.
    private(set) var slash: PageSlashCommand?
    /// Where the field puts its caret when the page draws again (-1: where it was).
    private(set) var caretAt = -1
    /// The end of a selection put with it (else the same place).
    private(set) var caretEnd = -1
    /// The caret is in a bullet or numbered item.
    private(set) var inItem = false
    /// What the field has selected, as places in `PageFlat`'s run.
    @ObservationIgnored private var selection = NSRange(location: 0, length: 0)
    /// Counts the times the page asked for the keyboard (the + menu's Subtask).
    private(set) var focusAsks = 0

    @ObservationIgnored private(set) var lines: [PageKeys.Line] = []
    /// The lines last written: the next write is what changed since.
    @ObservationIgnored private var written: [PageKeys.Line] = []
    @ObservationIgnored private var base: PageBase?
    @ObservationIgnored private var links: [String: String] = [:]
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var chain: Task<Void, Never>?
    @ObservationIgnored private var saves = 0
    /// Ids for the blocks of rows no block places yet, by the row's key.
    @ObservationIgnored private var placeIDs: [String: String] = [:]
    /// The empty line after a page that ends with a subtask, divider, link or file (not written while empty).
    @ObservationIgnored let trailingID = UUIDv7.generate()

    init(session: Session, taskID: String) {
        self.session = session
        self.taskID = taskID
        read()
    }

    /// Without a file item's own file: it shows above the page (`ItemPreview`).
    var children: PageChildren {
        let own = session.task(taskID).flatMap { (try? session.store.ownFile(of: $0)) ?? nil }
        return ((try? session.store.pageChildren(forTask: taskID)) ?? PageChildren()).hiding(Set([own?.id.lowercased()].compactMap { $0 }))
    }

    // MARK: What the field shows

    var text: String { PageField.string(lines) }

    /// How deep each line's item is, a digit a line.
    var levels: String { PageField.levels(lines) }

    /// A letter per line (`WxPageEditor`'s kinds).
    var kinds: String {
        let files = Dictionary(children.files.map { ($0.id.lowercased(), $0) }) { a, _ in a }
        return String(lines.map { line -> Character in
            switch line.kind {
            case .text:
                switch line.style {
                case .heading: "h"
                case .subheading: "H"
                case .bullet: "b"
                case .number: "n"
                case .quote: "q"
                case nil: "t"
                }
            case .subtask: line.done ? "S" : "s"
            case .divider: "d"
            case .link: "l"
            case .file: (files[line.ref?.lowercased() ?? ""]?.contentType.hasPrefix("image/") ?? false) ? "p" : "f"
            case .note: "f"
            }
        })
    }

    /// Bold, italic, code and addresses in the words (WxCore PageFlat.looks).
    var looks: String { PageField.looks(lines) }

    /// Per line: a link's title and address, a file's name and size.
    var labels: String {
        let c = children
        let links = Dictionary(c.links.map { ($0.id.lowercased(), $0) }) { a, _ in a }
        let files = Dictionary(c.files.map { ($0.id.lowercased(), $0) }) { a, _ in a }
        return lines.map { line -> String in
            let ref = line.ref?.lowercased() ?? ""
            switch line.kind {
            case .link:
                guard let link = links[ref] else { return "Link" }
                let host = URL(string: link.url)?.host ?? link.url
                return (link.title?.isEmpty == false ? link.title! : host) + "\u{1E}" + link.url
            case .file:
                guard let file = files[ref] else { return "File" }
                let size = file.state == "pending" ? "Uploading…" : ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file)
                return "\(file.name)\u{1E}\(size)"
            default:
                return ""
            }
        }.joined(separator: "\u{1F}")
    }

    var photoPaths: String {
        lines.map { line in line.kind == .file ? photos[line.ref?.lowercased() ?? ""] ?? "" : "" }.joined(separator: "\u{1F}")
    }

    // MARK: Reading the store

    private func stored() -> (base: PageBase?, lines: [PageKeys.Line]) {
        let page = (try? session.store.page(forTask: taskID)) ?? nil
        let base = page.map { PageBase(pageID: $0.id, body: $0.body) }
        let blocks = base?.blocks ?? []
        let c = children
        return (base, PageKeys.lines(blocks + unplaced(in: blocks, c), c))
    }

    /// Rows no block places yet (a file just attached, a subtask added elsewhere): at the page's end,
    /// as the iPhone draws them, each with the same block id every time. Writing the page places them.
    private func unplaced(in blocks: [PageBlock], _ children: PageChildren) -> [PageBlock] {
        let placed = Set(blocks.compactMap { b in b.ref.map { "\(b.kind.rawValue):\($0.lowercased())" } })
        return children.ordered.filter { !placed.contains($0.key) }.map { child in
            let id = placeIDs[child.key] ?? UUIDv7.generate()
            placeIDs[child.key] = id
            return PageBlock.child(child.kind, ref: child.id, id: id)
        }
    }

    private func read() {
        let s = stored()
        base = s.base
        written = s.lines
        lines = withTrailing(s.lines)
        fetchPhotos()
    }

    /// The store changed: the page draws from it, unless something typed here isn't written yet. Only a
    /// change from what was written here draws (a subtask waiting for its title isn't written, and stays).
    func storeChanged() {
        fetchPhotos()
        guard !dirty, saves == 0 else { return }
        let s = stored()
        base = s.base
        guard s.lines != written else { return }
        written = s.lines
        lines = withTrailing(s.lines)
        redraw()
    }

    private func withTrailing(_ lines: [PageKeys.Line]) -> [PageKeys.Line] {
        guard let last = lines.last, last.isWriting else { return lines + [.text("", block: trailingID)] }
        return lines
    }

    private func withoutTrailing(_ lines: [PageKeys.Line]) -> [PageKeys.Line] {
        guard let last = lines.last, last.block == trailingID, last.text.isEmpty, last.style == nil else { return lines }
        return Array(lines.dropLast())
    }

    private func fetchPhotos() {
        for file in children.files where file.contentType.hasPrefix("image/") && file.state == "ready" && photos[file.id.lowercased()] == nil {
            let engine = session.engine
            Task { @MainActor [weak self] in
                guard let url = try? await FileCache.shared.file(file, engine: engine) else { return }
                self?.photos[file.id.lowercased()] = url.path
            }
        }
    }

    // MARK: Changes

    /// The field's change: `start..<end` of the text became `put` (`back`: it was Backspace).
    /// "" when the field's own change is what the page makes; else "caret\u{1}text" to show instead.
    /// Then "\u{2}" and the looks, when there are any (`looks`).
    func edit(_ start: Int, _ end: Int, _ put: String, back: Bool) -> String {
        let old = lines
        let e = PageField.edit(start, end, put, back: back, in: old)
        let next = withTrailing(e.state.lines)
        lines = next
        // Set only when it changes: a key typed draws nothing again here.
        if caretAt != -1 { caretAt = -1 }
        let found = PageSlashLines.find(in: next, caret: e.state.caret).map { PageSlashCommand(line: $0.line, query: $0.query) }
        if found != slash { slash = found }
        // The keyboard capitalizes a line's first letter: "Https://…" is written "https://…".
        links.merge(e.links.mapValues(Self.lowercasingScheme)) { _, new in new }
        dirty = true
        scheduleSave()
        let looks = PageField.looks(next)
        let after = looks.isEmpty ? "" : "\u{2}" + looks
        if e.plain && next.count == e.state.lines.count { return after }
        styled += 1
        // Its own text again only where the rules made it other than what was typed (WxCore PageField).
        if PageField.keeps(start, end, put, from: old, to: next, caret: e.state.caret) { return after }
        return "\(PageField.place(PageFlat.index(of: e.state.caret, in: next), in: next))\u{1}\(PageField.string(next))" + after
    }

    /// The page drawn again from `lines`, the caret where it was (or at `caret`, a place in `PageFlat`'s run).
    private func redraw(caret: Int = -1, end: Int = -1) {
        caretAt = caret < 0 ? caret : PageField.place(caret, in: lines)
        caretEnd = end < 0 ? caretAt : max(caretAt, PageField.place(end, in: lines))
        drawn += 1
    }

    /// The field's selection (`step` 0; `start` -1: it lost the keyboard), or Tab (1) and ⇧Tab (-1)
    /// on it. True: the key was the page's.
    func place(_ start: Int, _ end: Int, step: Int) -> Bool {
        if start >= 0 {
            let from = PageField.flat(start, in: lines)
            selection = NSRange(location: from, length: max(0, PageField.flat(end, in: lines) - from))
        }
        let line = PageFlat.caret(at: PageField.flat(max(0, start), in: lines), in: lines).line
        let now = start >= 0 && lines.indices.contains(line) && PageText.nests(lines[line].style)
        if inItem != now { inItem = now }
        return step != 0 && indent(step)
    }

    /// The items in the selection a level deeper (1) or less (-1).
    func indent(_ step: Int) -> Bool {
        let state = PageKeys.State(lines: lines, caret: PageKeys.Caret(line: 0, offset: 0))
        guard let done = PageFlat.indent(selection, by: step, in: state) else { return false }
        selection = done.range
        guard done.edit.state.lines != lines else { return true }
        lines = withTrailing(done.edit.state.lines)
        dirty = true
        redraw(caret: done.range.location, end: NSMaxRange(done.range))
        scheduleSave()
        return true
    }

    /// A choice from the "/" menu: the line becomes it (WxCore PageSlashLines). Link, Photo and
    /// File are the to-do's to open.
    func chooseSlash(_ item: PageSlashItem) {
        guard let command = slash else { return }
        slash = nil
        apply(PageSlashLines.choose(item, line: command.line, in: lines))
    }

    /// The + menu's Subtask: an untitled subtask at the end of the page, the caret in it.
    func subtaskAtEnd() {
        var all = lines
        if let last = all.last, last.isWriting, last.text.isEmpty, last.style == nil {} else {
            all.append(.text("", block: UUIDv7.generate()))
        }
        apply(PageSlashLines.choose(.subtask, line: all.count - 1, in: all))
        focusAsks += 1
    }

    private func apply(_ state: PageKeys.State) {
        lines = withTrailing(state.lines)
        dirty = true
        redraw(caret: PageFlat.index(of: state.caret, in: lines))
        scheduleSave()
    }

    static func lowercasingScheme(_ url: String) -> String {
        guard let colon = url.range(of: "://") else { return url }
        return url[..<colon.lowerBound].lowercased() + url[colon.lowerBound...]
    }

    /// A tap on a subtask's box (ticks it) or on a link or file (`more`: its ⋯).
    func tap(_ line: Int, more: Bool) {
        guard line >= 0, line < lines.count else { return }
        let l = lines[line]
        switch l.kind {
        case .subtask:
            lines[line].done.toggle()
            if lines[line].done { session.playCompletionSound() }
            dirty = true
            redraw()
            flush()
        case .link, .file:
            if more { menu = line; return }
            open(line)
        default:
            break
        }
    }

    func link(_ line: Int) -> LinkRecord? {
        guard line < lines.count, lines[line].kind == .link, let ref = lines[line].ref?.lowercased() else { return nil }
        return children.links.first { $0.id.lowercased() == ref }
    }

    func file(_ line: Int) -> FileRecord? {
        guard line < lines.count, lines[line].kind == .file, let ref = lines[line].ref?.lowercased() else { return nil }
        return children.files.first { $0.id.lowercased() == ref }
    }

    /// A tap on an address in the words.
    func openAddress(at index: Int) {
        if let url = PageFlat.address(at: PageField.flat(index, in: lines), in: lines) { session.openAddress(url.absoluteString) }
    }

    func open(_ line: Int) {
        if let link = link(line), let url = URL(string: link.url) {
            session.openAddress(url.absoluteString)
        } else if let file = file(line) {
            viewing = file
        }
    }

    /// Takes a line off the page (its row goes too).
    func delete(_ line: Int) {
        guard line < lines.count else { return }
        lines.remove(at: line)
        lines = withTrailing(lines)
        dirty = true
        redraw()
        flush()
    }

    /// Move Up and Move Down (WxCore PageText.step), on the page as written.
    func step(_ line: Int, up: Bool) -> Bool {
        guard line < lines.count else { return false }
        return session.pageStep(taskID, block: lines[line].block, up: up) != nil
    }

    func move(_ line: Int, up: Bool) {
        guard line < lines.count else { return }
        flush()
        let block = lines[line].block
        let taskID = taskID
        enqueue { [weak self] engine in
            guard let store = self?.session.store, let page = (try? store.page(forTask: taskID)) ?? nil else { return }
            let blocks = page.blocks
            guard let move = PageText.step(block, up: up, in: blocks) else { return }
            _ = try await engine.editPage(taskID: taskID, [move])
        }
    }

    // MARK: Writing

    private func scheduleSave() {
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes what changed since the last write (one write at a time, in order).
    func flush() {
        pause?.cancel()
        pause = nil
        guard dirty else { return }
        dirty = false
        let old = written
        let new = withoutTrailing(lines)
        let known = Set(children.subtasks.map(\.id))
        let rows = PageOneWrites.between(old, new, base: base?.blocks ?? [], known: known)
        written = rows.written
        let links = self.links
        self.links = [:]
        let taskID = taskID
        guard !rows.isEmpty || !links.isEmpty else { return }
        enqueue { [weak self] engine in
            // The rows first: the page's blocks place them.
            for s in rows.made {
                _ = try await engine.addSubtask(to: taskID, title: s.title, completed: s.done, placement: s.placement, id: s.ref)
            }
            for (ref, url) in links {
                let made = try await engine.addLink(to: taskID, url: url, id: ref)
                Task { await engine.describeFromPage(made.id) }
            }
            // From what the write before this one wrote (read now, once it has finished).
            let from = self?.base
            let page = PageOneWrites.between(old, new, base: from?.blocks ?? [], known: known).page
            if !page.isEmpty {
                let next = try await engine.editPage(taskID: taskID, from: from, page)
                self?.base = next
            }
            for (id, title) in rows.titles { try await engine.renameSubtask(id, title: title) }
            for (id, done) in rows.done { try await engine.setSubtask(id, completed: done) }
            for row in rows.removed {
                switch row.kind {
                case .subtask: try await engine.deleteSubtask(row.ref)
                case .file: try await engine.deleteFile(row.ref)
                case .link: try await engine.deleteLink(row.ref)
                default: break
                }
            }
        }
    }

    private func enqueue(_ work: @escaping @MainActor (SyncEngine) async throws -> Void) {
        let previous = chain
        let engine = session.engine, coordinator = session.coordinator
        saves += 1
        chain = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await work(engine)
                await coordinator.nudge()
            } catch {
                // A failed write: the page draws from the store again.
                self?.dirty = false
                self?.links = [:]
            }
            self?.saves -= 1
            if self?.saves == 0 { self?.storeChanged() }
        }
    }
}

/// A "/" command in the page: its line, and what's typed after the "/".
struct PageSlashCommand: Equatable {
    let line: Int
    let query: String
}
