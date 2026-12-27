import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WxCore

/// The detail page on iPhone (how every item opens, whatever its kind): the item's page as
/// blocks (docs/architecture.md, ### page, "Writing on the page"). Writing is
/// a field per text block; subtasks, files, links and dividers are rows
/// in place, then the children no block places, then (when the page doesn't
/// end with writing) a field to write at the end.
///
/// Everything drawn comes from the store, or, while I'm editing, from my
/// draft of the page (`PageEditing`): my edits on the page as it was when
/// editing began, saved from there (`SyncEngine.editPage(taskID:from:_:)`), so
/// an edit made elsewhere meanwhile stays. When my edits are written the page
/// draws from the store again. Opening a to-do never writes anything.
///
/// Each block is an object: long-press it for its actions (a subtask by its box;
/// a tap on the box completes it). Nothing swipes, so a touch anywhere scrolls the page. Backspace at the start of the writing right
/// after a block selects it (a ring); Backspace again deletes it.
struct PageView: View, Equatable {
    @CurrentSession var session
    @Environment(\.openURL) var openURL
    let taskID: String
    /// Children drawn above the page instead (a file item's own file), by lowercase id.
    var hiding: Set<String> = []
    /// The / menu's Link, Photo and File: the detail's own (+ menu) pickers.
    var addLink: () -> Void = {}
    var addPhoto: () -> Void = {}
    var addFile: () -> Void = {}
    /// + ▸ Subtask: each new value starts an untitled subtask at the page's end, the caret in its title.
    var subtaskRequest = 0
    /// Each new value puts the caret at the end of the page's writing (a tap below the page).
    var writeRequest = 0
    /// My editing: the draft, the selected block, where the keyboard goes.
    @State private var editing = PageEditing()
    /// A link being renamed (its alert).
    @State private var renaming: LinkRecord?
    @State private var newTitle = ""
    /// A link whose address is being edited (its alert).
    @State private var editingAddress: LinkRecord?
    @State private var newAddress = ""
    /// A block being dragged (from a long press that moves), and where it would land.
    @State private var dragging: String?
    @State private var dropAt: PageDropAt?
    /// Where the text leaves room for tiles, dividers and boxes.
    @State private var layout = PageOneLayout()

    static let placeholder = String(localized: "Write something here")

    /// The same page when what it's given is (not the + menu's closures): the detail drawing
    /// again (a bubble showing, the keyboard) doesn't draw a long page again. What it reads
    /// from the store and its editing still redraw it.
    nonisolated static func == (a: PageView, b: PageView) -> Bool {
        a.taskID == b.taskID && a.hiding == b.hiding && a.subtaskRequest == b.subtaskRequest && a.writeRequest == b.writeRequest
    }

