import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An error reply from the server.
public struct ApiError: LocalizedError, Sendable, CustomStringConvertible {
    public let status: Int
    public let body: JSONValue

    public var code: String? { body["error"]?.stringValue }
    public var description: String { "HTTP \(status): \(body)" }

    /// The server's own plain words, when it sent some.
    public var message: String? { body["message"]?.stringValue }

    /// What an alert says (not "WxCore.ApiError error 1"): the server's words, else what the status
    /// means, in plain words and without the number (UserFacingError uses this).
    public var errorDescription: String? {
        if let message { return message }
        return switch status {
        case 401: "You're signed out. Sign in again."
        case 403: "You don't have access to that."
        case 404: "That isn't there any more."
        case 409: "It changed somewhere else meanwhile. Try again."
        case 429: "Too many at once. Try again in a moment."
        case 500...: "The server had a problem. Try again later."
        default: "The server couldn't do that."
        }
    }

    /// 429: too many at once (the server's rate limits). Not a refusal: keep the
    /// change and send it again later, like after a 5xx.
    public var isRateLimited: Bool { status == 429 }

    /// Seconds until the server takes more (with a 429).
    public var retryAfter: Int? { body["retry_after"]?.intValue }

    /// The server said no for good (gone, no access, invalid): a 4xx other than 429.
    /// What was refused is undone; anything else stays pending.
    public var isRefusal: Bool { status < 500 && !isRateLimited }

    public init(status: Int, body: JSONValue) {
        self.status = status
        self.body = body
    }
}

/// How the sync engine talks to the server. Requests look like HTTP requests
/// whatever travels underneath.
public protocol ApiTransport: Sendable {
    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue
    /// Whether the server has chats in lists (ListChat.swift). Nil: this transport can't tell.
    func listChat() async throws -> Bool?
}

extension ApiTransport {
    public func listChat() async throws -> Bool? { nil }
}

