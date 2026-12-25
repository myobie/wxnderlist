import Automerge
import Foundation
import GRDB
import Testing
@testable import WxCore

struct PageFixtures: Decodable {
    struct Subtask: Decodable {
        let id: String
        let title: String
        let completed: Bool
        let position: String
    }
    struct File: Decodable {
        let id: String
        let name: String
    }
    struct Link: Decodable {
        let id: String
        let url: String
        let title: String?
    }
    struct Children: Decodable {
        let subtasks: [Subtask]
        let files: [File]
        let links: [Link]
        // The fixture's `notes` (old note rows) aren't read: notes never draw.

        var records: PageChildren {
            PageChildren(
                subtasks: subtasks.map { SubtaskRecord(id: $0.id, revision: 1, taskID: "t", listID: "l", title: $0.title, completed: $0.completed, position: $0.position, createdByID: nil) },
                files: files.map { FileRecord(id: $0.id, revision: 1, taskID: "t", listID: "l", uploaderID: "u", name: $0.name, contentType: "application/pdf", byteSize: 1, state: "ready") },
                links: links.map { LinkRecord(id: $0.id, revision: 1, taskID: "t", listID: "l", url: $0.url, title: $0.title, position: "a0", createdByID: nil) })
        }
    }
    /// A draw item as the fixtures write it.
    struct Drawn: Decodable, Equatable, CustomStringConvertible {
        var kind: String
        var block: String? = nil
        var text: String? = nil
        var style: String? = nil
        var marks: [PageMark]? = nil
        var id: String? = nil
        var placed: Bool? = nil

        var description: String { "\(kind) \(block ?? "-") \(id ?? "") \(text.map { "\"\($0)\"" } ?? "") \(style ?? "") \(marks.map { "\($0)" } ?? "") \(placed.map { "\($0)" } ?? "")" }
    }
    struct DrawCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let draw: [Drawn]
        let plain_text: String
        let children: Children?
    }
    struct HintCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let children: Children
        let hint: Bool
    }
    let hints: [HintCase]
    struct EditCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let ops: [PageEdit]
        let result: [PageBlock]
    }
    struct MergeCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let a: [PageEdit]
        let b: [PageEdit]
        let then: [PageEdit]?
        let result: [PageBlock]?
        let one_of: [[PageBlock]]?
    }
    let children: Children
    let draws: [DrawCase]
    let edits: [EditCase]
    struct Legacy: Decodable {
        let body_base64: String
        let blocks: [PageBlock]
        let ops: [PageEdit]
        let result: [PageBlock]
    }
    let merges: [MergeCase]
    let legacy: Legacy
    struct ReplaceCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let old: String
        let new: String
        let ops: [PageEdit]?
        let result: [PageBlock]?
        let error: String?
        let count: Int?
    }
    let replaces: [ReplaceCase]
    struct Written: Decodable, Equatable {
        var kind: String
        var text: String? = nil
        var style: String? = nil
        var marks: [PageMark]? = nil
        var title: String? = nil
        var completed: Bool? = nil
        var url: String? = nil
        var id: String? = nil
    }
    struct Unplaced: Decodable {
        let kind: PageBlock.Kind
        let id: String
    }
    struct WriteCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let unplaced: [Unplaced]?
        let text: String
        let written: [Written]
        let result: [PageBlock]
        let rows: [Written]
    }
    let writes: [WriteCase]
    struct MarkdownCase: Decodable {
        let name: String
        let blocks: [PageBlock]
        let children: Children?
        let markdown: String
        let written: [Written]
    }
    let markdown: [MarkdownCase]
}

extension PageFixtures.Written {
    init(_ w: PageWritten) {
        switch w {
        case .text(let text, let style, let marks): self.init(kind: "text", text: text, style: style?.rawValue, marks: marks.isEmpty ? nil : marks)
        case .subtask(let title, let completed): self.init(kind: "subtask", title: title, completed: completed)
        case .link(let url): self.init(kind: "link", url: url)
        case .divider: self.init(kind: "divider")
        }
    }

    init(_ row: PageWriting.Row) {
        switch row {
        case .subtask(let id, let title, let completed): self.init(kind: "subtask", title: title, completed: completed, id: id)
        case .link(let id, let url): self.init(kind: "link", url: url, id: id)
        }
    }
}

