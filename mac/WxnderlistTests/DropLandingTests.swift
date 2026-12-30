import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// A dropped to-do on its way to its row (TaskActions.Landing): its row is unseen only until it's
/// there, and however the landing ends, every row shows and nothing is left over the list.
@MainActor @Suite(.serialized) struct DropLandingTests {
    final class Fixture {
        let home: URL
        let model: AppModel
        let list: TaskListViewController
        let window: NSWindow
        let other: String

        @MainActor init() async throws {
            home = FileManager.default.temporaryDirectory.appendingPathComponent("drop-landing-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            // The app's folder, only while the model opens its store.
            let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
            setenv("WX_APP_HOME", home.path, 1)
            defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
            try #require(Account.directory.path == home.path)
            model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
            let trip = try await model.engine.createList(title: "Trip")
            for title in ["Pack", "Tickets", "Map"] { _ = try await model.engine.createTask(listID: trip.id, title: title) }
            other = try await model.engine.createList(title: "Home").id
            model.selection = .list(trip.id)
            list = TaskListViewController(model: model)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = list
            window.contentView?.wantsLayer = true
            window.setContentSize(NSSize(width: 600, height: 500))
            list.reload()
            list.table.layoutSubtreeIfNeeded()
        }

        /// Row 2 let go 30 points above and 12 right of its place.
        @MainActor func letGo() throws -> String {
            guard case .task(let task) = try #require(list.rows.dropFirst(2).first) else { throw CancellationError() }
            let frame = list.table.rect(ofRow: 2), picture = NSImage(size: frame.size)
            list.dragMorphs = [task.id: DragLook.Morph(rowFrame: frame, rowImage: picture, cardFrame: frame, cardImage: picture)]
            list.draggingBegan()
            list.beginLanding(moved: CGVector(dx: 12, dy: -30), holding: true)
            return task.id
        }

        @MainActor var unseen: [Int] {
            var rows: [Int] = []
            list.table.layoutSubtreeIfNeeded()
            list.table.enumerateAvailableRowViews { view, row in if view.alphaValue < 1 || view.isHidden { rows.append(row) } }
            return rows
        }

        @MainActor func close() {
            list.endLanding()
            window.close()
            model.stopListening()
            try? FileManager.default.removeItem(at: home)
        }
    }

    /// Dragged quickly: the window's rows step aside for the drag's own pictures, except on macOS 26, where
    /// they're all there is and stay with the pointer.
    @Test(arguments: [true, false]) func aQuickDragIsDrawnOnce(systemPlaces: Bool) async throws {
        let f = try await Fixture()
        defer { f.close() }
        guard case .task(let task) = try #require(f.list.rows.dropFirst(2).first) else { return }
        let frame = f.list.table.rect(ofRow: 2), picture = NSImage(size: frame.size)
        f.list.dragMorphs = [task.id: DragLook.Morph(rowFrame: frame, rowImage: picture, cardFrame: frame, cardImage: picture)]
        f.list.systemPlacesPictures = systemPlaces
        f.list.showUnderneath(moved: CGVector(dx: 0, dy: -0.5), elapsed: 1.0 / 120)
        let slow = try #require(f.list.liftLayers[task.id]?.frame)
        f.list.showUnderneath(moved: CGVector(dx: 40, dy: -60.5), elapsed: 1.0 / 120)
        let quick = f.list.liftLayers[task.id]?.frame
        if systemPlaces {
            #expect(quick == nil)
        } else {
            let at = try #require(quick)
            #expect(at.minX - slow.minX == 40 && abs(at.minY - slow.minY) == 60 && at.size == slow.size)
        }
        f.list.dragMorphs = [:]
        f.list.endLift()
    }

    /// Nothing unseen, nothing over the list, nothing still ticking.
    func expectOver(_ f: Fixture, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(f.list.landing == nil && f.list.heldPictures.isEmpty, sourceLocation: sourceLocation)
        #expect(f.list.table.enclosingScrollView?.contentView.alphaValue == 1, sourceLocation: sourceLocation)
        #expect(f.list.liftLayers.isEmpty, sourceLocation: sourceLocation)
        #expect(f.unseen.isEmpty, sourceLocation: sourceLocation)
        #expect(f.window.contentView?.layer?.sublayers?.contains { $0.zPosition >= 999 } != true, sourceLocation: sourceLocation)
    }

    @Test func theRowIsUnseenUntilItsToDoIsThere() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let id = try f.letGo()
        #expect(f.list.liftLayers[id]?.superlayer != nil)
        #expect(f.unseen == [2])
        f.list.draggingEnded()
        #expect(f.list.liftLayers[id]?.superlayer != nil && f.unseen == [2])
        // Drawn again on the way (a sync): a new view for the row, unseen as well.
        f.list.table.reloadData()
        #expect(f.unseen == [2])
        let deadline = ContinuousClock.now + .seconds(5)
        while f.list.landing != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        expectOver(f)
    }

    /// Its row moves while it's on its way (a sync): it goes on from where it is, without a jump.
    @Test func aRowThatMovesOnTheWayIsFollowed() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let id = try f.letGo()
        f.list.draggingEnded()
        let deadline = ContinuousClock.now + .seconds(5)
        while f.list.landing?.ways[id] == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        let way = try #require(f.list.landing?.ways[id])
        f.list.landing?.timer?.invalidate()
        try await f.model.engine.reorderTask(id, .top)
        f.list.reload()
        let next = try #require(f.list.landing?.ways[id])
        #expect(next.to.dy == way.to.dy - f.list.table.rect(ofRow: 2).minY + f.list.table.rect(ofRow: 0).minY)
        let turned = DragLook.landed(from: way.from, to: way.to, elapsed: next.since - way.since, reduced: Motion.reduced)
        #expect(abs(next.from.dy - turned.dy) < 0.001 && abs(next.from.dx - turned.dx) < 0.001)
        #expect(f.unseen == [0])
        try await Task.sleep(for: .seconds(DragLook.landDuration))
        f.list.drawLanding()
        expectOver(f)
    }

    @Test func anotherListEndsIt() async throws {
        let f = try await Fixture()
        defer { f.close() }
        _ = try f.letGo()
        f.list.draggingEnded()
        f.model.selection = .list(f.other)
        f.list.reload()
        expectOver(f)
    }

    @Test func aNewDragEndsIt() async throws {
        let f = try await Fixture()
        defer { f.close() }
        _ = try f.letGo()
        f.list.draggingEnded()
        f.list.tableView(f.list.table, draggingSession: NSDraggingSession(), willBeginAt: .zero, forRowIndexes: [])
        #expect(f.list.landing == nil && f.unseen.isEmpty)
        f.list.draggingEnded()
        expectOver(f)
    }
}