/// Requests as pushes on the user's channel. Many can be in flight; replies arrive in any order.
public actor SocketTransport: ApiTransport {
    public let client: PhoenixClient
    public let topic: String
    var joined = false

    /// `baseURL` is the server origin, for example `http://localhost:4000`.
    public init(baseURL: URL, token: String, userID: String, connector: WebSocketConnector = defaultWebSocketConnector()) {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/socket/websocket"
        components.queryItems = [URLQueryItem(name: "token", value: token), URLQueryItem(name: "vsn", value: "2.0.0")]
        self.client = PhoenixClient(url: components.url!, connector: connector)
        self.topic = "user:\(userID)"
    }

    /// Topics joined with `join` (a note, a page, a list's presence), joined
    /// again on a fresh connection: after a dropped socket, or one closed on
    /// purpose (the iPhone app closes it in the background), an open page
    /// keeps hearing others' edits. Counted: two windows on one page join it
    /// twice, and it's left when the last one leaves.
    var topics: [String: Int] = [:]

    /// Connected and joined now (the diagnostic report says so).
    public var isConnected: Bool { get async { await client.isConnected && joined } }

    /// The connecting and joining under way: whoever needs the connection meanwhile waits for it.
    var connecting: (id: Int, task: _Concurrency.Task<Void, Error>)?
    var connects = 0

    /// Connects and joins if needed. True when the connection is fresh: made by this call, or
    /// being made when it came.
    @discardableResult
    public func ensureConnected() async throws -> Bool {
        while true {
            if let connecting {
                try await connecting.task.value
                return true
            }
            let before = connects
            let isConnected = await client.isConnected
            // Someone else began (and perhaps finished) connecting while this asked.
            guard connecting == nil, connects == before else { continue }
            if isConnected, joined { return false }
            break
        }
        connects += 1
        let id = connects
        let task = _Concurrency.Task { try await self.connectAndJoin() }
        connecting = (id, task)
        defer { if connecting?.id == id { connecting = nil } }
        try await task.value
        return true
    }

    var check: (@Sendable (JSONValue) throws -> Void)?

    /// Runs on each join's reply before anything else is sent; throwing closes the connection
    /// and fails whatever wanted it (RestoredServer).
    func beforeSyncing(_ check: @escaping @Sendable (JSONValue) throws -> Void) { self.check = check }

    private func connectAndJoin() async throws {
        joined = false
        try await client.connect()
        let reply = try await client.join(topic)
        do { try check?(reply) } catch {
            await client.disconnect()
            throw error
        }
        joined = true
        pushOn = reply["push"]?.boolValue == true
        listChatOn = reply["list_chat"]?.boolValue == true
        // A new channel starts without a device: say it again.
        if let pushDevice { _ = try? await client.push(topic, event: "push_device", payload: pushDevice.payload) }
        if pushOn == true, let run = whenPushOn {
            whenPushOn = nil
            run()
        }
        for other in topics.keys.sorted() { _ = try? await client.join(other) }
    }

    var listChatOn: Bool?

    /// From the join's reply (connecting first if needed).
    public func listChat() async throws -> Bool? {
        try await ensureConnected()
        return listChatOn
    }

    // MARK: Push notifications (docs/push.md)

    /// Whether the server sends pushes, from the last join's reply (nil before one).
    public private(set) var pushOn: Bool?
    var pushDevice: PushDevice?

    var whenPushOn: (@Sendable () -> Void)?

    /// Runs once, as soon as a join says the server sends pushes (at once if
    /// one has): an app asks for a device token only when it will be used.
    /// It never connects by itself.
    public func onPushOn(_ run: @escaping @Sendable () -> Void) {
        if pushOn == true { run() } else { whenPushOn = run }
    }

    /// Registers this copy's device for pushes (and again on every fresh
    /// connection). True when the server took it.
    @discardableResult
    public func registerPush(_ device: PushDevice) async -> Bool {
        let reply = try? await push(topic, event: "push_device", payload: device.payload)
        let taken = reply?.status == "ok" && reply?.response["push"]?.boolValue == true
        // Said again on each fresh connection only once the server took it.
        pushDevice = taken ? device : nil
        return taken
    }

    /// Whether this copy's device is registered (Settings ▸ Push notifications).
    public var pushRegistered: Bool { pushDevice != nil }

    /// Stops pushes to this copy (signing out deletes the device on the server too).
    public func removePush() async {
        pushDevice = nil
        // Connects if needed: turned off in Settings, the server must forget it now.
        _ = try? await push(topic, event: "push_device_remove", payload: [:])
    }

    public func disconnect() async {
        joined = false
        connecting = nil
        await client.disconnect()
    }

    /// Called when the socket drops by itself (not for `disconnect()`).
    public func onDrop(_ handler: (@Sendable () -> Void)?) async {
        await client.onDrop(handler)
    }

    public func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        try await ensureConnected()
        let payload: JSONValue = ["method": .string(method), "path": .string(path), "params": params]
        let reply: PhoenixClient.Reply
        do {
            reply = try await client.push(topic, event: "request", payload: payload)
        } catch {
            joined = false
            throw error
        }
        if reply.status == "ok" { return reply.response }
        throw ApiError(status: reply.response["status"]?.intValue ?? 500, body: reply.response["body"] ?? reply.response)
    }

    // MARK: Server pushes, fanned out by topic

    var subscribers: [String: [UUID: AsyncStream<PhoenixClient.Message>.Continuation]] = [:]
    var pumpTask: _Concurrency.Task<Void, Never>?

    /// Server pushes on one topic (live updates on `user:<id>`, edits on `page:<id>`).
    /// Several subscribers can listen at once.
    public func subscribe(_ topic: String) -> AsyncStream<PhoenixClient.Message> {
        if pumpTask == nil {
            let messages = client.messages
            pumpTask = _Concurrency.Task { [weak self] in
                for await message in messages { await self?.deliver(message) }
            }
        }
        let key = UUID()
        let (stream, continuation) = AsyncStream<PhoenixClient.Message>.makeStream()
        subscribers[topic, default: [:]][key] = continuation
        continuation.onTermination = { [weak self] _ in
            _Concurrency.Task { await self?.unsubscribe(topic, key) }
        }
        return stream
    }

    func deliver(_ message: PhoenixClient.Message) {
        for continuation in subscribers[message.topic]?.values ?? [:].values { continuation.yield(message) }
    }

    func unsubscribe(_ topic: String, _ key: UUID) {
        subscribers[topic]?[key] = nil
    }

    /// Joins another topic on the same connection (a note, say).
    public func join(_ topic: String) async throws {
        // A fresh connection has just joined it again.
        let fresh = try await ensureConnected()
        if !(fresh && topics[topic] != nil) { try await client.join(topic) }
        topics[topic, default: 0] += 1
    }

    /// Leaves a topic joined with `join` (once everyone who joined it has left).
    public func leave(_ topic: String) async throws {
        let count = topics[topic] ?? 0
        if count > 1 {
            topics[topic] = count - 1
            return
        }
        topics[topic] = nil
        try await client.leave(topic)
    }

    public func push(_ topic: String, event: String, payload: JSONValue) async throws -> PhoenixClient.Reply {
        try await ensureConnected()
        return try await client.push(topic, event: event, payload: payload)
    }
}