extension PageFixtures.Drawn {
    init(_ drawn: PageDrawn) {
        switch drawn {
        case .text(let b): self.init(kind: "text", block: b.id, text: b.text, style: b.style?.rawValue, marks: b.marks)
        case .divider(let id): self.init(kind: "divider", block: id)
        case .child(let child, let block): self.init(kind: child.kind.rawValue, block: block, id: child.id, placed: block != nil)
        case .end: self.init(kind: "end")
        }
    }
}

/// The page's rules: the same cases as the server (fixtures/pages.json).
struct PageFixtureTests {
    let fixtures: PageFixtures

    init() throws {
        fixtures = try Fixtures.load("pages.json", as: PageFixtures.self)
    }

    @Test func theHintShowsUntilSomethingIsWritten() {
        for c in fixtures.hints {
            #expect(PageText.showsHint(PageText.draw(c.blocks, c.children.records)) == c.hint, "\(c.name)")
        }
    }

    @Test func drawingAndPlainText() throws {
        for c in fixtures.draws {
            let children = (c.children ?? fixtures.children).records
            #expect(PageText.draw(c.blocks, children).map(PageFixtures.Drawn.init) == c.draw, "\(c.name)")
            #expect(PageText.plainText(c.blocks, children) == c.plain_text, "\(c.name)")
            // Read back from a document, the blocks draw the same.
            let doc = try PageDocument(blocks: c.blocks)
            #expect(try PageDocument(bytes: doc.save()).blocks == c.blocks, "\(c.name)")
        }
    }

    /// Every edit case, on an Automerge document and on values.
    @Test func edits() throws {
        for c in fixtures.edits {
            let doc = try PageDocument(blocks: c.blocks)
            try doc.apply(c.ops)
            #expect(doc.blocks == c.result, "\(c.name)")
            #expect(try PageDocument(bytes: doc.save()).blocks == c.result, "\(c.name) (saved)")
            #expect(PageText.applying(c.ops, to: c.blocks) == c.result, "\(c.name) (values)")
        }
    }

    /// Writing at the end of a page, as typing it would turn out: what the
    /// text becomes, the blocks after (on a document and on values), and the rows to make.
    @Test func writes() throws {
        let children = fixtures.children.records
        for c in fixtures.writes {
            #expect(PageText.written(c.text).map(PageFixtures.Written.init) == c.written, "\(c.name)")
            var n = 0
            let unplaced = (c.unplaced ?? []).compactMap { children.child($0.kind, $0.id) }
            let writing = PageText.writing(c.text, atEndOf: c.blocks, unplaced: unplaced) { n += 1; return "w\(n)" }
            #expect(PageText.applying(writing.edits, to: c.blocks) == c.result, "\(c.name)")
            let doc = try PageDocument(blocks: c.blocks)
            try doc.apply(writing.edits)
            #expect(doc.blocks == c.result, "\(c.name) (document)")
            #expect(writing.rows.map(PageFixtures.Written.init) == c.rows, "\(c.name) (rows)")
        }
    }

    /// A page as Markdown, and that Markdown written again: the same page.
    @Test func markdown() {
        for c in fixtures.markdown {
            let children = (c.children ?? fixtures.children).records
            #expect(PageText.markdown(c.blocks, children) == c.markdown, "\(c.name)")
            #expect(PageText.written(c.markdown).map(PageFixtures.Written.init) == c.written, "\(c.name) (written)")
        }
    }

