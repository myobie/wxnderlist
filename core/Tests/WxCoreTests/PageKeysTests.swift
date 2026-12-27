import Foundation
import Testing
@testable import WxCore

/// The keys on a page: fixtures/pages.json, `keys` (the rules both apps follow).
@Suite struct PageKeysTests {
    struct Case: Decodable {
        let name: String
        let page: [String]
        let keys: [String]
        let after: [String]
        let selected: String?
        let after_selected: String?
        let links: [String: String]?
        let deleted: [String]?
        let plain: Bool?
    }

    struct File: Decodable { let keys: [Case] }

    static let cases: [Case] = (try? Fixtures.load("pages.json", as: File.self).keys) ?? []

    /// A line as the fixtures write it: "<block> <mark> <text>", `|` the caret, `{bold 4-6}` marks.
    static func parse(_ lines: [String]) -> (lines: [PageKeys.Line], caret: PageKeys.Caret) {
        let (out, caret, _) = parseSelection(lines)
        return (out, caret)
    }

    /// As `parse`, with `‖` the end of a selection from `|` (on a divider, link or file line,
    /// before its name is before it, after its name is after it).
    static func parseSelection(_ lines: [String]) -> (lines: [PageKeys.Line], caret: PageKeys.Caret, end: PageKeys.Caret?) {
        var out: [PageKeys.Line] = []
        var caret = PageKeys.Caret(line: 0, offset: 0)
        var end: PageKeys.Caret?
        for (i, raw) in lines.enumerated() {
            var s = raw
            var marks: [PageMark] = []
            while let m = s.firstMatch(of: #/ \{(\w+) (\d+)-(\d+)\}$/#) {
                marks.append(PageMark(PageMark.Name(rawValue: String(m.output.1))!, Int(m.output.2)!, Int(m.output.3)!))
                s = String(s[..<m.range.lowerBound])
            }
            let space = s.firstIndex(of: " ")!
            let block = String(s[..<space])
            var rest = String(s[s.index(after: space)...])
            let line: PageKeys.Line
            func text(_ prefix: String) -> String {
                var t = String(rest.dropFirst(prefix.count))
                if let bar = t.firstIndex(of: "|") {
                    caret = PageKeys.Caret(line: i, offset: (String(t[..<bar]) as NSString).length)
                    t.remove(at: bar)
                }
                if let bar = t.firstIndex(of: "‖") {
                    end = PageKeys.Caret(line: i, offset: (String(t[..<bar]) as NSString).length)
                    t.remove(at: bar)
                }
                return t
            }
            let bare = rest.replacingOccurrences(of: "|", with: "").replacingOccurrences(of: "‖", with: "")
            for (marker, isEnd) in [("|", false), ("‖", true)] where ["---", "link", "file"].contains(bare) && rest.contains(marker) {
                let at = PageKeys.Caret(line: i, offset: rest.hasPrefix(marker) ? 0 : 1)
                if isEnd { end = at } else { caret = at }
                rest = rest.replacingOccurrences(of: marker, with: "")
            }
            if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") {
                line = .subtask(text("[ ] "), ref: "row-" + block, done: rest.hasPrefix("[x]"), block: block)
            } else if rest == "---" || rest == "link" || rest == "file" {
                let kind: PageBlock.Kind = rest == "---" ? .divider : rest == "link" ? .link : .file
                line = PageKeys.Line(block: block, kind: kind, ref: kind == .divider ? nil : "row-" + block)
            } else {
                let mark = String(rest.prefix { $0 != " " })
                let style: PageBlock.Style? = ["¶": nil, "#": .heading, "##": .subheading, "-": .bullet, "1.": .number, ">": .quote][mark]!
                if rest == mark { rest += " " }
                line = .text(text(mark + " "), style: style, marks: marks, block: block)
            }
            out.append(line)
        }
        return (out, caret, end)
    }

    /// Lines with their blocks and rows named by where they first appear (b1, b2…; r1, r2…), as fixture strings.
    static func render(_ lines: [PageKeys.Line], caret: PageKeys.Caret, names: inout [String: String], rows: inout [String: String]) -> [String] {
        lines.enumerated().map { i, l in
            let block = names[l.block] ?? { let n = "b\(names.count + 1)"; names[l.block] = n; return n }()
            if let ref = l.ref, rows[ref] == nil { rows[ref] = "r\(rows.count + 1)" }
            var text = l.text
            if i == caret.line {
                let ns = text as NSString
                text = ns.substring(to: min(caret.offset, ns.length)) + "|" + ns.substring(from: min(caret.offset, ns.length))
            }
            let mark: String
            switch l.kind {
            case .subtask: mark = l.done ? "[x]" : "[ ]"
            case .divider: return "\(block) ---"
            case .link, .note: return "\(block) link\(l.ref.flatMap { rows[$0] }.map { "=" + $0 } ?? "")"
            case .file: return "\(block) file"
            case .text:
                switch l.style {
                case nil: mark = "¶"
                case .heading: mark = "#"
                case .subheading: mark = "##"
                case .bullet: mark = "-"
                case .number: mark = "1."
                case .quote: mark = ">"
                }
            }
            let marks = l.marks.map { " {\($0.name.rawValue) \($0.start)-\($0.end)}" }.joined()
            return "\(block) \(mark) \(text)\(marks)"
        }
    }

    @Test func theFixturesHaveCases() {
        #expect(Self.cases.count > 50)
    }

    @Test(arguments: cases.map(\.name)) func keys(_ name: String) throws {
        let c = try #require(Self.cases.first { $0.name == name })
        let (lines, caret, end) = Self.parseSelection(c.page)
        var state = PageKeys.State(lines: lines, caret: caret, selected: c.selected)
        var n = 0
        let newID = { () -> String in n += 1; return "n\(n)" }
        var links: [String: String] = [:]
        var lastPlain = false
        var keys = c.keys
        if let end {
            // A selection: the first key (Backspace or Delete) deletes it.
            keys.removeFirst()
            switch PageKeys.deleting(from: caret, to: end, state) {
            case .plain: lastPlain = true
            case .changed(let change): state = change.state
            }
        }
        for key in keys {
            let k: PageKeys.Key = switch key {
            case "return": .return
            case "backspace": .backspace
            case "delete": .delete
            case "tab": .tab
            case "backtab": .backtab
            default: key.hasPrefix("paste:") ? .paste(String(key.dropFirst(6))) : .type(key)
            }
            switch PageKeys.press(k, state, newID: newID) {
            case .plain:
                state = PageKeys.plainly(k, state)
                lastPlain = true
            case .changed(let change):
                state = change.state
                links.merge(change.links) { _, b in b }
                lastPlain = false
            }
        }
        // Expected and got, each with its own names in order of appearance.
        let (want, wantCaret) = Self.parse(c.after)
        var wantNames: [String: String] = [:], wantRows: [String: String] = [:]
        var gotNames: [String: String] = [:], gotRows: [String: String] = [:]
        // Links: by the block that holds them (expected names a block, the change a row).
        let expectedLines = Self.render(want, caret: wantCaret, names: &wantNames, rows: &wantRows)
        let gotLines = Self.render(state.lines, caret: state.caret, names: &gotNames, rows: &gotRows)
        #expect(gotLines == expectedLines, "\(name)")
        let wantSelected = c.after_selected.map { wantNames[$0] ?? $0 }
        let gotSelected = state.selected.map { gotNames[$0] ?? $0 }
        #expect(gotSelected == wantSelected, "\(name): selected")
        let wantLinks = Dictionary(uniqueKeysWithValues: (c.links ?? [:]).map { (wantRows["row-" + $0.key] ?? $0.key, $0.value) })
        // A link a later key took back (Backspace undoing it) is no row on the page any more.
        let refsLeft = Set(state.lines.compactMap(\.ref))
        let gotLinks = Dictionary(uniqueKeysWithValues: links.filter { refsLeft.contains($0.key) }.map { (gotRows[$0.key] ?? $0.key, $0.value) })
        #expect(gotLinks == wantLinks, "\(name): links")
        if let deleted = c.deleted {
            let removed = PageKeys.removedRows(from: lines, to: state.lines).map(\.ref)
            #expect(Set(removed) == Set(deleted.map { "row-" + $0 }), "\(name): rows deleted")
        }
        #expect(lastPlain == (c.plain ?? false), "\(name): the last key is \(lastPlain ? "plain" : "the page's")")
    }

    /// Tab on a selection: each item in it, the ends where they were in the words; other lines stay.
    @Test func tabOnSeveralItems() throws {
        let (lines, a, end) = Self.parseSelection(["A - Fr|uit", "A - Apples", "P ¶ Then", "B 1. Pe‖ars", "B 1. Figs"])
        let to = try #require(end)
        let deeper = try #require(PageKeys.indenting(by: 1, from: a, to: to, PageKeys.State(lines: lines, caret: a)))
        #expect(deeper.state.lines.map(\.text) == ["\tFruit", "\tApples", "Then", "\tPears", "Figs"])
        #expect(deeper.from == PageKeys.Caret(line: 0, offset: 3))
        #expect(deeper.to == PageKeys.Caret(line: 3, offset: 3))
        let back = try #require(PageKeys.indenting(by: -1, from: deeper.from, to: deeper.to, deeper.state))
        #expect(back.state.lines == lines && back.from == a && back.to == to)
        // A line the selection only reaches the start of isn't in it.
        let first = try #require(PageKeys.indenting(by: 1, from: a, to: PageKeys.Caret(line: 1, offset: 0), PageKeys.State(lines: lines, caret: a)))
        #expect(first.state.lines.map(\.text) == ["\tFruit", "Apples", "Then", "Pears", "Figs"])
        #expect(PageKeys.indenting(by: 1, from: PageKeys.Caret(line: 2, offset: 0), to: PageKeys.Caret(line: 2, offset: 4), PageKeys.State(lines: lines, caret: a)) == nil)
    }

    @Test func numbersCountWithinTheirLevel() {
        var n = PageText.Numbering()
        #expect([0, 1, 1, 2, 1, 0, 1].map { n.next(block: "a", level: $0) } == [1, 1, 2, 1, 3, 2, 1])
        #expect(n.next(block: "b", level: 0) == 1)
        #expect((0...3).map { PageText.marker(.bullet, level: $0, number: 9) } == ["•", "◦", "▪\u{FE0E}", "•"])
        #expect(PageText.marker(.number, level: 1, number: 2) == "2.")
    }

    @Test func theCaretGoesPastAnItemsTabs() {
        let text = "Fruit\n\t\tApples"
        #expect(PageFlat.pastTabs(7, from: 8, in: text) == 5)   // ← from the words
        #expect(PageFlat.pastTabs(6, from: 0, in: text) == 8)
        #expect(PageFlat.pastTabs(7, from: 14, in: text) == 8)
        #expect(PageFlat.pastTabs(8, from: 9, in: text) == nil)
        #expect(PageFlat.pastTabs(0, from: 1, in: "\tFruit") == 1)
        #expect(PageFlat.pastTabs(1, from: 0, in: "a\tb") == nil)
    }

    /// The lines a page draws and the blocks they are again.
    @Test func linesAndBlocksRoundTrip() {
        let blocks: [PageBlock] = [
            .text("Intro\nSecond", marks: [PageMark(.bold, 6, 9)], id: "a"),
            .child(.subtask, ref: "s1", id: "s"),
            .divider(id: "d"),
            .text("One\nTwo", style: .bullet, id: "b"),
            .child(.subtask, ref: "gone", id: "g"),
        ]
        let children = PageChildren(subtasks: [SubtaskRecord(id: "s1", revision: 1, taskID: "t", listID: "l", title: "Pack", completed: true, position: "a", createdByID: nil)])
        let lines = PageKeys.lines(blocks, children)
        #expect(lines.map(\.text) == ["Intro", "Second", "Pack", "", "One", "Two"])
        #expect(lines[1].marks == [PageMark(.bold, 0, 3)])
        #expect(lines[2].done)
        // A block that drew nothing (a subtask whose row is gone) stays where it was.
        let back = PageKeys.blocks(lines, keeping: blocks, drawn: Set(["a", "s", "d", "b"]))
        #expect(back == blocks)
        #expect(PageKeys.caret(block: "a", offset: 8, in: lines) == PageKeys.Caret(line: 1, offset: 2))
        #expect(PageKeys.caret(block: "a", offset: 5, in: lines) == PageKeys.Caret(line: 0, offset: 5))
        #expect(PageKeys.offset(of: PageKeys.Caret(line: 5, offset: 1), in: lines)! == ("b", 5))
    }
}
