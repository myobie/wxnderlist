import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The filter pills on the move, in the real list without its window on screen: the clock stands
/// still and is set by hand, and what the layers show then is read and drawn.
@MainActor @Suite(.serialized) struct PillMotionTests {
    @MainActor final class Row {
        let f: DropLandingTests.Fixture
        let bar: PillRow
        var now = 1000.0

        init(dark: Bool = false) async throws {
            f = try await DropLandingTests.Fixture()
            bar = f.list.filterBar
            guard case .list(let id)? = f.model.selection else { throw CancellationError() }
            for tag in ["#car", "#food", "#gear"] {
                _ = try await f.model.engine.createTask(listID: id, title: "To do " + tag)
                _ = try await f.model.engine.addItem("Link \(tag) https://example.com/\(tag.dropFirst())", toList: id)
            }
            // The account's own setting, so it's the same whatever this Mac is set to.
            try await f.model.engine.setSetting("appearance", dark ? "dark" : "light")
            f.model.applyAppAppearance()
            f.model.paletteCache = nil
            f.list.reload()
            settle()
            Motion.watched = true
            bar.wantsLayer = true
            bar.layer?.speed = 0
            bar.layer?.timeOffset = now
        }

        func close() {
            Motion.watched = false
            NSApp.appearance = nil
            f.close()
        }

        func settle() {
            f.list.view.layoutSubtreeIfNeeded()
            f.window.displayIfNeeded()
            CATransaction.flush()
        }

        func at(_ time: Double) {
            now += time
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.layer?.timeOffset = now
            CATransaction.commit()
            CATransaction.flush()
        }

        func click(_ id: String) throws {
            try #require(pill(id)).performClick(nil)
            f.list.reload()
            settle()
        }

        func pill(_ id: String) -> PillButton? { bar.subviews.compactMap { $0 as? PillButton }.first { $0.identifier?.rawValue == id } }