/// The same requests over plain HTTP.
public struct HTTPTransport: ApiTransport {
    public let baseURL: URL
    public let token: String

    public init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    public func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1" + path), resolvingAgainstBaseURL: false)!
        var request: URLRequest

        if method == "GET" {
            components.queryItems = (params.objectValue ?? [:]).map { key, value in
                let text: String =
                    switch value {
                    case .array(let items): items.compactMap(\.stringValue).joined(separator: ",")
                    case .string(let s): s
                    default: value.description
                    }
                return URLQueryItem(name: key, value: text)
            }
            request = URLRequest(url: components.url!)
        } else {
            request = URLRequest(url: components.url!)
            request.httpBody = try JSONEncoder.wx.encode(params)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        let body = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(status) else { throw ApiError(status: status, body: body) }
        return body
    }
}

/// Development-only sign-in: finds or creates a user by email and returns a token.
public enum DevAuth {
    public struct Session: Codable, Sendable {
        public let token: String
        public let userID: String

        enum CodingKeys: String, CodingKey {
            case token
            case userID = "user_id"
        }
    }

    public static func signIn(baseURL: URL, email: String, name: String? = nil) async throws -> Session {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/dev/session"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: String] = ["email": email]
        if let name { body["name"] = name }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard status == 200 else {
            throw ApiError(status: status, body: (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null)
        }
        return try JSONDecoder().decode(Session.self, from: data)
    }
}

/// Passwordless sign-in: `start` emails a 6-digit code (in development the
/// reply carries it as `devCode`), `verify` trades it for a device token.
public enum EmailAuth {
    /// `message`: why no code was sent (a server without email), and what to do.
    public static func start(baseURL: URL, email: String) async throws -> (sent: Bool, devCode: String?, message: String?) {
        let reply = try await post(baseURL, "api/sign_in", ["email": email])
        return (reply["sent"]?.boolValue ?? false, reply["dev_code"]?.stringValue, reply["message"]?.stringValue)
    }

    public static func verify(baseURL: URL, email: String, code: String, name: String? = nil, device: String? = nil) async throws -> DevAuth.Session {
        var body = ["email": email, "code": code]
        if let name, !name.isEmpty { body["name"] = name }
        if let device { body["device"] = device }
        let reply = try await post(baseURL, "api/sign_in/verify", body)
        guard let token = reply["token"]?.stringValue, let userID = reply["user_id"]?.stringValue else { throw ApiError(status: 500, body: reply) }
        return DevAuth.Session(token: token, userID: userID)
    }

    /// Revokes this device's token.
    public static func signOut(baseURL: URL, token: String) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/session"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        // 401: it's revoked already.
        guard (200..<300).contains(status) || status == 401 else {
            throw ApiError(status: status, body: (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null)
        }
    }

    static func post(_ baseURL: URL, _ path: String, _ body: [String: String], timeout: TimeInterval = 60) async throws -> JSONValue {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let reply = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard (200..<300).contains(status) else { throw ApiError(status: status, body: reply) }
        return reply
    }
}
