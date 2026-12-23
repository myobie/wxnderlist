import Foundation
import Testing
@testable import WxCore

struct LimitsTests {
    @Test func theSameAsTheServer() throws {
        let file = Fixtures.directory.appendingPathComponent("limits.json")
        let shared = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        for child in Mirror(reflecting: Limits()).children {
            let name = try #require(child.label)
            let key = name.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
            #expect(shared[key] == child.value as? Int, "\(name)")
        }
    }
}

@Suite(.enabled(if: serverURL != nil), .serialized)
struct LimitsIntegrationTests {
    @Test func aFullListOrTodoSaysSoAndKeepsWhatWasThere() async throws {
        let ann = try await Device.signIn("ann")
        try await ann.engine.sync()
        let list = try await ann.engine.createList(title: "Small")
        let task = try await ann.engine.createTask(listID: list.id, title: "One")
        var limits = Limits()
        limits.tasksPerList = 1
        limits.commentsPerTask = 1
        limits.commentLength = 5
        limits.titleLength = 5
        limits.fileBytes = 2
        limits.listsPerPerson = 1
        await ann.engine.setLimits(limits)
        _ = try await ann.engine.addComment(to: task.id, text: "hi")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("too big".utf8).write(to: path)

        await #expect(throws: SyncEngine.EngineError.self) { try await ann.engine.createTask(listID: list.id, title: "Two") }
        await #expect(throws: SyncEngine.EngineError.self) { try await ann.engine.addComment(to: task.id, text: "x") }
        await #expect(throws: SyncEngine.EngineError.self) { try await ann.engine.attachFile(to: task.id, path: path.path, contentType: "text/plain") }
        await #expect(throws: SyncEngine.EngineError.self) { try await ann.engine.createList(title: "Two") }
        #expect(try ann.store.fetchAll(TaskRecord.self).filter { $0.listID == list.id }.map(\.title) == ["One"])
        #expect(try ann.store.comments(forTask: task.id).map(\.text) == ["hi"])
        #expect(try ann.store.files(forTask: task.id).isEmpty)
        let comment = try #require(try ann.store.comments(forTask: task.id).first)
        await #expect(throws: SyncEngine.EngineError.self) { try await ann.engine.editComment(comment.id, text: "much too long") }
        #expect(try ann.store.comments(forTask: task.id).map(\.text) == ["hi"])
        try await ann.engine.sync()
        #expect(try ann.store.hasPending() == false)
    }
}
