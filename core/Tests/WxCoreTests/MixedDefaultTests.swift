import Foundation
import Testing
@testable import WxCore

struct MixedDefaultTests {
    /// `wx mcp` tells assistants exactly what the server does (fixtures/mcp_instructions.txt).
    @Test func mcpInstructionsMatchTheSharedText() throws {
        let fixture = try String(contentsOf: Fixtures.directory.appendingPathComponent("mcp_instructions.txt"), encoding: .utf8)
        #expect(MCPInstructions.text == fixture.trimmingCharacters(in: .newlines))
        let chat = try String(contentsOf: Fixtures.directory.appendingPathComponent("mcp_instructions_chat.txt"), encoding: .utf8)
        #expect(MCPInstructions.text(chats: true) == fixture.trimmingCharacters(in: .newlines) + "\n\n" + chat.trimmingCharacters(in: .newlines))
        #expect(MCPInstructions.text(chats: false) == MCPInstructions.text)
    }

    /// A title is at most 255 characters: one cut to fit when made or renamed here.
    @Test func titlesAreCutToFit() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Long")
        let long = String(repeating: "é", count: 300)
        let task = try await engine.createTask(listID: list.id, title: long)
        #expect(task.title.count == TaskRecord.maxTitle)
        try await engine.updateTask(task.id) { $0.title = long + "!" }
        #expect(try store.fetch(TaskRecord.self, id: task.id)?.title.count == TaskRecord.maxTitle)
    }

    /// The filter pills show only when a list's open items are of two kinds or
    /// more. Completed items don't count: they're always to-dos, tucked away.
    @Test func pillsOnlyForTwoKindsOfOpenItems() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Reading")
        func bar() throws -> ItemFilter.Bar { ItemFilter.bar(for: try store.tasks(inList: list.id), chosen: .all, smart: nil, store: store) }
        func pills() throws -> [String] { try bar().pills.map(\.filter.id) }

        #expect(try pills() == [])  // empty
        _ = try await engine.addItem("Grout colours https://example.com/grout", toList: list.id)
        _ = try await engine.addItem("Tiles https://example.com/tiles", toList: list.id)
        #expect(try pills() == [])  // only links
        let done = try await engine.createTask(listID: list.id, title: "Order samples")
        try await engine.updateTask(done.id) { $0.completed = true }
        #expect(try pills() == [])  // links, and a completed to-do: still one kind showing
        let open = try await engine.createTask(listID: list.id, title: "Call the tiler")
        #expect(try pills() == ["todos", "links"])
        #expect(try bar().pills.map(\.count) == [1, 2])  // open items
        try await engine.updateTask(open.id) { $0.completed = true }
        #expect(try pills() == [])
    }
}
