import Foundation
import Testing
@testable import Wxnderlist

/// A unit test that sets no folder of its own must not open the data of whoever runs it.
@MainActor struct TestDataFolderTests {
    @Test func withoutAFolderOfTheirOwnTestsGetATemporaryOne() {
        let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
        unsetenv("WX_APP_HOME")
        defer { if let was { setenv("WX_APP_HOME", was, 1) } }

        let temporary = FileManager.default.temporaryDirectory.path
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        for path in [Account.directory.path, Account.storePath, Account.file.path, Account.deviceIDFile.path] {
            #expect(path.hasPrefix(temporary), "outside the temporary folder: \(path)")
            #expect(!path.hasPrefix(real), "in the real data: \(path)")
        }
        // The last server is kept in the defaults only for the app's real folder.
        #expect(Account.customDirectory != nil)
    }
}