    /// Two copies edited at once, merged both ways: they draw the same, as the case says.
    @Test func merges() throws {
        for c in fixtures.merges {
            let start = try PageDocument(blocks: c.blocks)
            let a = try PageDocument(bytes: start.save()), b = try PageDocument(bytes: start.save())
            try a.apply(c.a)
            try b.apply(c.b)
            try a.merge(b)
            try b.merge(a)
            #expect(a.blocks == b.blocks, "\(c.name): the copies differ")
            try a.apply(c.then ?? [])
            if let result = c.result { #expect(a.blocks == result, "\(c.name)") }
            if let options = c.one_of { #expect(options.contains(a.blocks), "\(c.name): \(a.blocks.map(\.id))") }
        }
    }

    /// A page saved before `block_map` (a root `blocks` list) reads as it is, and its
    /// first edit turns it into a block map (fixtures/pages.json, `legacy`).
    @Test func aListPageReadsAndTurnsIntoABlockMap() throws {
        let legacy = fixtures.legacy
        let page = try PageDocument(bytes: Data(base64Encoded: legacy.body_base64)!)
        #expect(page.blocks == legacy.blocks)
        try page.apply(legacy.ops)
        #expect(page.blocks == legacy.result)
        #expect(page.legacyList == nil && page.blockMap != nil)
        #expect(try PageDocument(bytes: page.save()).blocks == legacy.result)
    }

    /// Find and replace (`wx page replace`): the ops, and the blocks after them
    /// on a document and on values; or why nothing is written.
    @Test func replaces() throws {
        for c in fixtures.replaces {
            switch Result(catching: { () throws(PageReplaceError) in try PageText.replacing(c.old, with: c.new, in: c.blocks) }) {
            case .success(let ops):
                #expect(c.error == nil, "\(c.name): expected \(c.error ?? "")")
                #expect(ops == c.ops, "\(c.name)")
                let doc = try PageDocument(blocks: c.blocks)
                try doc.apply(ops)
                #expect(doc.blocks == c.result, "\(c.name)")
                #expect(PageText.applying(ops, to: c.blocks) == c.result, "\(c.name) (values)")
            case .failure(let error):
                #expect(error.reason == c.error, "\(c.name)")
                if case .matches(_, let count) = error { #expect(count == c.count, "\(c.name)") }
            }
        }
    }

    /// The refusals say how many times the words matched.
    @Test func replaceRefusalsSayWhy() {
        let blocks: [PageBlock] = [.text("a cat and a cat", id: "b1"), .text("Next", id: "b2")]
        #expect(throws: PageReplaceError.matches(old: "cat", count: 2)) { try PageText.replacing("cat", with: "dog", in: blocks) }
        #expect(PageReplaceError.matches(old: "cat", count: 2).description.contains("2 times"))
        #expect(PageReplaceError.matches(old: "dog", count: 0).description.contains("matched 0 times"))
        #expect(throws: PageReplaceError.spansBlocks(old: "cat\nNext")) { try PageText.replacing("cat\nNext", with: "x", in: blocks) }
        #expect(throws: PageReplaceError.empty) { try PageText.replacing("", with: "x", in: blocks) }
    }

    /// A replace made from the page as it was merges with words someone typed
    /// meanwhile in the same block, and with a move.
    @Test func aReplaceMergesWithTypingInTheSameBlock() throws {
        let blocks: [PageBlock] = [.text("Pack socks and a hat", id: "b1"), .child(.subtask, ref: "s1", id: "c1")]
        let start = try PageDocument(blocks: blocks)
        let mine = try PageDocument(bytes: start.save()), theirs = try PageDocument(bytes: start.save())
        try mine.apply(try PageText.replacing("socks", with: "warm socks", in: blocks))
        try theirs.apply([.setText(block: "b1", text: "Pack socks and a hat and gloves"), .move(block: "c1", after: nil)])
        try mine.merge(theirs)
        #expect(mine.blocks == [.child(.subtask, ref: "s1", id: "c1"), .text("Pack warm socks and a hat and gloves", id: "b1")])
    }

    @Test func opsRoundTripAsJSON() throws {
        for c in fixtures.edits {
            let json = try JSONEncoder().encode(c.ops)
            #expect(try JSONDecoder().decode([PageEdit].self, from: json) == c.ops, "\(c.name)")
        }
    }

    /// Working out edits: from any case's start to any other's result, the edits get there.
    @Test func editsFromOneToAnother() throws {
        let all = fixtures.edits.flatMap { [$0.blocks, $0.result] } + fixtures.draws.map(\.blocks)
        for from in all {
            for to in all {
                let edits = PageText.edits(from: from, to: to)
                let doc = try PageDocument(blocks: from)
                try doc.apply(edits)
                #expect(doc.blocks == to, "\(from.map(\.id)) → \(to.map(\.id)): \(edits)")
                #expect(PageText.applying(edits, to: from) == to)
            }
        }
        // Nothing changed: no edits.
        for blocks in all { #expect(PageText.edits(from: blocks, to: blocks).isEmpty) }
        // One block moved: one move, the rest stay.
        let blocks: [PageBlock] = [.text("A", id: "a"), .child(.subtask, ref: "s1", id: "b"), .child(.subtask, ref: "s2", id: "c"), .text("D", id: "d")]
        #expect(PageText.edits(from: blocks, to: [blocks[1], blocks[2], blocks[3], blocks[0]]) == [.move(block: "a", after: "d")])
    }

    /// "[] " on an empty line: the subtask's block draws at once (its box, its title field),
    /// before its row is made; a row that's there already isn't drawn twice.
    @Test func aSubtaskTypedWithoutATitleDrawsAtOnce() {
        let made = SubtaskRecord(id: "s1", revision: 1, taskID: "t", listID: "l", title: "Taxi", completed: false, position: "a", createdByID: nil)
        let children = PageChildren(subtasks: [made]).adding(drafts: ["s1", "S2"], taskID: "t", listID: "l")
        #expect(children.subtasks.map(\.id) == ["s1", "S2"])
        #expect(children.subtasks.last?.title == "")
        let blocks: [PageBlock] = [.text("Plan", id: "a"), .child(.subtask, ref: "s1", id: "b"), .child(.subtask, ref: "s2", id: "c")]
        #expect(PageText.draw(blocks, children).map(\.blockID) == ["a", "b", "c", nil])
        // Without it the block draws nothing.
        #expect(PageText.draw(blocks, PageChildren(subtasks: [made])).map(\.blockID) == ["a", "b", nil])
        #expect(PageChildren(subtasks: [made]).adding(drafts: [], taskID: "t", listID: "l") == PageChildren(subtasks: [made]))
    }

    @Test func typingTurnsIntoBlocks() {
        #expect(PageText.subtaskPrefix("[] ")! == (false, ""))
        #expect(PageText.subtaskPrefix("[ ] Taxi")! == (false, "Taxi"))
        #expect(PageText.subtaskPrefix("- [ ] Taxi")! == (false, "Taxi"))
        #expect(PageText.subtaskPrefix("-[] Taxi")! == (false, "Taxi"))
        #expect(PageText.subtaskPrefix("[x] Pack")! == (true, "Pack"))
        #expect(PageText.subtaskPrefix("Buy [ ] milk") == nil)
        #expect(PageText.subtaskPrefix("[]") == nil)
        #expect(PageText.subtaskLine("[ ] Book flights")! == ("Book flights", false))
        #expect(PageText.stylePrefix("# Tiles")! == (.heading, 2))
        #expect(PageText.stylePrefix("## Tiles")! == (.subheading, 3))
        #expect(PageText.stylePrefix("- one")! == (.bullet, 2))
        #expect(PageText.stylePrefix("- [ ] one") == nil)
        #expect(PageText.stylePrefix("1. one")! == (.number, 3))
        #expect(PageText.stylePrefix("> one")! == (.quote, 2))
        #expect(PageText.linkLine("https://example.com/a") == "https://example.com/a")
        #expect(PageText.linkLine("example.com") == "https://example.com")
        #expect(PageText.linkLine("ann@example.com") == "mailto:ann@example.com")
        #expect(PageText.linkLine("not a link") == nil)
    }

    /// Two copies edited at once: typing in one block, and a block moved, both survive.
    @Test func concurrentTypingAndAMoveMerge() throws {
        let start = try PageDocument(blocks: [.text("Plan", id: "t1"), .child(.subtask, ref: "s1", id: "c1"), .child(.subtask, ref: "s2", id: "c2"), .text("End", id: "t2")])
        let phone = try PageDocument(bytes: start.save())
        let laptop = try PageDocument(bytes: start.save())
        try phone.apply([.setText(block: "t1", text: "Plan the trip")])
        try laptop.apply([.move(block: "c2", after: "t1"), .setText(block: "t1", text: "My plan")])
        try phone.merge(laptop)
        try laptop.merge(phone)
        #expect(phone.blocks == laptop.blocks)
        #expect(phone.blocks.map(\.id) == ["t1", "c2", "c1", "t2"])
        #expect(phone.blocks.first?.text?.contains("trip") == true && phone.blocks.first?.text?.contains("My") == true)
    }
}

/// Writing a page on one device, without a server.
struct PageEngineTests {
    func engine() async throws -> (SyncEngine, TaskRecord) {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Trip")
        let task = try await engine.createTask(listID: list.id, title: "Lisbon")
        return (engine, task)
    }

    @Test func anEmptyListItemOrHeadingIsSomethingOnThePage() async throws {
        // "- " on an empty page: a bullet with no words yet. Not made, it went at the next redraw.
        let (engine, task) = try await engine()
        let base = try await engine.editPage(taskID: task.id, from: nil, [.append([PageBlock.text("", style: .bullet, id: "b1")])])
        #expect(base != nil)
        #expect(try engine.store.page(forTask: task.id).map { try PageDocument(bytes: $0.body).blocks.first?.style } == .bullet)
    }

    @Test func thePageIsMadeTheFirstTimeThereIsSomethingOnIt() async throws {
        let (engine, task) = try await engine()
        #expect(try await engine.editPage(taskID: task.id, [.append([.text("  \n")])]) == nil)
        #expect(try engine.store.page(forTask: task.id) == nil)

        let subtask = try await engine.addSubtask(to: task.id, title: "Book flights")
        let page = try #require(try await engine.editPage(taskID: task.id, [.append([.text("Plan", id: "t1"), .child(.subtask, ref: subtask.id, id: "c1")])]))
        #expect(page.revision == 0 && page.taskID == task.id && page.listID == task.listID)
        #expect(page.plainText == "Plan\n[ ] Book flights")
        #expect(try engine.store.pending(.page, page.id)?.kind == .create)
        let stored = try #require(try engine.store.fetch(SubtaskRecord.self, id: subtask.id))
        #expect(try engine.store.drawPage(taskID: task.id) == [.text(.text("Plan", id: "t1")), .child(.subtask(stored), block: "c1"), .end])

        // Editing again edits the same page; an empty page stays.
        try await engine.editPage(taskID: task.id, [.remove(block: "t1"), .remove(block: "c1")])
        let again = try #require(try engine.store.page(forTask: task.id))
        #expect(again.id == page.id && again.blocks == [])
        #expect(try engine.store.drawPage(taskID: task.id) == [.child(.subtask(stored), block: nil), .end])

        try await engine.deletePage(page.id)
        #expect(try engine.store.page(forTask: task.id) == nil)
        #expect(try engine.store.pending(.page, page.id) == nil)  // never sent: nothing to delete on the server
    }

    /// A save writes only what changed since editing began, merged into the
    /// stored page; the next save adds only what's new.
    @Test func editingFromWhereEditingBeganKeepsAnEditMadeMeanwhile() async throws {
        let (engine, task) = try await engine()
        #expect(try await engine.editPage(taskID: task.id, from: nil, [.append([.text(" ")])]) == nil)
        let a = try await engine.addSubtask(to: task.id, title: "Flights")
        let b = try await engine.addSubtask(to: task.id, title: "Hotel")
        let made = try #require(try await engine.editPage(taskID: task.id, from: nil, [.append([
            .text("Pack light", id: "t1"), .child(.subtask, ref: a.id, id: "ca"), .child(.subtask, ref: b.id, id: "cb"), .text("Bring a book", id: "t2")])]))
        #expect(try engine.store.page(forTask: task.id)?.id == made.pageID)

