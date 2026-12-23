import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A text WebSocket. Abstracted so tests can use a fake and platforms can
/// plug in their own implementation.
public protocol WebSocketConnection: Sendable {
    func send(_ text: String) async throws
    /// Waits for the next text message. Throws when the connection closes.
    func receive() async throws -> String
    func close()
}

public protocol WebSocketConnector: Sendable {
    func connect(to url: URL) async throws -> WebSocketConnection
}

/// URLSession's WebSocket.
public struct URLSessionWebSocketConnector: WebSocketConnector {
    let session: URLSession

    /// `session`: the apps use the shared one (one socket each). The load test spreads its
    /// thousand people over many: one session's delegate queue handles every frame of its sockets.
    public init(session: URLSession = .shared) { self.session = session }

    public func connect(to url: URL) async throws -> WebSocketConnection {
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 64 * 1024 * 1024
        task.resume()
        return URLSessionWebSocket(task: task)
    }
}

final class URLSessionWebSocket: WebSocketConnection, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    init(task: URLSessionWebSocketTask) { self.task = task }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

/// A small Phoenix Channels client (protocol vsn 2.0.0).
///
/// Frames are JSON arrays: `[join_ref, ref, topic, event, payload]`.
/// Every push gets a ref; the reply (`phx_reply`) is matched back to it, so
/// any number of pushes can be in flight and replies may arrive in any order.
public actor PhoenixClient {
    public enum ClientError: Error, Equatable {
        case notConnected
        case timeout
        case closed
        case joinFailed(String)
    }

    public struct Message: Sendable {
        public let topic: String
        public let event: String
        public let payload: JSONValue
    }

    /// A reply to a push: `status` is "ok" or "error".
    public struct Reply: Sendable {
        public let status: String
        public let response: JSONValue
    }

    let url: URL
    let connector: WebSocketConnector
    let heartbeatInterval: Duration
    let timeout: Duration

    var connection: WebSocketConnection?
    var generation = 0
    var nextRef = 0
    var waiting: [String: CheckedContinuation<Reply, Error>] = [:]
    var joinRefs: [String: String] = [:]
    var readTask: _Concurrency.Task<Void, Never>?
    var heartbeatTask: _Concurrency.Task<Void, Never>?
    var messageContinuation: AsyncStream<Message>.Continuation?
    var dropHandler: (@Sendable () -> Void)?

    /// Called when the connection drops by itself (the server closed it, or a
    /// heartbeat went unanswered), never for `disconnect()`.
    public func onDrop(_ handler: (@Sendable () -> Void)?) { dropHandler = handler }

    /// Server pushes that aren't replies (for example live updates).
    public nonisolated let messages: AsyncStream<Message>

    public init(url: URL, connector: WebSocketConnector = URLSessionWebSocketConnector(),
                heartbeatInterval: Duration = .seconds(25), timeout: Duration = .seconds(15)) {
        self.url = url
        self.connector = connector
        self.heartbeatInterval = heartbeatInterval
        self.timeout = timeout
        var continuation: AsyncStream<Message>.Continuation!
        self.messages = AsyncStream { continuation = $0 }
        self.messageContinuation = continuation
    }

    public var isConnected: Bool { connection != nil }

    /// The connection being opened now. Whoever asks meanwhile waits for it: a second connection
    /// would replace the first, and answers to what was sent on the first would never come.
    var opening: (id: Int, task: _Concurrency.Task<Void, Error>)?
    var openings = 0

    public func connect() async throws {
        if connection != nil { return }
        if let opening { return try await opening.task.value }
        openings += 1
        let id = openings
        let task = _Concurrency.Task { try await self.open(id) }
        opening = (id, task)
        defer { if opening?.id == id { opening = nil } }
        try await task.value
    }

    private func open(_ id: Int) async throws {
        let conn: WebSocketConnection
        do { conn = try await connector.connect(to: url) } catch { throw Self.withoutAddress(error, url) }
        // Disconnected while it opened.
        guard opening?.id == id else {
            conn.close()
            throw ClientError.closed
        }
        connection = conn
        generation += 1
        let generation = self.generation
        readTask = _Concurrency.Task { [weak self] in await self?.readLoop(conn, generation: generation) }
        heartbeatTask = _Concurrency.Task { [weak self] in await self?.heartbeatLoop() }
    }

    public func disconnect() {
        opening = nil
        connection?.close()
        teardown(error: ClientError.closed)
    }

    /// Joins a topic. Throws if the server refuses.
    @discardableResult
    public func join(_ topic: String, payload: JSONValue = [:]) async throws -> JSONValue {
        let ref = makeRef()
        joinRefs[topic] = ref
        let reply = try await send(joinRef: ref, ref: ref, topic: topic, event: "phx_join", payload: payload)
        guard reply.status == "ok" else {
            joinRefs[topic] = nil
            throw ClientError.joinFailed(reply.response.description)
        }
        return reply.response
    }

    /// Leaves a topic (the server stops sending on it).
    public func leave(_ topic: String) async throws {
        guard let joinRef = joinRefs[topic] else { return }
        _ = try await send(joinRef: joinRef, ref: makeRef(), topic: topic, event: "phx_leave", payload: [:])
        joinRefs[topic] = nil
    }

    /// Pushes an event and waits for its reply.
    public func push(_ topic: String, event: String, payload: JSONValue) async throws -> Reply {
        try await send(joinRef: joinRefs[topic], ref: makeRef(), topic: topic, event: event, payload: payload)
    }

    func makeRef() -> String {
        nextRef += 1
        return String(nextRef)
    }

    func send(joinRef: String?, ref: String, topic: String, event: String, payload: JSONValue) async throws -> Reply {
        guard let connection else { throw ClientError.notConnected }
        let frame: JSONValue = [joinRef.map(JSONValue.string) ?? .null, .string(ref), .string(topic), .string(event), payload]
        let text = frame.description
        let timeout = self.timeout

        // The timeout starts now, not after the send: a send that never
        // finishes (a half-dead socket) must still give up, or the caller
        // holds the sync engine's network lock forever ("Syncing…" stuck).
        return try await withCheckedThrowingContinuation { continuation in
            waiting[ref] = continuation
            _Concurrency.Task {
                do {
                    try await connection.send(text)
                } catch {
                    self.fail(ref: ref, error: Self.withoutAddress(error, self.url))
                }
            }
            _Concurrency.Task {
                try? await _Concurrency.Task.sleep(for: timeout)
                self.fail(ref: ref, error: ClientError.timeout)
            }
        }
    }

    /// The same error without the socket's address. The address has the sign-in token in it, and the
    /// system's network errors carry the address: whoever prints one would print the token.
    nonisolated static func withoutAddress(_ error: Error, _ url: URL) -> Error {
        let ns = error as NSError
        if let error = error as? URLError {
            return URLError(error.code, userInfo: [NSLocalizedDescriptionKey: ns.localizedDescription])
        }
        // Android's Foundation doesn't bridge an NSError in NSURLErrorDomain to URLError.
        // (Its URLError.Code(rawValue:) is optional, Apple's isn't: `as URLError.Code?` suits both.)
        if ns.domain == NSURLErrorDomain, let code = URLError.Code(rawValue: ns.code) as URLError.Code? {
            return URLError(code, userInfo: [NSLocalizedDescriptionKey: ns.localizedDescription])
        }
        guard let query = url.query(percentEncoded: true), "\(error) \(ns.userInfo) \(ns.localizedDescription)".contains(query) else { return error }
        return NSError(domain: ns.domain, code: ns.code, userInfo: [NSLocalizedDescriptionKey: ns.localizedDescription.contains(query) ? "The connection failed." : ns.localizedDescription])
    }

    func fail(ref: String, error: Error) {
        waiting.removeValue(forKey: ref)?.resume(throwing: error)
    }

    func readLoop(_ conn: WebSocketConnection, generation: Int) async {
        while true {
            do {
                let text = try await conn.receive()
                handle(text)
            } catch {
                if generation == self.generation, connection != nil { dropped() }
                return
            }
        }
    }

    func handle(_ text: String) {
        guard let frame = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
            let parts = frame.arrayValue, parts.count == 5,
            let topic = parts[2].stringValue, let event = parts[3].stringValue
        else { return }
        let payload = parts[4]

        if event == "phx_reply", let ref = parts[1].stringValue {
            let reply = Reply(
                status: payload["status"]?.stringValue ?? "error", response: payload["response"] ?? .null)
            waiting.removeValue(forKey: ref)?.resume(returning: reply)
        } else {
            messageContinuation?.yield(Message(topic: topic, event: event, payload: payload))
        }
    }

    /// Phoenix's heartbeat, every 25 seconds (proxies and Phoenix's 60-second idle
    /// timeout close quieter sockets; 30 was sometimes too late). It's the ping-pong:
    /// no answer within `timeout` means the socket is dead without knowing it, so it's
    /// closed, and whoever listens with `onDrop` connects again.
    func heartbeatLoop() async {
        while connection != nil {
            try? await _Concurrency.Task.sleep(for: heartbeatInterval)
            guard !_Concurrency.Task.isCancelled, let conn = connection else { return }
            let generation = self.generation
            do {
                _ = try await push("phoenix", event: "heartbeat", payload: [:])
            } catch {
                guard generation == self.generation, connection != nil else { return }
                conn.close()
                dropped()
                return
            }
        }
    }

    func dropped() {
        teardown(error: ClientError.closed)
        dropHandler?()
    }

    func teardown(error: Error) {
        connection = nil
        readTask?.cancel()
        heartbeatTask?.cancel()
        readTask = nil
        heartbeatTask = nil
        joinRefs = [:]
        let pending = waiting
        waiting = [:]
        for (_, continuation) in pending { continuation.resume(throwing: error) }
    }
}
