import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a person is told when something fails: one rule for the Mac and the iPhone.
/// Plain, short, sentence case; never a status code, a type name or `String(describing:)`.
public enum UserFacingError {
    /// When the server can't be reached at all.
    public static let needsConnection = "Needs a connection to the server."
    /// Anything we have no better words for.
    public static let fallback = "That didn't work. Try again."
    /// The sync status's reason when this device can't reach the server.
    public static let offlineReason = "Can't reach the server. Changes stay on this device and are sent when it's back."
    /// The sync status's reason when a sync failed for any other reason (it's retried by itself).
    public static let couldntSync = "Couldn't sync. Trying again."

    /// The words for `error`, for an alert, a toast or a line under a field.
    public static func words(for error: Error) -> String {
        if isUnreachable(error) { return needsConnection }
        switch error {
        case let api as ApiError: return api.errorDescription ?? fallback
        case SyncEngine.EngineError.notFound: return "That isn't there any more."
        case SyncEngine.EngineError.invalid(let why): return why.isEmpty ? fallback : why
        case PhoenixClient.ClientError.joinFailed: return "The server didn't let this device in. Try signing in again."
        default: break
        }
        // Our own errors with words of their own (a LocalizedError that says something).
        if let localized = error as? LocalizedError, let description = localized.errorDescription,
           !description.isEmpty, !looksLikeMachinery(description) {
            return description
        }
        return fallback
    }

    /// True when the device can't reach the server: no network, a timeout, the connection
    /// refused or dropped. Not when the server answered (any ApiError) or refused the socket.
    public static func isUnreachable(_ error: Error) -> Bool {
        switch error {
        case SyncEngine.EngineError.offline: return true
        case PhoenixClient.ClientError.notConnected, PhoenixClient.ClientError.timeout, PhoenixClient.ClientError.closed: return true
        case is ApiError: return false
        default: break
        }
        if let url = error as? URLError { return unreachableURLCodes.contains(url.code.rawValue) }
        if let posix = error as? POSIXError { return unreachablePOSIXCodes.contains(posix.code.rawValue) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return unreachableURLCodes.contains(ns.code) }
        if ns.domain == NSPOSIXErrorDomain { return unreachablePOSIXCodes.contains(Int32(truncatingIfNeeded: ns.code)) }
        return false
    }

    /// What the sync status says after a failed sync: Offline only when the server can't be
    /// reached; anything else "Couldn't sync" (either way the coordinator tries again).
    public static func syncStatus(for error: Error) -> SyncCoordinator.Status {
        if error is RestoredServer.Waiting { return .failed(RestoredServer.title) }
        return isUnreachable(error) ? .offline(offlineReason) : .failed(couldntSync)
    }

    static let unreachableURLCodes: Set<Int> = [
        URLError.notConnectedToInternet.rawValue,
        URLError.networkConnectionLost.rawValue,
        URLError.timedOut.rawValue,
        URLError.cannotConnectToHost.rawValue,
        URLError.cannotFindHost.rawValue,
        URLError.dnsLookupFailed.rawValue,
        URLError.internationalRoamingOff.rawValue,
        URLError.dataNotAllowed.rawValue,
        URLError.callIsActive.rawValue,
    ]

    static let unreachablePOSIXCodes: Set<Int32> = [
        POSIXError.Code.ECONNREFUSED.rawValue,
        POSIXError.Code.ECONNRESET.rawValue,
        POSIXError.Code.ECONNABORTED.rawValue,
        POSIXError.Code.ETIMEDOUT.rawValue,
        POSIXError.Code.ENETDOWN.rawValue,
        POSIXError.Code.ENETUNREACH.rawValue,
        POSIXError.Code.EHOSTDOWN.rawValue,
        POSIXError.Code.EHOSTUNREACH.rawValue,
        POSIXError.Code.ENOTCONN.rawValue,
        POSIXError.Code.EPIPE.rawValue,
    ]

    /// Foundation's own words for errors that never gave any ("The operation couldn't be
    /// completed. (WxCore.Foo error 1.)").
    static func looksLikeMachinery(_ text: String) -> Bool {
        text.contains("operation couldn’t be completed") || text.contains("operation couldn't be completed")
            || text.contains(" error ") && text.contains("(")
    }
}
