import Foundation
import Testing
@testable import WxCore

/// A picture whose download fails the first time still comes, while it's on screen.
struct PictureRetryTests {
    actor Tries {
        var count = 0
        var waits: [Duration] = []
        func attempt(failing: Int, with error: any Error & Sendable) throws -> String {
            count += 1
            if count <= failing { throw error }
            return "picture"
        }
        func waited(_ time: Duration) { waits.append(time) }
    }

    @Test func triesAgainUntilItComes() async {
        let tries = Tries()
        let got = await FileCache.untilItWorks(wait: { await tries.waited($0) }) { try await tries.attempt(failing: 3, with: SyncEngine.EngineError.offline) }
        #expect(got == "picture")
        #expect(await tries.waits == [.seconds(1), .seconds(2), .seconds(4)])
    }

    @Test func stopsWhenTheServerRefuses() async {
        let tries = Tries()
        let got = await FileCache.untilItWorks(wait: { await tries.waited($0) }) { try await tries.attempt(failing: .max, with: ApiError(status: 404, body: "gone")) }
        #expect(got == nil)
        #expect(await tries.count == 1)
    }

    @Test func stopsAfterAsManyTriesAsAsked() async {
        let tries = Tries()
        let got = await FileCache.untilItWorks(tries: 3, wait: { await tries.waited($0) }) { try await tries.attempt(failing: .max, with: SyncEngine.EngineError.offline) }
        #expect(got == nil)
        #expect(await tries.count == 3)
    }

    @Test func stopsWhenItsNoLongerShown() async {
        let tries = Tries()
        let got = await FileCache.untilItWorks(wait: { _ in throw CancellationError() }) { try await tries.attempt(failing: .max, with: SyncEngine.EngineError.offline) }
        #expect(got == nil)
        #expect(await tries.count == 1)
    }
}
