import AppKit
import Testing
@testable import WxCore
@testable import Wxnderlist

/// Temporary: pictures for the pull request.
extension ListChatViewTests {
    func picture(_ name: String) async throws {
        model.storeChanged()
        await turn()
        await turn()
        let view = try #require(controller.window?.contentView?.superview)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let folder = URL(fileURLWithPath: "/tmp/wx-list-chat-pictures")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
    }

    @Test func pictures() async throws {
        for (i, title) in ["Book the cabin", "Pick up the rental car", "Buy firewood", "Shop for breakfast", "Pack the tent", "Charge the lanterns"].enumerated() {
            let id = try await model.engine.createTask(listID: list, title: title).id
            try await model.engine.updateTask(id) { $0.assigneeID = i == 1 || i == 2 ? "ben" : "ann"; $0.dueDate = "2027-01-01" }
        }
        let tasks = try model.store.read { db in try TaskRecord.fetchAll(db) }
        let car = try #require(tasks.first { $0.title == "Pick up the rental car" }?.id), wood = try #require(tasks.first { $0.title == "Buy firewood" }?.id)
        for mode in ["light", "dark"] {
            try await model.engine.setSetting("appearance", mode)
            try await model.store.write { db in try db.execute(sql: "DELETE FROM messages") }
            model.chatOpen = false
            try await picture("closed-\(mode)")
            model.chatOpen = true
            try await picture("empty-\(mode)")
            try says("ann", "@Claude split what’s still open between Ben and me, and get it all done by Friday.", ago: 4000)
            try says("claude", "Ben has the [rental car](wx://task/\(car)) and the [firewood](wx://task/\(wood)), you have the other four. All six are due Friday.", ago: 3900)
            try says("ben", "Works for me. The cabin is booked too.", ago: 3000)
            let asked = try says("ann", "@Claude we’re four for breakfast on both days. Can you plan it?", ago: 40)
            try await model.store.write { db in try db.execute(sql: "UPDATE messages SET picked_up = ? WHERE id = ?", arguments: ["{\"claude\":\"\(ISO8601DateFormatter().string(from: Date()))\"}", asked]) }
            try await picture("working-\(mode)")
            // Ten minutes ago: after what Claude last said, or that would have answered it.
            try await model.store.write { db in try db.execute(sql: "UPDATE messages SET picked_up = NULL, created_at = ? WHERE id = ?", arguments: [ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600)), asked]) }
            try await picture("waiting-\(mode)")
        }
        try await model.store.write { [list] db in
            try db.execute(sql: "DELETE FROM messages")
            try db.execute(sql: "DELETE FROM list_memberships WHERE list_id = ? AND user_id = 'claude'", arguments: [list])
        }
        try await model.engine.setSetting("appearance", "light")
        chat.agentOffers = { _ in [.add(id: "claude", name: "Claude")] }
        try await picture("no-agent-light")
    }
}