    var body: some View {
        let _ = session.version
        let _ = session.pagesVersion
        #if DEBUG
        let _ = Draws.count("page")
        #endif
        let swatch = session.swatch
        let stored = (try? session.store.page(forTask: taskID)) ?? nil
        let children = editing.drafted(((try? session.store.pageChildren(forTask: taskID)) ?? PageChildren()).hiding(hiding))
        let blocks = editing.draft ?? stored?.blocks ?? []
        let drawn = PageText.draw(blocks, children)
        let empty = PageText.showsHint(drawn)
        // The rows no block places are lines too (after the page), as the end's writing placed them.
        let lines = PageKeys.lines(blocks + editing.unplaced(in: blocks), children, titles: editing.titles)
        PageOneText(lines: lines, changes: editing.changes, children: children, showsHint: empty, swatch: swatch, editing: editing, layout: layout, chose: chose)
            .measured("page-text")
            // Drawn over the text, never part of its size; where things go changes only this (not
            // the page, which reads the store each time it draws).
            .overlay(alignment: .topLeading) {
                Observing {
                    ZStack(alignment: .topLeading) {
                        over(lines, children: children, blocks: blocks, swatch: swatch)
                    }
                }
            }
        .overlay(alignment: .topLeading) {
            Observing {
                if let dropAt, let r = layout.blocks[dropAt.rowID] {
                    Capsule().fill(swatch.link).frame(height: 3)
                        .padding(.leading, D.paragraphInset - 4)
                        .offset(y: dropAt.below ? r.maxY + 1 : r.minY - 4)
                        .allowsHitTesting(false)
                }
            }
        }
        .onDrop(of: [PageBlockItem.type], delegate: PageDrop(layout: layout, blocks: blocks, dragging: $dragging, dropAt: $dropAt) { id, before in
            editing.moveBlock(id, before: before)
        })
        .onAppear { editing.attach(taskID: taskID, session: session, hiding: hiding) }
        .onDisappear { editing.close() }
        .onChange(of: subtaskRequest) { editing.subtaskAtEnd() }
        .onChange(of: writeRequest) {
            // The end of the page's writing.
            editing.selected = nil
            editing.focus = PageFocus(id: PageEditing.endID, caret: .max)
        }
        .alert("Rename Link", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Save") {
                guard let id = renaming?.id else { return }
                let title = newTitle
                session.perform { try await $0.renameLink(id, title: title) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Edit Address", isPresented: Binding(get: { editingAddress != nil }, set: { if !$0 { editingAddress = nil } })) {
            TextField("Address", text: $newAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Save") {
                guard let link = editingAddress, newAddress != link.url else { return }
                let id = link.id, url = newAddress
                session.perform { engine in
                    try await engine.editLinkAddress(id, url: url)
                    await engine.describeFromPage(id)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// What's drawn over the text: tiles and dividers, subtasks' boxes, the / menu.
    @ViewBuilder func over(_ lines: [PageKeys.Line], children: PageChildren, blocks: [PageBlock], swatch: Swatch) -> some View {
        ForEach(lines.filter(\.isObject), id: \.block) { line in
            if let room = layout.objects[line.block] {
                object(line, children: children, room: room, swatch: swatch, blocks: blocks)
            }
        }
        ForEach(lines.filter { $0.kind == .subtask }, id: \.block) { line in
            if let room = layout.boxes[line.block] { box(line, room: room, swatch: swatch, blocks: blocks) }
        }
        #if DEBUG
        automation(children: children)
        #endif
        if let slash = editing.slash, let under = layout.slashLine {
            slashMenu(slash, swatch: swatch)
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: under.maxY + 4)
                .zIndex(1)
        }
    }

    /// A divider, link or file, drawn in the room the text leaves for it (its height measured
    /// back, so the room is as tall as it is).
    @ViewBuilder func object(_ line: PageKeys.Line, children: PageChildren, room: CGRect, swatch: Swatch, blocks: [PageBlock]) -> some View {
        let tile = layout.tiles[line.block]
        Group {
            if line.kind == .divider {
                divider(line.block, swatch: swatch)
            } else if let child = line.ref.flatMap({ children.child(line.kind, $0) }) {
                childRow(child, blockID: line.block, tileHeight: tile, swatch: swatch)
            } else {
                // Its row isn't here yet (made a moment ago).
                Color.clear.frame(height: 44)
            }
        }
        .frame(width: room.width)
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            if layout.inSelection.contains(line.block) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(swatch.link.opacity(0.2)).allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { layout.set(height: $0, for: line.block) }
        .modifier(PagePickup(id: blocks.contains { $0.id == line.block } ? line.block : nil, dragging: $dragging))
        .offset(x: room.minX, y: room.minY)
    }

    func divider(_ blockID: String, swatch: Swatch) -> some View {
        Group {
            // The colour system's pageRule (clear on every theme), as thick as on every client; 12 above and below.
            Rectangle().fill(swatch.pageRule).frame(height: D.dividerWeight)
                .frame(maxWidth: .infinity, minHeight: D.dividerWeight + 2 * D.dividerMargin)
                .contentShape(Rectangle())
        }
        .modifier(Ring(on: editing.selected == blockID, swatch: swatch))
        .contextMenu { LazyMenu {
            moveButtons(blockID)
            Button(role: .destructive) { editing.deleteBlock(blockID) } label: { Label("Delete", icon: "trash") }
        } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page-divider")
        .accessibilityValue(editing.selected == blockID ? "selected" : "")
    }

    /// A subtask as it's held or dragged: its box and its title, though only the box is pressed.
    func picked(_ line: PageKeys.Line, swatch: Swatch) -> some View {
        let font = PageStyle.font(nil, design: swatch.appearance.font.systemDesign)
        // As wide as the title, up to about the page's width.
        let width = min(280, ceil((line.text as NSString).size(withAttributes: [.font: font]).width) + 1)
        return HStack(alignment: .top, spacing: 12) {
            ThemeCheckbox(checked: line.done, swatch: swatch, side: D.subtaskBox)
            Text(line.text).font(Font(font))
                .foregroundStyle(line.done ? swatch.fgSecondary : swatch.fgPrimary)
                .lineLimit(3)
                .frame(width: width, alignment: .leading)
        }
        .padding(10)
        .fixedSize()
        .background(swatch.bgBase)
    }

    /// A subtask's box beside its title (a tap completes it), with its menu.
    func box(_ line: PageKeys.Line, room: CGRect, swatch: Swatch, blocks: [PageBlock]) -> some View {
        let ref = line.ref ?? ""
        let font = PageStyle.font(nil, design: swatch.appearance.font.systemDesign)
        return Button {
            // An untitled one isn't made yet: nothing to tick.
            guard !editing.pending.contains(ref.lowercased()) else { return }
            session.toggleSubtask(ref, completed: !line.done)
        } label: {
            ThemeCheckbox(checked: line.done, swatch: swatch, side: D.subtaskBox, start: session.actionStart(.check(ref)))
                // On the selection's colour an empty box can't be seen by its own.
                .overlay {
                    if layout.inSelection.contains(line.block), !line.done {
                        RoundedRectangle(cornerRadius: D.subtaskBox * 7 / 24, style: .continuous).strokeBorder(swatch.fgTertiary, lineWidth: 1)
                    }
                }
                .measured("subtask-box")
                // All of it takes the tap, the long press and the drag.
                .frame(width: D.touch, height: D.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(PagePickup(id: blocks.contains { $0.id == line.block } ? line.block : nil, dragging: $dragging) {
            picked(line, swatch: swatch)
        })
        .contextMenu(menuItems: { LazyMenu {
            Button { session.toggleSubtask(ref, completed: !line.done) } label: {
                line.done ? Label("Reopen", icon: "arrow.uturn.backward") : Label("Complete", icon: "checkmark")
            }
            Button { editing.focus = PageFocus(id: line.block, caret: .max) } label: { Label("Rename", icon: "pencil") }
            Button { session.perform { _ = try await $0.promoteSubtask(ref) } } label: { Label("Make a To-Do", icon: "arrow.up.left") }
            moveButtons(line.block)
            Button(role: .destructive) { editing.deleteBlock(line.block) } label: { Label("Delete", icon: "trash") }
        } }, preview: { picked(line, swatch: swatch) })
        .accessibilityLabel("Toggle \(line.text)")
        .accessibilityValue(line.done ? "checked" : "unchecked")
        .accessibilityIdentifier("page-block:" + line.text)
        .offset(x: room.minX - (D.touch - D.subtaskBox) / 2, y: room.minY + (font.lineHeight - D.touch) / 2)
    }

    #if DEBUG
    nonisolated static func described(_ line: PageKeys.Line, _ children: PageChildren) -> String? {
        switch line.kind {
        case .text:
            if line.text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            let style: String
            switch line.style {
            case .heading: style = "heading"
            case .subheading: style = "subheading"
            case .bullet: style = "bullet"
            case .number: style = "number"
            case .quote: style = "quote"
            case nil: style = "text"
            }
            return style + ":" + line.text
        case .subtask: return "subtask:" + (line.done ? "[x] " : "[ ] ") + line.text
        case .divider: return "divider"
        default:
            let child: PageChild? = line.ref.flatMap { children.child(line.kind, $0) }
            return "block:" + (child.map { name($0) } ?? "")
        }
    }

    nonisolated static func selectedName(_ line: PageKeys.Line, _ children: PageChildren) -> String {
        if line.kind == .divider { return "divider" }
        if line.kind == .subtask { return line.text }
        let child: PageChild? = line.ref.flatMap { children.child(line.kind, $0) }
        return child.map { name($0) } ?? ""
    }
    #endif

    #if DEBUG
    /// For automation (the touch tests): the page's lines as words ("text:…", "bullet:…",
    /// "subtask:[ ] …", "divider", "block:<name>") with the selected block, each line where it
    /// is ("page-line", its words as its label), and "page-end" after the last line's words.
    @ViewBuilder func automation(children: PageChildren) -> some View {
        // (What the text view shows now: typing doesn't draw the page again.)
        let lines = layout.lines
        let described = lines.compactMap { Self.described($0, children) }
        let selected = editing.selected.flatMap { id in lines.first { $0.block == id } }.map { Self.selectedName($0, children) } ?? ""
        if layout.hint {
            Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityIdentifier("page-hint")
        }
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("page-lines")
            .accessibilityValue(described.joined(separator: "\n") + "\nselected=" + selected)
        ForEach(Array(zip(lines.indices, layout.lineRects)), id: \.0) { i, r in
            if lines[i].isWriting || lines[i].kind == .subtask {
                Color.clear.frame(width: max(1, r.width), height: max(1, r.height))
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityIdentifier("page-line")
                    .accessibilityLabel(lines[i].text)
                    .measured(lines[i].kind == .subtask ? "subtask-title" : "page-line")
                    .offset(x: r.minX, y: r.minY)
            }
        }
        PageCaretProbe(layout: layout).frame(width: 1, height: 1).allowsHitTesting(false)
        Color.clear.frame(width: layout.endRect.width, height: layout.endRect.height)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("page-end")
            .accessibilityValue("\(layout.selection.location),\(layout.selection.length)")
            .offset(x: layout.endRect.minX, y: layout.endRect.minY)
    }
    #endif

    // MARK: - Writing

    /// The / menu: what the line can become, filtered by what's typed after the /.
    func slashMenu(_ slash: PageSlash, swatch: Swatch) -> some View {
        let items = PageSlash.items(matching: slash.query)
        return VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text("No matches").foregroundStyle(swatch.fgSecondary).padding(10)
            }
            ForEach(items, id: \.self) { item in
                Button {
                    choose(item)
                } label: {
                    Label(item.title, icon: item.symbol)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(swatch.fgPrimary)
                .accessibilityIdentifier("slash:" + item.title)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(swatch.bgBase))
        .padding(.leading, D.paragraphInset)
    }

    func choose(_ item: PageSlash.Item) { chose(editing.chooseSlash(item)) }

    /// After "/", the bar or the selection menu: Link, Photo and File open their pickers.
    func chose(_ item: PageSlash.Item) {
        switch item {
        case .link: addLink()
        case .photo: addPhoto()
        case .file: addFile()
        default: break
        }
    }

    // MARK: - Blocks

    /// Write Above, Move Up and Move Down in a block's menu (or hold a block and drag it:
    /// the menu opens, and moving turns it into a drag). Not for a row no
    /// block places yet, nor past the top or the bottom. In a LazyMenu: whether a block can move
    /// is worked out from the whole page, so not for each block each time the page draws.
    @ViewBuilder func moveButtons(_ blockID: String) -> some View {
        Button { editing.writeAbove(blockID) } label: { Label("Write Above", icon: "text.insert") }
        if editing.canStep(blockID, up: true) {
            Button { editing.stepBlock(blockID, up: true) } label: { Label("Move Up", icon: "arrow.up") }
        }
        if editing.canStep(blockID, up: false) {
            Button { editing.stepBlock(blockID, up: false) } label: { Label("Move Down", icon: "arrow.down") }
        }
    }

    /// A link's or file's tile (or row), with its menu.
    @ViewBuilder func childRow(_ child: PageChild, blockID: String, tileHeight: CGFloat?, swatch: Swatch) -> some View {
        let selected = editing.selected == blockID
        Group {
            switch child {
            case .subtask:
                // The page's text has its title, `box` its box.
                EmptyView()
            case .file(let f):
                Group {
                    FileTile(file: f, height: tileHeight ?? D.tileWide)
                }
                .contextMenu { LazyMenu {
                    moveButtons(blockID)
                    Button(role: .destructive) { editing.deleteBlock(blockID) } label: { Label("Delete", icon: "trash") }
                } }
            case .link(let link):
                Group {
                    if link.isWeb {
                        // A web page: its preview as a tile, its name under it.
                        LinkTile(address: link.url, name: link.label, height: tileHeight ?? D.tileWide)
                    } else {
                        AddressRow(link: link, swatch: swatch)
                    }
                }
                .contextMenu { LazyMenu {
                    Button { if let url = URL(string: link.url) { openURL(url) } } label: { Label("Open", icon: "safari") }
                    Button { UIPasteboard.general.string = link.url } label: { Label("Copy Address", icon: "doc.on.doc") }
                    Button { newAddress = link.url; editingAddress = link } label: { Label("Edit Address", icon: "link") }
                    Button { newTitle = link.title ?? ""; renaming = link } label: { Label("Rename", icon: "pencil") }
                    moveButtons(blockID)
                    Button(role: .destructive) { editing.deleteBlock(blockID) } label: { Label("Delete", icon: "trash") }
                } }
            }
        }
        .modifier(Ring(on: selected, swatch: swatch))
        // One element holding the row's own (its id and whether it's selected are the block's).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page-block:" + Self.name(child))
        .accessibilityValue(selected ? "selected" : "")
    }

    /// What a child is called (for automation and VoiceOver).
    nonisolated static func name(_ child: PageChild) -> String {
        switch child {
        case .subtask(let s): s.title
        case .file(let f): f.name
        case .link(let l): l.label
        }
    }

}

/// Where a dragged block would land: on this row's top half or bottom half.
struct PageDropAt: Equatable {
    let rowID: String
    let below: Bool
}

/// A page block being dragged, in its own type (PageBlockItem.type).
struct PageBlockItem: Codable, Transferable {
    /// Its own type, not text, or the page's text view would take the drop and type its id.
    static let type = UTType(exportedAs: "app.wxnderlist.page-block", conformingTo: .data)
    let id: String
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: PageBlockItem.type) }
}

/// A selected block's ring.
struct Ring: ViewModifier {
    let on: Bool
    let swatch: Swatch

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: D.rowRadius + 1, style: .continuous)
                .stroke(swatch.buttons, lineWidth: 2)
                .padding(-2)
                .opacity(on ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - The / menu

struct PageSlash: Equatable {
    /// The text block, where its "/" line starts (UTF-16), and what's typed after the /.
    let block: String
    let start: Int
    let query: String

    /// What the menu offers (WxCore, shared with Android).
    typealias Item = PageSlashItem

    /// What the keyboard's bar and the selection menu offer for the line the caret is in (not the
    /// divider: it takes the place of the line's words).
    static let barItems: [Item] = [.subtask, .heading, .subheading, .bullet, .number, .quote, .link, .photo, .file]

    static func items(matching query: String) -> [Item] { PageSlashItem.matching(query) }
}

// MARK: - Editing

struct PageFocus: Equatable {
    /// The field: a block's id, `PageEditing.endID`, or "child:…" for a row no block places.
    let id: String
    /// Where the caret goes (UTF-16).
    let caret: Int
}

/// My editing of a page: what's shown while I edit, and how it's written.
///
/// - The first change takes the page as stored as its base, and my draft
///   starts from it. Each change edits the draft; it's written after a pause
///   in typing, at once when a block is made or goes, and when a field is left.
/// - A save writes the edits from the base to the draft
///   (`PageText.edits(from:to:)`) from the base, so only what I changed is
///   written; the next goes on from what that one wrote. One at a time.
/// - Once everything is written (and nothing new typed), the draft goes and
///   the page draws from the store again (with whatever came from elsewhere).
@MainActor @Observable
final class PageEditing {
    static let endID = "end"

    /// What the page shows while I edit (nil: the stored page). Reading it observes `redraws`,
    /// not each letter: a letter typed in a line with words already shows in its field, so the
    /// page doesn't draw again for it (on a long page that would lag after every key). The next change
    /// that draws differently, or the save, draws it all.
    var draft: [PageBlock]? {
        get { _ = redraws; return blocks }
        set { blocks = newValue; redraws &+= 1 }
    }
    @ObservationIgnored private var blocks: [PageBlock]?
    /// Counts every change made here, letters too: lines read at an older count are out of date.
    @ObservationIgnored private(set) var changes = 0
    /// Counts the draft's changes the page must draw.
    private var redraws = 0
    /// A selected block (its ring): Backspace deletes it, any other key leaves it.
    var selected: String?
    /// A field that takes the keyboard, and where its caret goes (taken when the field draws).
    var focus: PageFocus?
    /// The field being typed in.
    var active: String?
    /// The / menu, when a line is "/…".
    var slash: PageSlash?
    /// Subtask titles being typed (by lowercase id), written when the field is left.
    var titles: [String: String] = [:]
    /// Subtasks typed on the page without a title yet (lowercase ids): their blocks draw a box
    /// and a title field at once; their rows are made when they get a title.
    var pending: Set<String> = []
    /// Subtasks whose rows are being written (by lowercase id): drawn as they were typed until
    /// the store has them, so their boxes never go for a moment.
    var making: [String: SubtaskRecord] = [:]

    /// The stored rows, with the subtasks still pending or being made.
    func drafted(_ stored: PageChildren) -> PageChildren {
        var children = stored.adding(drafts: pending, taskID: taskID, listID: "")
        let have = Set(children.subtasks.map { $0.id.lowercased() })
        children.subtasks += making.values.filter { !have.contains($0.id.lowercased()) }.sorted { $0.id < $1.id }
        return children
    }

    @ObservationIgnored private var taskID = ""
    @ObservationIgnored private weak var session: Session?
    @ObservationIgnored private var base: PageBase?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var chain: Task<Void, Never>?
    @ObservationIgnored private var saves = 0
    #if DEBUG
    /// Writes not finished yet (the unit tests wait for them, as the screen waits for the store).
    var unfinishedSaves: Int { saves }
    #endif
    @ObservationIgnored private var live: PageSession?
    @ObservationIgnored private var livePageID: String?

    /// Children drawn above the page instead (a file item's own file), by lowercase id.
    @ObservationIgnored private var hidden: Set<String> = []

    func attach(taskID: String, session: Session, hiding: Set<String> = []) {
        self.taskID = taskID
        self.session = session
        self.hidden = hiding
        openLive()
    }

    /// Leaving the page: what was typed is written, then the live page closes.
    func close() {
        flush()
        let live = live, chain = chain
        self.live = nil
        livePageID = nil
        Task { await chain?.value; await live?.close() }
    }

    private func openLive() {
        guard live == nil, let session, let page = try? session.store.page(forTask: taskID) else { return }
        let s = PageSession(engine: session.engine, transport: session.coordinator.transport, pageID: page.id)
        live = s
        livePageID = page.id
        // Edits from others merge into the stored page (and draw from there).
        Task { try? await s.open() }
    }

    // MARK: Changing the draft

    var children: PageChildren { ((try? session?.store.pageChildren(forTask: taskID)) ?? PageChildren()).hiding(hidden) }

    private func begin() {
        guard blocks == nil else { return }
        let page = (try? session?.store.page(forTask: taskID)) ?? nil
        base = page.map { PageBase(pageID: $0.id, body: $0.body) }
        // The stored page, as drawn: nothing to draw again.
        blocks = base?.blocks ?? []
    }

    func block(_ id: String) -> PageBlock? { draft?.first { $0.id == id } }
    private func index(_ id: String) -> Int? { draft?.firstIndex { $0.id == id } }

    /// Edits the draft; `now`: written at once (else after a pause). `quiet`: only its field
    /// shows the change (the page isn't drawn again for it).
    private func edit(_ edits: [PageEdit], now: Bool, quiet: Bool = false) {
        begin()
        changes &+= 1
        let next = PageText.applying(edits, to: blocks ?? [])
        if quiet { blocks = next } else { draft = next }
        dirty = true
        if now { flush() } else { scheduleSave() }
    }

    private func scheduleSave() {
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes my edits since the base now (one save at a time, in order).
    func flush() {
        pause?.cancel()
        pause = nil
        guard dirty, let draft else { return }
        dirty = false
        let snapshot = draft, taskID = taskID
        enqueue { [weak self] engine in
            guard let self else { return }
            // From what the save before this one wrote (read once it has finished, not when
            // this one was queued: two saves from one base would write the same typing twice).
            let from = self.base
            let edits = PageText.edits(from: from?.blocks ?? [], to: snapshot)
            guard !edits.isEmpty else { return }
            let live = from != nil && self.livePageID == from?.pageID ? self.live : nil
            let next: PageBase?
            if let live {
                // A failed push is fine: the edit is stored and the next sync sends it.
                next = try await live.edit(from: from, edits)
            } else {
                next = try await engine.editPage(taskID: taskID, from: from, edits)
            }
            // Where the next save starts from: what this one wrote.
            self.base = next
            if from == nil { self.openLive() }
        }
    }

    /// Runs `work` after the saves before it, then nudges a sync.
    private func enqueue(_ work: @escaping @MainActor (SyncEngine) async throws -> Void) {
        guard let session else { return }
        let previous = chain
        let engine = session.engine, coordinator = session.coordinator
        saves += 1
        chain = Task { [weak self] in
            await previous?.value
            do {
                try await work(engine)
                await coordinator.nudge()
            } catch {
                session.showToast(Session.describe(error))
                // A failed write redraws from state.
                self?.dirty = false
                self?.draft = nil
            }
            self?.saves -= 1
            self?.settle()
        }
    }

    /// Everything written and nothing new: the page draws from the store again.
    private func settle() {
        guard saves == 0, !dirty, pause == nil else { return }
        // The store has what the draft shows: it's the same drawing (and the save's own change has it drawn).
        let stored = (try? session?.store.page(forTask: taskID)) ?? nil
        if blocks == stored?.blocks { blocks = nil } else { draft = nil }
        base = nil
    }

    // MARK: Typing

    /// The line gets a style: as the whole block, or as a block of its own.
    private func styleLine(_ block: PageBlock, _ text: String, _ line: Line, _ style: PageBlock.Style, content: String, caret: Int = 0) {
        // (Another style has no levels: an item's tabs go.)
        let level = PageText.nests(style) ? 0 : PageText.level(content, block.style)
        let content = String(content.dropFirst(level))
        let caret = min(max(0, caret - level), (content as NSString).length)
        begin()
        if line.above(text) == nil, line.below(text) == nil {
            edit([.setText(block: block.id, text: content), .setStyle(block: block.id, style: style)], now: true)
            focus = PageFocus(id: block.id, caret: caret)
        } else {
            let mine = PageBlock.text(content, style: style)
            let (edits, _) = replacingLine(block, text, line, with: [mine], below: nil)
            edit(edits, now: true)
            focus = PageFocus(id: mine.id, caret: caret)
        }
    }

    /// The edits that put `middle` in place of a line of a text block: the
    /// writing above stays the block's; the writing below (or `below`) goes in
    /// a text block after (nil: none when there's no writing below). Returns
    /// the edits and the id of the block below.
    private func replacingLine(_ block: PageBlock, _ text: String, _ line: Line, with middle: [PageBlock], below: String?) -> ([PageEdit], String?) {
        let above = line.above(text)
        let rest = below ?? line.below(text)
        var edits: [PageEdit] = []
        if let above {
            edits.append(.setText(block: block.id, text: above))
            var after = block.id
            for m in middle { edits.append(.insert(after: after, block: m)); after = m.id }
            guard let rest else { return (edits, nil) }
            let next = PageBlock.text(rest, style: block.style?.isList == true ? block.style : nil)
            edits.append(.insert(after: after, block: next))
            return (edits, next.id)
        }
        // The line is the block's first: the blocks go before it, and it keeps what's below.
        let i = index(block.id) ?? 0
        var after = i > 0 ? draft?[i - 1].id : nil
        for m in middle { edits.append(.insert(after: after, block: m)); after = m.id }
        edits.append(.setText(block: block.id, text: rest ?? ""))
        return (edits, block.id)
    }

    // MARK: Keys (PageKeys: the rules, shared with the Mac)

    // MARK: The page as one text view (PageOneView)

    /// The page is `new` now (it was `old`): written as keys write it. Its blocks go in the draft
    /// (`typing`: letters, drawn by the text view already, saved after a pause; else at once);
    /// rows whose lines went are deleted, new subtasks made (untitled ones once they have a
    /// title), changed titles kept to write after a pause (`commitTitles`), links made.
    func write(_ new: PageKeys.State, from old: [PageKeys.Line], links: [String: String], typing: Bool) {
        begin()
        changes &+= 1
        let base = draft ?? []
        let after = PageKeys.blocks(new.lines, keeping: base, drawn: Set(old.map(\.block)))
        if after != base { edit(PageText.edits(from: base, to: after), now: false, quiet: typing) }
        for (kind, ref) in PageKeys.removedRows(from: old, to: new.lines) {
            let r = ref.lowercased()
            titles[r] = nil
            if kind == .subtask, pending.remove(r) != nil { continue }
            deleteRow(kind, ref)
        }
        let before = Dictionary(old.compactMap { l in l.kind == .subtask ? l.ref.map { ($0.lowercased(), l) } : nil }) { a, _ in a }
        for line in new.lines where line.kind == .subtask {
            guard let ref = line.ref else { continue }
            let r = ref.lowercased()
            let title = line.text.trimmingCharacters(in: .whitespaces)
            guard let was = before[r] else {
                if title.isEmpty { pending.insert(r) } else { makeSubtask(ref, title: title, completed: line.done) }
                continue
            }
            if pending.contains(r) {
                if !title.isEmpty { pending.remove(r); titles[r] = nil; makeSubtask(ref, title: title, completed: line.done) }
                continue
            }
            if line.text != was.text { titles[r] = line.text; titleIDs[r] = ref }
            if line.done != was.done { enqueue { try await $0.setSubtask(ref, completed: line.done) } }
        }
        for (ref, url) in links {
            let taskID = taskID
            enqueue { engine in
                let made = try await engine.addLink(to: taskID, url: url, id: ref)
                Task { await engine.describeFromPage(made.id) }
            }
        }
        selected = new.selected
        if !typing { flush() }
    }

    /// Subtask ids by lowercase id, for the titles typed in the one view.
    @ObservationIgnored private var titleIDs: [String: String] = [:]

    /// Writes every subtask title typed (after a pause, and when the page is left).
    func commitTitles() {
        for r in Array(titles.keys) where !pending.contains(r) { commitTitle(titleIDs[r] ?? r) }
    }

    /// Writing stopped: subtasks still untitled go (they were never made), and the writing around them joins.
    func dropUntitled() {
        let gone = pending.filter { (titles[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        guard !gone.isEmpty, let draft else { return }
        let blocks = draft.filter { $0.kind == .subtask && gone.contains($0.ref?.lowercased() ?? "") }
        pending.subtract(gone)
        for r in gone { titles[r] = nil }
        edit(blocks.map { .remove(block: $0.id) }, now: false)
    }

    /// Files put on the page: attached (from copies of their own, which go once WxCore has
    /// them). Their rows' ids, for their blocks.
    func attach(_ urls: [URL]) -> [String] {
        let files = urls.map { (id: UUIDv7.generate(), url: $0) }
        let taskID = taskID
        for file in files {
            let type = UTType(filenameExtension: file.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            enqueue { engine in
                defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                _ = try await engine.attachFile(to: taskID, path: file.url.path, contentType: type, id: file.id)
            }
        }
        return files.map(\.id)
    }

    /// The page's lines now: my draft (or the stored page), with the rows no block places after it.
    var lines: [PageKeys.Line] {
        let now = blocks ?? ((try? session?.store.page(forTask: taskID)) ?? nil)?.blocks ?? []
        return PageKeys.lines(now + unplaced(in: now), drafted(children), titles: titles)
    }

    /// Blocks for the children no block places, in the order they're drawn.
    func unplaced(in blocks: [PageBlock]) -> [PageBlock] {
        let placed = Set(blocks.compactMap { b in b.ref.map { "\(b.kind.rawValue):\($0.lowercased())" } })
        return children.ordered.filter { !placed.contains($0.key) && !going.contains($0.key) }.map { child in
            // The same block each time (its menu, and the page's text, know it by its id).
            let id = placeIDs[child.key] ?? UUIDv7.generate()
            placeIDs[child.key] = id
            return PageBlock.child(child.kind, ref: child.id, id: id)
        }
    }

    /// Ids for the blocks rows get once they're placed, by the row's key.
    @ObservationIgnored private var placeIDs: [String: String] = [:]

    /// Write Above, in a block's menu: an empty line above it, the caret there (as Return does
    /// with it selected). A row no block places yet gets its block first.
    func writeAbove(_ id: String) {
        begin()
        if block(id) == nil { edit([.append(unplaced(in: draft ?? []))], now: false) }
        let base = draft ?? []
        guard base.contains(where: { $0.id == id }) else { return }
        let lines = PageKeys.lines(base, drafted(children), titles: titles)
        let new = PageKeys.lineAbove(id, PageKeys.State(lines: lines, caret: PageKeys.Caret(line: 0, offset: 0)))
        edit(PageText.edits(from: base, to: PageKeys.blocks(new.lines, keeping: base, drawn: Set(lines.map(\.block)))), now: true)
        selected = nil
        if let (block, offset) = PageKeys.offset(of: new.caret, in: new.lines) { focus = PageFocus(id: block, caret: offset) }
    }

    /// A block kind chosen at the end of a page that doesn't end with writing: the children no
    /// block places get theirs (they're drawn above the end), then an empty block of the kind.
    func blockAtEnd(_ style: PageBlock.Style) {
        selected = nil
        begin()
        let mine = PageBlock.text("", style: style)
        edit([.append(unplaced(in: draft ?? []) + [mine])], now: false)
        focus = PageFocus(id: mine.id, caret: 0)
    }


    // MARK: Subtasks

    /// Makes the subtask row for a block just put in (before the page is written).
    private func makeSubtask(_ ref: String, title: String, completed: Bool, placement: SyncEngine.Placement? = nil) {
        let taskID = taskID
        let placement = placement ?? self.placement(of: ref)
        let r = ref.lowercased()
        making[r] = SubtaskRecord(id: ref, revision: 0, taskID: taskID, listID: "", title: title, completed: completed, position: "\u{7F}", createdByID: nil)
        enqueue { [weak self] engine in
            defer { self?.making[r] = nil }
            _ = try await engine.addSubtask(to: taskID, title: title, completed: completed, placement: placement, id: ref)
        }
    }

    /// Where a new subtask goes among the subtasks, by the page's order.
    private func placement(of ref: String) -> SyncEngine.Placement {
        PageText.subtaskPlacements(refs: (draft ?? []).filter { $0.kind == .subtask }.compactMap(\.ref),
                                   known: Set(children.subtasks.map(\.id)), making: [ref])[ref] ?? .bottom
    }

    /// Writes a subtask's typed title (if it changed and isn't empty). The page shows what was typed
    /// until it's written: the store's older title would be put back in the writing meanwhile.
    func commitTitle(_ subtaskID: String) {
        let ref = subtaskID.lowercased()
        guard let typed = titles[ref] else { return }
        let title = typed.trimmingCharacters(in: .whitespaces)
        if title.isEmpty {
            // An emptied title stays empty while writing goes on; left so, the old one is back.
            if active == nil { titles[ref] = nil }
            return
        }
        if children.subtasks.first(where: { $0.id.lowercased() == ref })?.title == title {
            if active == nil || typed == title { titles[ref] = nil }
            return
        }
        enqueue { [weak self] engine in
            // (Typed on since: that's written by its own turn. A space at the end stays while writing.)
            defer { if let self, self.titles[ref] == typed, typed == title || self.active == nil { self.titles[ref] = nil } }
            try await engine.renameSubtask(subtaskID, title: title)
        }
    }


    /// A subtask block in place of `line` (in `block`'s `text`), untitled, the
    /// caret in its title: "[] " on an empty line, / ▸ Subtask. It draws its box
    /// at once; its row is made when it gets a title (`commitTitle`).
    func startSubtask(_ block: PageBlock, _ text: String, _ line: Line) {
        let sub = PageBlock.child(.subtask, ref: UUIDv7.generate())
        begin()
        let (edits, _) = replacingLine(block, text, line, with: [sub], below: nil)
        pending.insert(sub.ref!.lowercased())
        edit(edits, now: false)
        focus = PageFocus(id: sub.id, caret: 0)
    }

    /// + ▸ Subtask, or Subtask from the end's field: an untitled subtask at the page's end.
    func subtaskAtEnd() {
        selected = nil
        begin()
        var new = unplaced(in: draft ?? [])
        let sub = PageBlock.child(.subtask, ref: UUIDv7.generate())
        new.append(sub)
        pending.insert(sub.ref!.lowercased())
        edit([.append(new)], now: false)
        focus = PageFocus(id: sub.id, caret: 0)
    }

    // MARK: Deleting

    /// Moves a block to before another (nil: to the end). It keeps its id, so
    /// the page writes a move: someone else's words typed into it stay in it.
    func moveBlock(_ id: String, before target: String?) {
        begin()
        guard let move = PageText.move(id, before: target, in: draft ?? []) else { return }
        selected = nil
        edit([move], now: true)
    }

    /// Move Up and Move Down: one step, past the next block that shows.
    func stepBlock(_ id: String, up: Bool) {
        begin()
        guard let move = PageText.step(id, up: up, in: draft ?? []) else { return }
        selected = nil
        edit([move], now: true)
    }

    /// Whether Move Up (or Move Down) would move it: not at the top (bottom).
    func canStep(_ id: String, up: Bool) -> Bool {
        PageText.step(id, up: up, in: draft ?? ((try? session?.store.page(forTask: taskID)) ?? nil)?.blocks ?? []) != nil
    }

    /// Deletes a block: it goes from the page (the writing either side
    /// joins), and a subtask's, file's or link's row goes too.
    func deleteBlock(_ blockID: String) {
        selected = nil
        begin()
        let placed = block(blockID)
        // (A row no block places yet: only the row.)
        guard let block = placed ?? unplaced(in: draft ?? []).first(where: { $0.id == blockID }) else { return }
        if placed != nil { edit([.remove(block: blockID)], now: true) }
        guard let ref = block.ref else { return }
        let kind = block.kind
        if kind == .subtask, pending.remove(ref.lowercased()) != nil { return }
        deleteRow(kind, ref)
    }


    /// Deletes a row whose block went. Until that's written the store still has it, and the page
    /// would draw it as a row no block places: it's left off (`going`).
    private func deleteRow(_ kind: PageBlock.Kind, _ ref: String) {
        let key = "\(kind.rawValue):\(ref.lowercased())"
        going.insert(key)
        enqueue { [weak self] engine in
            defer { self?.going.remove(key) }
            switch kind {
            case .subtask: try await engine.deleteSubtask(ref)
            case .file: try await engine.deleteFile(ref)
            case .link: try await engine.deleteLink(ref)
            case .note, .text, .divider: break
            }
        }
    }
    @ObservationIgnored private var going: Set<String> = []

    // MARK: The / menu

    /// Picks from the / menu: the "/…" goes, and the line becomes what was
    /// picked. Link, Photo and File are the detail's to show.
    func chooseSlash(_ item: PageSlash.Item) -> PageSlash.Item {
        guard let slash, block(slash.block) ?? storedBlock(slash.block) != nil else { return item }
        self.slash = nil
        return apply(item, in: slash.block, at: slash.start, removing: 1 + slash.query.utf16.count)
    }

    /// A block kind chosen from the keyboard's bar or the selection menu, for the line the caret is
    /// in. A line with words: Subtask makes it a subtask at once (its words the title), a style
    /// styles it. An empty line, or the end's field: as "/" would (an untitled subtask, an
    /// empty heading…). Link, Photo and File are the page's to open (as from "/").
    func applyBlock(_ item: PageSlash.Item, in id: String, caret: Int) -> PageSlash.Item {
        selected = nil
        if id == Self.endID {
            switch item {
            case .subtask: subtaskAtEnd()
            case .heading, .subheading, .bullet, .number, .quote: if let style = item.style { blockAtEnd(style) }
            default: break
            }
            return item
        }
        guard let block = block(id) ?? storedBlock(id) else { return item }
        let text = block.text ?? ""
        let line = Line(text, at: min(max(0, caret), (text as NSString).length))
        if item == .subtask, !PageText.isBlank(line.text) {
            let sub = PageBlock.child(.subtask, ref: UUIDv7.generate())
            begin()
            let (edits, _) = replacingLine(block, text, line, with: [sub], below: nil)
            edit(edits, now: false)
            let title = line.text.trimmingCharacters(in: .whitespaces)
            makeSubtask(sub.ref!, title: title, completed: false)
            // The caret stays in the words where it was (as for the bar's other items).
            let leading = (line.text as NSString).length - (line.text.drop { $0 == " " } as Substring).utf16.count
            focus = PageFocus(id: sub.id, caret: min(max(0, caret - line.start - leading), (title as NSString).length))
            flush()
            return item
        }
        return apply(item, in: id, at: line.start, removing: 0, caret: caret - line.start)
    }

    /// What "/", the bar and the selection menu share: at `start` in the block, `removing` what was
    /// typed there (the "/…"), the line becomes the item.
    /// `caret`: where the caret goes in the line once styled (the bar keeps it where it was).
    private func apply(_ item: PageSlash.Item, in id: String, at start: Int, removing: Int, caret: Int = 0) -> PageSlash.Item {
        guard let block = block(id) ?? storedBlock(id) else { return item }
        let text = block.text ?? ""
        let ns = text as NSString
        let start = min(start, ns.length)
        let length = min(removing, ns.length - start)
        let cleared = ns.replacingCharacters(in: NSRange(location: start, length: max(0, length)), with: "")
        let line = Line(cleared, at: start)
        switch item {
        case .subtask:
            // The line becomes the subtask at once (as "[] " does), the caret in its title.
            edit([.setText(block: block.id, text: cleared)], now: false)
            startSubtask(self.block(block.id) ?? block, cleared, line)
        case .heading, .subheading, .bullet, .number, .quote:
            edit([.setText(block: block.id, text: cleared)], now: false)
            styleLine(self.block(block.id) ?? block, cleared, line, item.style!, content: line.text, caret: caret)
        case .divider:
            edit([.setText(block: block.id, text: cleared)], now: false)
            let (edits, belowID) = replacingLine(self.block(block.id) ?? block, cleared, line, with: [.divider()], below: line.below(cleared) ?? "")
            edit(edits, now: true)
            focus = PageFocus(id: belowID ?? block.id, caret: 0)
        case .link, .photo, .file:
            edit([.setText(block: block.id, text: cleared)], now: true)
            focus = PageFocus(id: block.id, caret: start)
        }
        return item
    }

    private func storedBlock(_ id: String) -> PageBlock? {
        ((try? session?.store.page(forTask: taskID)) ?? nil)?.blocks.first { $0.id == id }
    }

    /// Unicode scalars in the first `utf16` code units of `s` (marks count scalars).
    static func scalars(_ s: String, upTo utf16: Int) -> Int {
        let i = String.Index(utf16Offset: max(0, min(utf16, s.utf16.count)), in: s)
        return s.unicodeScalars[..<i].count
    }
}

extension UIImage {
    /// As PNG, the right way up: PNG data drops which way a photo is turned, so it's drawn upright first.
    var uprightPNG: Data? {
        guard imageOrientation != .up else { return pngData() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// A line of a text block, in UTF-16 offsets (`end` before its newline).
struct Line {
    let start: Int
    let end: Int
    let text: String

    init(_ s: String, at caret: Int) {
        let ns = s as NSString
        let range = ns.lineRange(for: NSRange(location: min(caret, ns.length), length: 0))
        var end = NSMaxRange(range)
        if end > range.location, ns.character(at: end - 1) == 10 { end -= 1 }
        start = range.location
        self.end = end
        text = ns.substring(with: NSRange(location: start, length: end - start))
    }

    /// The lines before it (nil: none).
    func above(_ s: String) -> String? { start > 0 ? (s as NSString).substring(to: start - 1) : nil }
    /// The lines after it (nil: none).
    func below(_ s: String) -> String? { end < (s as NSString).length ? (s as NSString).substring(from: end + 1) : nil }
}

// MARK: - How writing looks

enum PageStyle {
    /// Size, line height and weight for a block's style (the design's: 14 / 21, a heading 17 / 22 bold, a subheading 15 / 20 bold).
    static func metrics(_ style: PageBlock.Style?) -> (size: Double, line: Double, weight: UIFont.Weight) {
        switch style {
        case .heading: (D.heading, D.headingLine, .bold)
        case .subheading: (D.subheading, D.subheadingLine, .bold)
        default: (D.pageText, D.pageLine, .regular)
        }
    }

    /// The writing's font, in the theme's (rounded, serif, mono or the system's): UIKit's
    /// system font alone isn't the theme's.
    static func font(_ style: PageBlock.Style?, design: UIFontDescriptor.SystemDesign = .default) -> UIFont {
        let m = metrics(style)
        return UIFont.systemFont(ofSize: DetailFont.scaled(m.size), weight: m.weight).designed(design)
    }

    /// The distance from line to line.
    static func lineHeight(_ style: PageBlock.Style?) -> CGFloat { DetailFont.scaled(metrics(style).line) }

    static func base(_ style: PageBlock.Style?, swatch: Swatch) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        if style?.isList == true {
            // Lists: 29 in (a quote 12, beside its bar); items 2 apart.
            let indent = style == .quote ? D.quoteIndent : D.listIndent
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent
            paragraph.paragraphSpacing = style == .quote ? 0 : 4
        } else {
            // Paragraphs written in one field (Return), as far apart as blocks are.
            paragraph.paragraphSpacing = D.paragraphGap
        }
        let f = font(style, design: swatch.appearance.font.systemDesign)
        paragraph.lineSpacing = max(0, lineHeight(style) - f.lineHeight)
        return [.font: f, .foregroundColor: UIColor(style == .quote ? swatch.fgSecondary : swatch.fgPrimary), .paragraphStyle: paragraph]
    }

    /// A text block drawn: its style, and its marks (bold, italic, code, underline).
    static func attributed(_ block: PageBlock, swatch: Swatch) -> NSAttributedString {
        let text = block.text ?? ""
        let out = NSMutableAttributedString(string: text, attributes: base(block.style, swatch: swatch))
        for mark in block.allMarks {
            guard let range = utf16Range(text, mark.start, mark.end) else { continue }
            out.enumerateAttribute(.font, in: range) { value, sub, _ in
                let design = swatch.appearance.font.systemDesign
                let f = (value as? UIFont) ?? font(block.style, design: design)
                switch mark.name {
                // Bold is 650 in the design: semibold on writing, bold on a heading (already bold).
                case .bold: out.addAttribute(.font, value: f.fontDescriptor.symbolicTraits.contains(.traitBold) ? f : UIFont.systemFont(ofSize: f.pointSize, weight: .semibold).designed(design), range: sub)
                case .italic: out.addAttribute(.font, value: f.adding(.traitItalic), range: sub)
                case .code:
                    out.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: DetailFont.scaled(D.codeSize), weight: .regular), range: sub)
                    out.addAttribute(.backgroundColor, value: UIColor(swatch.fillBase), range: sub)
                case .underline:
                    out.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: sub)
                }
            }
        }
        // Addresses written in the text: the theme's colour, underlined, and a tap opens them.
        for link in TextLinks.find(in: text) {
            out.addAttributes([.foregroundColor: UIColor(swatch.link), .underlineStyle: NSUnderlineStyle.single.rawValue,
                               PageTextView.linkKey: link.url], range: link.range)
        }
        return out
    }

    /// What the field's look depends on besides its text (when it changes, the field is redrawn):
    /// its addresses too, so one typed (letters don't redraw the page) is a link at the next redraw.
    static func formatKey(_ block: PageBlock, swatch: Swatch) -> String {
        "\(swatch.appearance.font)/" + (block.style?.rawValue ?? "") + block.allMarks.map { "|\($0.name.rawValue):\($0.start)-\($0.end)" }.joined()
            + TextLinks.find(in: block.text ?? "").map { "|link:\($0.range.location)-\($0.range.length)" }.joined()
    }

    static func subtask(_ title: String, done: Bool, swatch: Swatch) -> NSAttributedString {
        var attrs = base(nil, swatch: swatch)
        if done {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.foregroundColor] = UIColor(swatch.fgSecondary)
        }
        return NSAttributedString(string: title, attributes: attrs)
    }

    /// Unicode-scalar offsets in `s` as a UTF-16 range.
    static func utf16Range(_ s: String, _ start: Int, _ end: Int) -> NSRange? {
        let scalars = s.unicodeScalars
        guard start >= 0, end > start, end <= scalars.count else { return nil }
        let a = scalars.index(scalars.startIndex, offsetBy: start), b = scalars.index(scalars.startIndex, offsetBy: end)
        return NSRange(a..<b, in: s)
    }
}

extension UIFont {
    var bold: UIFont { adding(.traitBold) }

    /// The same font in another design (rounded, serif, mono), its size and weight kept.
    func designed(_ design: UIFontDescriptor.SystemDesign) -> UIFont {
        guard design != .default, let d = fontDescriptor.withDesign(design) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }

    func adding(_ trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let d = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(trait)) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}

// MARK: - The field

/// The page's text view: Backspace goes to the page first, and a list's
/// bullets or numbers, a quote's bar and the placeholder are drawn beside the text.
class PageTextView: UITextView, UIGestureRecognizerDelegate {
    /// An address written in the text (TextLinks): its URL.
    static let linkKey = NSAttributedString.Key("wxLink")
    var onBackspace: ((UITextView) -> Bool)?
    /// A block kind chosen from the bar above the keyboard, with the caret.
    var onBlock: ((PageSlash.Item, Int) -> Void)?
    /// Indent (1) or Outdent (-1), from the bar.
    var onIndent: ((Int) -> Void)?
    /// The caret is in a bullet or numbered item: the bar has Indent and Outdent.
    var inList = false {
        didSet { if inList != oldValue { for b in indentButtons { b.isHidden = !inList } } }
    }
    private var indentButtons: [UIView] = []

    /// Outdent and Indent: their names, icons and steps.
    static let indents: [(String, String, Int)] = [(String(localized: "Outdent"), "decrease.indent", -1), (String(localized: "Indent"), "increase.indent", 1)]
    /// A paste: true if the page took it as a picture or files (else it's typed).
    var onPaste: ((UIPasteboard) -> Bool)?

    override func paste(_ sender: Any?) {
        if onPaste?(Session.pasteboard) == true { return }
        super.paste(sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // A picture alone (no text) can still be pasted: it goes in as a file.
        if action == #selector(paste(_:)), Session.pasteboard.hasStrings || Session.pasteboard.hasImages || Session.pasteboard.hasURLs { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    /// On an iPhone, above the keyboard, as Notes' bar: a glass capsule of what the line can become (a subtask,
    /// a heading, a list…) and a link, photo or file, one tap each (without typing "/"),
    /// scrolling inside the capsule; beside it the × that puts the keyboard away. Both are the
    /// bottom bars' 48 and sit where the list's add field does (D.navSideAboveKeyboard in, D.navAboveKeyboard up).
    private lazy var blockBar: UIView = {
        let side = D.navSideAboveKeyboard, gap = D.navGap, control = D.navControl, below = D.navAboveKeyboard
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: control + 2 * below))
        bar.backgroundColor = .clear
        let capsule = UIVisualEffectView(effect: UIGlassEffect())
        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.cornerConfiguration = .capsule()
        capsule.accessibilityIdentifier = "page-bar"
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        // Clipped to the capsule's shape: the glass doesn't clip what's in it, so icons scrolled
        // to its ends would show past its round ends.
        scroll.layer.cornerRadius = control / 2
        scroll.clipsToBounds = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        func add(_ title: String, _ symbol: String, _ act: @escaping @MainActor @Sendable (PageTextView) -> Void) -> UIButton {
            var config = UIButton.Configuration.plain()
            config.image = UIImage.icon(symbol)
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                if let self { act(self) }
            })
            button.tintColor = tintColor
            button.accessibilityLabel = title
            button.accessibilityIdentifier = "bar:" + title
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            stack.addArrangedSubview(button)
            return button
        }
        // First, in a list: how deep the item is.
        indentButtons = Self.indents.map { title, symbol, step in add(title, symbol) { $0.onIndent?(step) } }
        for b in indentButtons { b.isHidden = !inList }
        for item in PageSlash.barItems { _ = add(item.title, item.symbol) { $0.onBlock?(item, $0.selectedRange.location) } }
        scroll.addSubview(stack)
        capsule.contentView.addSubview(scroll)
        bar.addSubview(capsule)
        // The ×: a 48 glass circle.
        let close = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        (close.effect as? UIGlassEffect)?.isInteractive = true
        close.translatesAutoresizingMaskIntoConstraints = false
        close.cornerConfiguration = .capsule()
        var x = UIButton.Configuration.plain()
        x.image = UIImage.icon("xmark")
        x.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        let stop = UIButton(configuration: x, primaryAction: UIAction { [weak self] _ in _ = self?.resignFirstResponder() })
        stop.tintColor = tintColor
        stop.accessibilityLabel = "Stop writing"
        stop.accessibilityIdentifier = "page-stop-writing"
        stop.translatesAutoresizingMaskIntoConstraints = false
        close.contentView.addSubview(stop)
        bar.addSubview(close)
        NSLayoutConstraint.activate([
            capsule.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: side),
            capsule.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -gap),
            capsule.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -below),
            capsule.heightAnchor.constraint(equalToConstant: control),
            close.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -side),
            close.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
            close.widthAnchor.constraint(equalToConstant: control),
            close.heightAnchor.constraint(equalToConstant: control),
            stop.leadingAnchor.constraint(equalTo: close.contentView.leadingAnchor),
            stop.trailingAnchor.constraint(equalTo: close.contentView.trailingAnchor),
            stop.topAnchor.constraint(equalTo: close.contentView.topAnchor),
            stop.bottomAnchor.constraint(equalTo: close.contentView.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: capsule.contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: capsule.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: capsule.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        blockButtons = stack.arrangedSubviews + [stop]
        return bar
    }()

    /// The field being written in, if any.
    private(set) static weak var writing: PageTextView?
    private var hasShortcuts = false
    private static var onPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func becomeFirstResponder() -> Bool {
        // Before the keyboard says it's coming, which asks whose it is.
        let before = Self.writing
        Self.writing = self
        if Self.onPad, !hasShortcuts {
            // (Its own there are bold, italic and underline, in a popover.)
            inputAssistantItem.trailingBarButtonGroups = shortcuts
            hasShortcuts = true
        }
        if super.becomeFirstResponder() { return true }
        Self.writing = before
        return false
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done, Self.writing === self { Self.writing = nil }
        return done
    }

    /// The same choices on an iPad, in the row its keyboard already has (beside undo and the suggested
    /// words), so they take no room from the writing. The system gives this end of it only a few buttons'
    /// width: as in Notes, a subtask, how the line looks, and what to attach; then Done. They are the system's symbols
    /// in the grey of the keyboard's own beside them, not the app's icons.
    private var shortcuts: [UIBarButtonItemGroup] {
        func action(_ item: PageSlash.Item) -> UIAction {
            UIAction(title: item.title, image: UIImage.icon(item.symbol)) { [weak self] _ in
                guard let self else { return }
                self.onBlock?(item, self.selectedRange.location)
            }
        }
        func symbol(_ name: String) -> UIImage? {
            UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular))?
                .withTintColor(.label.withAlphaComponent(0.6), renderingMode: .alwaysOriginal)
        }
        func menu(_ name: String, _ label: String, _ id: String, _ items: [PageSlash.Item]) -> UIBarButtonItem {
            // (The list's own first, when the caret is in one: read as the menu opens.)
            let own = UIDeferredMenuElement.uncached { [weak self] done in
                guard let self, id == "page-format", self.inList else { return done([]) }
                done([UIMenu(options: .displayInline, children: Self.indents.map { title, symbol, step in
                    UIAction(title: title, image: UIImage.icon(symbol)) { [weak self] _ in self?.onIndent?(step) }
                })])
            }
            let button = UIBarButtonItem(title: nil, image: symbol(name), primaryAction: nil, menu: UIMenu(children: (id == "page-format" ? [own] : []) + items.map(action)))
            button.accessibilityLabel = label
            button.accessibilityIdentifier = id
            return button
        }
        let attached: [PageSlash.Item] = [.link, .photo, .file]
        let subtask = action(.subtask)
        subtask.image = symbol("checklist")
        let check = UIBarButtonItem(primaryAction: subtask)
        check.accessibilityIdentifier = "bar:" + PageSlash.Item.subtask.title
        return [UIBarButtonItemGroup(barButtonItems: [
            check,
            menu("textformat", String(localized: "Format"), "page-format", PageSlash.barItems.filter { $0 != .subtask && !attached.contains($0) }),
            menu("paperclip", String(localized: "Attach"), "page-attach", attached),
            KeyboardDone.button(),
        ], representativeItem: nil)]
    }

    /// The bar's buttons, tinted with the text view.
    private var blockButtons: [UIView] = []

    override var inputAccessoryView: UIView? {
        get {
            // An iPad's keyboard has a row for them (shortcuts).
            if Self.onPad { return nil }
            // In the page's colour (the caret's), as the other bars' controls.
            let bar = blockBar
            tintBar()
            return bar
        }
        set {}
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        if Self.onPad { return }
        _ = blockBar
        tintBar()
    }

    /// The bar's buttons in the page's colour (on glass, a button's own tint isn't enough: its
    /// configuration's colour is set too).
    private func tintBar() {
        for case let button as UIButton in blockButtons {
            button.tintColor = tintColor
            button.configuration?.baseForegroundColor = tintColor
        }
    }

    /// A tap on a link while not writing here opens it (instead of starting to write);
    /// writing, a tap places the caret as usual.
    private lazy var linkTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(openLink(_:)))
        tap.delegate = self
        return tap
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !(gestureRecognizers ?? []).contains(linkTap) { addGestureRecognizer(linkTap) }
    }

    /// The link at this point of the view, if a character of one is there.
    func link(at point: CGPoint) -> URL? {
        guard textStorage.length > 0 else { return nil }
        let inContainer = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(inContainer) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < textStorage.length ? textStorage.attribute(Self.linkKey, at: index, effectiveRange: nil) as? URL : nil
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === linkTap else { return super.gestureRecognizerShouldBegin(recognizer) }
        return !isFirstResponder && link(at: recognizer.location(in: self)) != nil
    }

    // The text view's own taps (which start writing) wait to see if this was a link.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer === linkTap && other.view === self
    }

    @objc private func openLink(_ tap: UITapGestureRecognizer) {
        guard let url = link(at: tap.location(in: self)) else { return }
        UIApplication.shared.open(url)
    }

    override func deleteBackward() {
        if onBackspace?(self) == true { return }
        super.deleteBackward()
    }

    /// The caret as tall as the words, as in Notes: TextKit gives it the whole line, with the
    /// space between lines and paragraphs under the words, which hangs far below them.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        let offset = self.offset(from: beginningOfDocument, to: position)
        let font = (offset > 0 && offset <= textStorage.length ? textStorage.attribute(.font, at: offset - 1, effectiveRange: nil) as? UIFont : nil)
            ?? typingAttributes[.font] as? UIFont ?? self.font
        if let font { rect.size.height = min(rect.height, ceil(font.lineHeight)) }
        return rect
    }

}

#if DEBUG
/// "page-caret" for automation: where the caret is drawn and where it belongs ("drawn,belongs"
/// in points), read at the moment automation asks.
struct PageCaretProbe: UIViewRepresentable {
    let layout: PageOneLayout

    final class Probe: UIView {
        var read: (() -> String)?
        override var accessibilityValue: String? { get { read?() ?? "none" } set {} }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "page-caret"
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {
        v.read = { [weak layout] in layout?.caretProbe?() ?? "none" }
    }
}
#endif