        let base = try #require(try await engine.pageBase(taskID: task.id))
        // Meanwhile, a sync brings another device's edits: typing in t1, and cb moved first.
        try await engine.editPage(taskID: task.id, [.setText(block: "t1", text: "Pack light!"), .move(block: "cb", after: nil)])
        // I type in t1 too, from where I began.
        let next = try #require(try await engine.editPage(taskID: task.id, from: base, [.setText(block: "t1", text: "Pack very light")]))
        var page = try #require(try engine.store.page(forTask: task.id))
        #expect(page.blocks.map(\.id) == ["cb", "t1", "ca", "t2"])
        #expect(page.blocks[1].text == "Pack very light!")
        // The next save goes on from what this one wrote.
        try await engine.editPage(taskID: task.id, from: next, [.setText(block: "t2", text: "Bring two books")])
        page = try #require(try engine.store.page(forTask: task.id))
        #expect(page.blocks.map(\.text) == [nil, "Pack very light!", nil, "Bring two books"])
        #expect(page.plainText == "[ ] Hotel\nPack very light!\n[ ] Flights\nBring two books")

        // Unchanged: nothing written.
        let pendingBefore = try engine.store.pending(.page, page.id)
        let bodyBefore = page.body
        try await engine.editPage(taskID: task.id, from: try await engine.pageBase(taskID: task.id), [.setText(block: "t2", text: "Bring two books")])
        #expect(try engine.store.page(forTask: task.id)?.body == bodyBefore)
        #expect(try engine.store.pending(.page, page.id)?.kind == pendingBefore?.kind)
    }

    /// `wx subtask add`, the add_subtask tool and Tab on a to-do: the subtask is placed on
    /// the page at its end, after
    /// what no block placed yet, so nothing moves. No page yet makes one.
    @Test func aSubtaskAddedElsewhereIsPlacedOnThePage() async throws {
        let (engine, task) = try await engine()
        let a = try await engine.addSubtaskOnPage(to: task.id, title: "Flights")
        var page = try #require(try engine.store.page(forTask: task.id))
        #expect(page.blocks.map(\.kind) == [.subtask] && page.blocks[0].ref == a.id)

        // A page ending with writing, and a subtask from an older client no block places.
        try await engine.editPage(taskID: task.id, [.append([.text("Plan", id: "t1")])])
        let old = try await engine.addSubtask(to: task.id, title: "Hotel")
        let b = try await engine.addSubtaskOnPage(to: task.id, title: "Taxi")
        page = try #require(try engine.store.page(forTask: task.id))
        #expect(page.blocks.map(\.kind) == [.subtask, .text, .subtask, .subtask])
        #expect(page.blocks.compactMap(\.ref) == [a.id, old.id, b.id])
        #expect(try engine.store.unplacedChildren(taskID: task.id).isEmpty)
        #expect(page.plainText == "[ ] Flights\nPlan\n[ ] Hotel\n[ ] Taxi")
    }

    /// `wx page write` and the write_page tool: no page yet makes one (its
    /// children placed first); a page ending with writing gets a new line in
    /// that block; a page ending with a subtask gets a new text block after
    /// everything, with what no block placed placed before it.
    @Test func writingAtTheEndOfThePage() async throws {
        let (engine, task) = try await engine()
        let a = try await engine.addSubtask(to: task.id, title: "Flights")

        // No page yet: the subtask is placed, then the writing.
        let made = try #require(try await engine.writeAtEndOfPage(taskID: task.id, text: "Plan"))
        #expect(made.blocks.map(\.kind) == [.subtask, .text])
        #expect(made.blocks[0].ref == a.id && made.blocks[1].text == "Plan")

        // Ends with writing: a new line in that block, no new block.
        let more = try #require(try await engine.writeAtEndOfPage(taskID: task.id, text: "Pack light"))
        #expect(more.id == made.id)
        #expect(more.blocks.map(\.id) == made.blocks.map(\.id))
        #expect(more.blocks.last?.text == "Plan\nPack light")

        // Ends with a subtask, and another one no block places: that one is placed, then the writing.
        let b = try await engine.addSubtask(to: task.id, title: "Hotel")
        let c = try await engine.addSubtask(to: task.id, title: "Taxi")
        try await engine.editPage(taskID: task.id, [.append([.child(.subtask, ref: b.id, id: "cb")])])
        let after = try #require(try await engine.writeAtEndOfPage(taskID: task.id, text: "Bring a book"))
        #expect(after.blocks.map(\.kind) == [.subtask, .text, .subtask, .subtask, .text])
        #expect(after.blocks.compactMap(\.ref) == [a.id, b.id, c.id])
        #expect(after.blocks.last?.text == "Bring a book")
        #expect(after.plainText == "[ ] Flights\nPlan\nPack light\n[ ] Hotel\n[ ] Taxi\nBring a book")
        #expect(try engine.store.drawPage(taskID: task.id).last.map { if case .text = $0 { true } else { false } } == true)

        // An empty text block at the end takes the writing as it is, without a blank line.
        try await engine.editPage(taskID: task.id, [.append([.text("", id: "blank")])])
        let filled = try #require(try await engine.writeAtEndOfPage(taskID: task.id, text: "Last"))
        #expect(filled.blocks.last?.id == "blank" && filled.blocks.last?.text == "Last")

        // Lines that typing would turn into rows make them, placed where they were written.
        let rows = try #require(try await engine.writeAtEndOfPage(taskID: task.id, text: "## Also\n[x] Passport\nexample.com/map"))
        let passport = try #require(try engine.store.subtasks(forTask: task.id).first { $0.title == "Passport" })
        let map = try #require(try engine.store.links(forTask: task.id).first)
        #expect(passport.completed && map.url == "https://example.com/map")
        #expect(Array(rows.blocks.suffix(3).map { $0.ref ?? $0.text }) == ["Also", passport.id, map.id])
        #expect(rows.plainText.hasSuffix("Last\n## Also\n[x] Passport\nhttps://example.com/map"))
    }

    @Test func deletingAChildFromThePageRemovesItsBlock() async throws {
        let (engine, task) = try await engine()
        let s = try await engine.addSubtask(to: task.id, title: "Taxi")
        try await engine.editPage(taskID: task.id, [.append([.text("Top", id: "t1"), .child(.subtask, ref: s.id, id: "c1"), .text("Bottom", id: "t2")])])
        try await engine.deletePageChild(taskID: task.id, kind: .subtask, id: s.id)
        #expect(try engine.store.subtasks(forTask: task.id).isEmpty)
        #expect(try engine.store.page(forTask: task.id)?.blocks == [.text("Top\nBottom", id: "t1")])
    }

    /// Two devices started the to-do's page at once: when the other one's
    /// arrives, this one's blocks go at its end, sent as an edit of that page.
    @Test func aPageMadeHereFoldsIntoTheServersPageForTheSameToDo() async throws {
        let (engine, task) = try await engine()
        let mine = try #require(try await engine.editPage(taskID: task.id, [.append([.text("From the laptop", id: "l1")])]))

        let theirs = PageRecord(id: UUIDv7.generate(), revision: 3, taskID: task.id, listID: task.listID,
                                body: try PageDocument(blocks: [.text("From the phone", id: "p1")]).save(), plainText: "From the phone", createdByID: "them")
        var object = try theirs.json()
        object["type"] = .string("page")
        try engine.store.write { db in try SyncEngine.storeServerObject(db, .object(object), keepRevision: false) }

        let pages = try engine.store.fetchAll(PageRecord.self)
        #expect(pages.map(\.id) == [theirs.id])
        #expect(pages.first?.blocks == [.text("From the phone\nFrom the laptop", id: "p1")])
        #expect(pages.first?.plainText == "From the phone\nFrom the laptop")
        #expect(try engine.store.pending(.page, theirs.id)?.kind == .update)
        #expect(try engine.store.pending(.page, mine.id) == nil)
    }

    /// A 409 on an edit: the server's document merges into mine; both edits survive.
    @Test func aConflictMergesTheServersPageIn() async throws {
        let (engine, task) = try await engine()
        let page = try #require(try await engine.editPage(taskID: task.id, [.append([.text("Plan", id: "t1"), .divider(id: "d1"), .text("End", id: "t2")])]))
        let start = page.body
        try await engine.editPage(taskID: task.id, [.setText(block: "t1", text: "Plan it")])
        let server = try PageDocument(bytes: start)
        try server.apply([.setStyle(block: "t1", style: .heading), .remove(block: "d1")])
        var theirs = page
        theirs.revision = 7
        theirs.body = server.save()
        try engine.store.write { db in
            try SyncEngine.mergePageConflict(db, mine: try #require(try PageRecord.fetchOne(db, key: page.id)), theirs: .object(try theirs.json()))
        }
        let merged = try #require(try engine.store.page(forTask: task.id))
        #expect(merged.revision == 7)
        // My new title, their heading, and the divider gone; "End" stays writing (it isn't a heading).
        #expect(merged.blocks == [.text("Plan it", style: .heading, id: "t1"), .text("End", id: "t2")])
        #expect(merged.plainText == "# Plan it\nEnd")
    }
}

