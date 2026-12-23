import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import WxCore

/// One rule for what people are told when something fails (the Mac and the iPhone both call
/// it): plain words, no status codes, no Swift values; Offline only when the server can't be reached.
@Suite struct UserFacingErrorTests {
    struct Unknown: Error {}
    struct Worded: LocalizedError { var errorDescription: String? { "The picture is too big." } }

    @Test func theServersWordsComeFirst() {
        let error = ApiError(status: 422, body: ["error": "invalid", "message": "A name can't be empty."])
        #expect(UserFacingError.words(for: error) == "A name can't be empty.")
    }

    @Test func noStatusCodesOrSwiftValues() {
        for status in [400, 401, 403, 404, 409, 422, 429, 500, 502, 503] {
            let words = UserFacingError.words(for: ApiError(status: status, body: ["error": "invalid"]))
            #expect(!words.contains(String(status)), "\(status): \(words)")
            #expect(!words.contains("invalid"), "\(status): \(words)")
            #expect(words.first?.isUppercase == true && words.hasSuffix("."), "\(status): \(words)")
        }
        #expect(UserFacingError.words(for: ApiError(status: 503, body: [:])) == "The server had a problem. Try again later.")
        #expect(UserFacingError.words(for: Unknown()) == "That didn't work. Try again.")
        #expect(UserFacingError.words(for: NSError(domain: "WxCore.Thing", code: 1)) == "That didn't work. Try again.")
        #expect(UserFacingError.words(for: SyncEngine.EngineError.notFound("0190-abc")) == "That isn't there any more.")
        #expect(UserFacingError.words(for: PhoenixClient.ClientError.joinFailed("{\"reason\":\"unauthorized\"}")) == "The server didn't let this device in. Try signing in again.")
    }

    @Test func ownWordsAreKept() {
        #expect(UserFacingError.words(for: Worded()) == "The picture is too big.")
        #expect(UserFacingError.words(for: SyncEngine.EngineError.invalid("Only to-dos can be completed")) == "Only to-dos can be completed")
    }

    @Test func unreachableIsOnlyNoConnection() {
        let unreachable: [Error] = [
            SyncEngine.EngineError.offline,
            PhoenixClient.ClientError.notConnected, PhoenixClient.ClientError.timeout, PhoenixClient.ClientError.closed,
            URLError(.notConnectedToInternet), URLError(.timedOut), URLError(.cannotConnectToHost), URLError(.networkConnectionLost),
            NSError(domain: NSURLErrorDomain, code: URLError.cannotFindHost.rawValue),
            POSIXError(.ECONNREFUSED),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.Code.ENOTCONN.rawValue)),
        ]
        for error in unreachable {
            #expect(UserFacingError.isUnreachable(error), "\(error)")
            #expect(UserFacingError.words(for: error) == "Needs a connection to the server.")
        }
        let reachable: [Error] = [
            ApiError(status: 500, body: [:]), ApiError(status: 401, body: [:]),
            PhoenixClient.ClientError.joinFailed("no"), URLError(.badServerResponse), Unknown(),
            SyncEngine.EngineError.notFound("x"),
        ]
        for error in reachable { #expect(!UserFacingError.isUnreachable(error), "\(error)") }
    }

    @Test func syncSaysOfflineOnlyWhenItIs() {
        #expect(UserFacingError.syncStatus(for: URLError(.notConnectedToInternet))
                == .offline("Can't reach the server. Changes stay on this device and are sent when it's back."))
        #expect(UserFacingError.syncStatus(for: ApiError(status: 500, body: ["error": "oops", "ref": "abc"])) == .failed("Couldn't sync. Trying again."))
        #expect(SyncIndicator.look(UserFacingError.syncStatus(for: ApiError(status: 500, body: [:])), lastStarted: nil)
                == .couldntSync("Couldn't sync. Trying again."))
        #expect(SyncIndicator.look(UserFacingError.syncStatus(for: PhoenixClient.ClientError.timeout), lastStarted: nil)
                == .offline(UserFacingError.offlineReason))
    }
}

/// The coordinator itself: a failed sync's status is Offline only when the server can't be
/// reached, otherwise "Couldn't sync"; never the error's own text. The error still goes to
/// `onFailure` (converge load counts kinds of failure).
@Suite struct SyncStatusWordsTests {
    actor Failing: ApiTransport {
        let error: Error
        init(_ error: Error) { self.error = error }
        func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue { throw error }
    }
    final class Seen: @unchecked Sendable {
        let lock = NSLock()
        var statuses: [SyncCoordinator.Status] = []
        var errors: [String] = []
    }

    func statusAfterFailing(with error: Error) async throws -> (SyncCoordinator.Status?, [String]) {
        let engine = try SyncEngine(store: try Store(), transport: Failing(error), userID: "me")
        let transport = SocketTransport(baseURL: URL(string: "http://localhost:1")!, token: "t", userID: "me")
        let coordinator = SyncCoordinator(engine: engine, transport: transport, interval: .seconds(3600), debounce: .milliseconds(1), watchNetwork: false)
        let seen = Seen()
        await coordinator.onStatus { status in seen.lock.withLock { seen.statuses.append(status) } }
        await coordinator.onFailure { error in seen.lock.withLock { seen.errors.append(String(describing: error)) } }
        await coordinator.syncOnce()
        return seen.lock.withLock { (seen.statuses.last, seen.errors) }
    }

    @Test func aServerErrorIsntOffline() async throws {
        let (status, errors) = try await statusAfterFailing(with: ApiError(status: 500, body: ["error": "oops"]))
        #expect(status == .failed("Couldn't sync. Trying again."))
        #expect(errors.count == 1 && errors[0].contains("500"))
    }

    @Test func noConnectionIsOffline() async throws {
        let (status, _) = try await statusAfterFailing(with: URLError(.notConnectedToInternet))
        #expect(status == .offline(UserFacingError.offlineReason))
    }
}
