import Foundation
import Testing
@testable import wx

/// A watch carries on as the new `wx` after an app update: only once another file is really there, and runs.
@Suite struct RelaunchTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wx-relaunch-\(UUID().uuidString)")

    func program(_ name: String, exits code: Int = 0) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try Data("#!/bin/sh\nexit \(code)\n".utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    @Test func aNewFileCountsOnceItHasSettled() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try program("old"), link = folder.appendingPathComponent("wx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        var running = try #require(ProgramFile(path: link.path))
        func look() -> Bool { running.isReplaced() }
        #expect([look(), look()] == [false, false])
        // The link on the PATH leads to the new app's.
        let new = try program("new")
        try FileManager.default.removeItem(at: link)
        #expect(look() == false)  // gone for a moment
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: new)
        #expect([look(), look()] == [false, true])  // the second look at it
        #expect(look())  // still, until it's been started
        // Another file at the same path.
        _ = try program("new", exits: 1)
        #expect([look(), look()] == [false, true])
        #expect(ProgramFile(path: folder.appendingPathComponent("none").path) == nil && ProgramFile(path: nil) == nil)
    }

    @Test func aFileThatDoesNotRunIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func works(_ file: URL) async throws -> Bool { try await #require(ProgramFile(path: file.path)).works() }
        #expect(try await works(program("good")))
        #expect(try await works(program("bad", exits: 3)) == false)
        let text = folder.appendingPathComponent("text")
        try Data("half a program".utf8).write(to: text)
        #expect(try await works(text) == false)
        // One that hangs is stopped.
        let stuck = try program("stuck")
        try Data("#!/bin/sh\nexec sleep 60\n".utf8).write(to: stuck)
        #expect(try await #require(ProgramFile(path: stuck.path)).works(limit: 0.3) == false)
        #expect(ProgramFile.current != nil)
    }

    @Test func theNameItWasCalledByIsFoundAsAShellDoes() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try program("wx")
        #expect(ProgramFile.called("wx", in: "/nowhere:\(folder.path)") == file.path)
        #expect(ProgramFile.called(file.path, in: "") == file.path)
        #expect(ProgramFile.called("wx", in: "/nowhere") == nil && ProgramFile.called("", in: folder.path) == nil)
    }
}