        /// The row as it's on screen now, twice its size.
        func picture() throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 1000, height: 60, bitsPerComponent: 8, bytesPerRow: 4000,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(f.model.palette.bgBase.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 60))
            context.scaleBy(x: 2, y: 2)
            context.translateBy(x: 4, y: 2)
            let layer = try #require(bar.layer)
            (layer.presentation() ?? layer).render(in: context)
            return try #require(context.makeImage())
        }

        /// Frames of a move, 60 a second, each through `look`.
        func frames(_ look: (Double) throws -> Void) rethrows {
            try look(0)
            for i in 1...18 {
                at(1.0 / 60)
                try look(Double(i) / 60)
            }
        }
    }

    func width(_ seen: PillButton.Seen) -> CGFloat { seen.path?.boundingBox.width ?? 0 }

    /// From one frame to the next, always the same way and never far.
    func gradual(_ values: [CGFloat], most: Double = 0.2) -> Bool {
        let steps = zip(values, values.dropFirst()).map { $1 - $0 }, whole = abs(values.last! - values.first!)
        return whole > 0 && (steps.allSatisfy { $0 >= -0.001 } || steps.allSatisfy { $0 <= 0.001 }) && steps.allSatisfy { abs($0) <= whole * most }
    }

    @Test(arguments: [false, true]) func joiningAKindChangesThePillsThatAreThere(dark: Bool) async throws {
        let row = try await Row(dark: dark)
        defer { row.close() }
        try row.click("tag:food")
        row.at(1)
        let food = try #require(row.pill("tag:food")), links = try #require(row.pill("links")), clear = try #require(row.pill("clear"))
        let still = try row.picture()
        try row.click("links")
        #expect(row.pill("tag:food") === food && row.pill("links") === links && row.pill("clear") === clear)
        // The first frame is what was there.
        #expect(try row.picture().dataProvider?.data == still.dataProvider?.data)
        var x: [CGFloat] = [], tag: [CGFloat] = [], kind: [CGFloat] = [], gaps: [CGFloat] = [], fill: [CGFloat] = [], ink: [CGFloat] = [], end: [CGFloat] = []
        row.frames { _ in
            let a = food.seen, b = links.seen
            x.append(b.x); tag.append(width(a)); kind.append(width(b)); gaps.append(b.x - a.x - width(a))
            fill.append(b.fill!.components![1]); ink.append(b.ink!.components![0])
            end.append(width(b) - b.wordsX - links.glyphSize.width)
        }
        for (name, values) in [("place", x), ("the tag's width", tag), ("the kind's width", kind), ("gap", gaps), ("fill", fill), ("ink", ink)] {
            #expect(gradual(values), "\(name): \(values)")
        }
        #expect(tag.first! - tag.last! == 2 && kind.first! - kind.last! == 2 && abs(gaps.last! - PillButton.cutGap) < 0.01)
        // The words stay as far from the round end.
        #expect(end.allSatisfy { abs($0 - PillButton.sidePadding) < 0.01 }, "\(end)")
        // One outline and one set of words, ours: AppKit draws no title over them.
        #expect([food, links].allSatisfy { $0.subviews.isEmpty && $0.layer?.sublayers?.count == 2 && $0.cell?.title == "" })
        // The last frame is what a row drawn anew shows.
        row.at(1)
        let fresh = try await Row(dark: dark)
        defer { fresh.close() }
        fresh.f.model.itemFilter = ItemFilter(id: "tag:food|links")
        fresh.f.list.reload()
        fresh.settle()
        let (a, b) = try (Data(row.picture().dataProvider!.data! as Data), Data(fresh.picture().dataProvider!.data! as Data))
        let off = zip(a, b).enumerated().filter { $1.0 != $1.1 }
        #expect(off.isEmpty, "\(off.count) off, most \(off.map { abs(Int($1.0) - Int($1.1)) }.max() ?? 0), at x \(Set(off.map { ($0.offset % 4000) / 8 }).sorted())")
    }

    @Test func nothingPassesOverAPillThatStays() async throws {
        let row = try await Row()
        defer { row.close() }
        for id in ["links", "tag:food", "links", "todos", "tag:food", "clear", "tag:gear", "links", "clear"] {
            let there = row.bar.pills
            try row.click(id)
            row.frames { time in
                let seen = row.bar.pills.filter { there.contains($0) }.map(\.seen).filter { $0.opacity > 0.99 }.sorted { $0.x < $1.x }
                for (a, b) in zip(seen, seen.dropFirst()) { #expect(b.x - a.x - width(a) > 1.9, "\(id) at \(time)") }
            }
            row.at(1)
        }
    }

    @Test func aClickInTheMiddleGoesOnFromWhatIsThere() async throws {
        let row = try await Row()
        defer { row.close() }
        try row.click("tag:food")
        row.at(1)
        for (id, after) in [("links", 0.09), ("links", 0.12), ("links", 0.05), ("tag:food", 0.14), ("clear", 0.1)] {
            try row.click(id)
            row.at(after)
            let next = ["links": "links", "tag:food": "clear", "clear": "tag:gear"][id]!
            guard row.pill(next)?.leaves == false else { continue }
            let there = row.bar.pills.map { ($0, $0.seen) }.filter { $0.1.opacity > 0 }
            try row.click(next)
            for (pill, before) in there {
                let now = pill.seen
                #expect(abs(now.x - before.x) < 0.01 && abs(now.opacity - before.opacity) < 0.01, "\(id), then \(next): \(pill.title) \(before.x) \(now.x)")
                // A pill that goes keeps its last look; one that stays goes on from it.
                if !pill.leaves { #expect(abs(width(now) - width(before)) < 0.01 && abs(now.wordsX - before.wordsX) < 0.01, "\(pill.title)") }
            }
            row.at(1)
        }
    }

    @Test func whatGoesCantBeClickedAndIsTakenOut() async throws {
        let row = try await Row()
        defer { row.close() }
        row.bar.layer?.speed = 1
        row.bar.layer?.timeOffset = 0
        row.settle()
        try row.click("tag:food")
        let car = try #require(row.pill("tag:car"))
        #expect(car.leaves && !car.isEnabled && !car.isAccessibilityElement() && car.hitTest(car.frame.origin) == nil)
        #expect(!row.bar.pills.contains(car))
        for _ in 0..<40 where car.superview != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(car.superview == nil && row.bar.subviews.count == row.bar.pills.count)
    }

    @Test func withReduceMotionOnlyColoursAndFadesChange() async throws {
        let row = PillRow(frame: NSRect(x: 0, y: 0, width: 400, height: 26))
        func show(_ ids: [String], on: Set<String>, moves: Bool) {
            row.show(ids, moves: moves, inPlace: true) { _ in PillButton() } update: { pill, id in
                pill.cut = on.count < 2 ? .none : id == "a" ? .right : .left
                pill.fill = on.contains(id) ? .red : .gray
                pill.say(id, font: .systemFont(ofSize: 12), ink: .black)
                pill.state = on.contains(id) ? .on : .off
            }
        }
        show(["a", "b", "c"], on: ["a"], moves: false)
        show(["a", "c"], on: ["a", "c"], moves: true)
        let c = try #require(row.pills.last)
        #expect(Set(c.outline.animationKeys() ?? []) == ["fillColor"] && c.words.animationKeys() == nil && c.layer?.animation(forKey: "transform.translation.x") == nil)
    }

    @Test func groupBysColoursChangeOverTheSameTime() async throws {
        let row = try await Row()
        defer { row.close() }
        let button = row.f.list.groupPill, view = try #require(row.f.model.groupedView)
        #expect(!button.moving)
        try await row.f.model.engine.setGrouping(view, .date)
        row.f.list.reload()
        #expect(button.outline.animation(forKey: "fillColor")?.duration == PillMoves.duration && button.words.animation(forKey: "backgroundColor")?.duration == PillMoves.duration)
        #expect(button.fill == row.f.model.palette.groupFill)
    }
}