/// Pages against a running dev server (WX_SERVER_URL), like IntegrationTests.
@Suite(.enabled(if: serverURL != nil), .serialized)
struct PageIntegrationTests {
    @Test func pagesSyncMergeAndEditLive() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Trip")
        let task = try await phone.engine.createTask(listID: list.id, title: "Lisbon")
        let flights = try await phone.engine.addSubtask(to: task.id, title: "Book flights")
        let page = try #require(try await phone.engine.editPage(taskID: task.id, [.append([
            .text("Plan", id: "t1"), .child(.subtask, ref: flights.id, id: "c1"), .text("Pack light", id: "t2")])]))
        try await phone.engine.sync()
        #expect(try phone.store.allPending().isEmpty)

        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        #expect(try laptop.store.page(forTask: task.id)?.plainText == "Plan\n[ ] Book flights\nPack light")

        // Both edit offline from the same copy: the documents merge, nothing is lost.
        try await phone.engine.editPage(taskID: task.id, [.setText(block: "t1", text: "Lisbon plan")])
        try await laptop.engine.editPage(taskID: task.id, [.setText(block: "t2", text: "Pack light\nBring a book"), .move(block: "c1", after: nil)])
        try await phone.engine.sync()
        try await laptop.engine.sync()  // stale: 409, merge, retry
        try await phone.engine.sync()
        let expected = "[ ] Book flights\nLisbon plan\nPack light\nBring a book"
        #expect(try phone.store.page(forTask: task.id)?.plainText == expected)
        #expect(try laptop.store.page(forTask: task.id)?.plainText == expected)

        // Live: the phone types with the page open; the laptop sees it before anyone saves.
        let laptopSession = PageSession(engine: laptop.engine, transport: laptop.transport, pageID: page.id)
        let seen = Box<[PageBlock]>()
        try await laptopSession.open { blocks in seen.set(blocks) }
        let phoneSession = PageSession(engine: phone.engine, transport: phone.transport, pageID: page.id)
        try await phoneSession.open()
        try await phoneSession.edit([.setText(block: "t2", text: "Pack light\nBring a book\n(and sunscreen)")])
        for _ in 0..<50 where seen.get() == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(seen.get()?.contains { $0.text?.contains("(and sunscreen)") == true } == true)
        await laptopSession.close()
        await phoneSession.close()

        // Deleted on one device, gone on the other; the subtask stays.
        try await phone.engine.sync()
        try await phone.engine.deletePage(page.id)
        try await phone.engine.sync()
        try await laptop.engine.sync()
        #expect(try laptop.store.page(forTask: task.id) == nil)
        #expect(try laptop.store.subtasks(forTask: task.id).map(\.id) == [flights.id])
    }

    @Test func twoDevicesStartingThePageAtOnceEndUpWithOnePage() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Trip")
        let task = try await phone.engine.createTask(listID: list.id, title: "Lisbon")
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        try await phone.engine.editPage(taskID: task.id, [.append([.text("From the phone")])])
        try await laptop.engine.editPage(taskID: task.id, [.append([.text("From the laptop")])])
        try await phone.engine.sync()
        try await laptop.engine.sync()  // its create gets a 409; its blocks go at the end of the phone's page
        try await laptop.engine.sync()
        try await phone.engine.sync()

        for device in [phone, laptop] {
            let pages = try device.store.fetchAll(PageRecord.self)
            #expect(pages.count == 1)
            #expect(pages.first?.plainText == "From the phone\nFrom the laptop")
            #expect(try device.store.allPending().isEmpty)
        }
    }
}

/// `wx page write` refuses text whose line breaks came typed as the two characters `\n`.
struct TypedNewlineTests {
    @Test func linesTypedAsBackslashNAreCaught() {
        #expect(PageText.typedNewlines(#"## Plan\n- [ ] one\n- [ ] two"#))
        #expect(PageText.typedNewlines(#"one\ntwo"#))
    }

    @Test func realLineBreaksOrCodeAreLeftAlone() {
        #expect(!PageText.typedNewlines("## Plan\n- [ ] one"))
        // With a real line break, a \n is meant as written.
        #expect(!PageText.typedNewlines("Split on \\n\nthen join"))
        #expect(!PageText.typedNewlines(#"Split the lines on `\n` first"#))
        #expect(!PageText.typedNewlines("Plain words"))
        #expect(!PageText.typedNewlines(""))
    }
}
