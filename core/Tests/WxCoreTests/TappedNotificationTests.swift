import Foundation
import Testing
@testable import WxCore

/// What a notification is about, and what a tap on it opens.
struct TappedNotificationTests {
    private func subject(_ info: [AnyHashable: Any]) -> NotificationSubject? { NotificationSubject(info) }

    @Test func whatItIsAbout() throws {
        let comment = try #require(subject(["task_id": "t", "list_id": "l", "kind": "commented"]))
        #expect(comment.taskID == "t" && comment.listID == "l" && !comment.isChat && !comment.isAbout(chat: "l"))
        // A reminder's.
        #expect(subject(["task_id": "t"])?.taskID == "t")
        for kind in ["chat_mentioned", "chat_answered"] {
            let chat = try #require(subject(["kind": kind, "list_id": "l", "aps": ["alert": "Hi"]]))
            #expect(chat.isChat && chat.isAbout(chat: "l") && !chat.isAbout(chat: "other") && !chat.isAbout(chat: nil))
        }
        #expect(subject([:]) == nil && subject(["kind": "chat_mentioned"]) == nil && subject(["kind": "invited", "list_id": "l"]) == nil)
        #expect(subject(["kind": "chat_mentioned", "list_id": ""]) == nil && subject(["task_id": 7]) == nil)
    }

    /// Ann's account with a list, and whether the server has chats.
    private func ann(chats: Bool = true) async throws -> (SyncEngine, Store, String) {
        let store = try Store()
        try store.setMeta("user_id", "ann")
        if chats { try store.setMeta(Store.listChatKey, "on") }
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "ann")
        let list = try await engine.createList(title: "Weekend trip").id
        return (engine, store, list)
    }

    private struct NoServer: ApiTransport {
        func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue { throw URLError(.notConnectedToInternet) }
    }

    @Test func aChatsOpensItsChat() async throws {
        let (_, store, list) = try await ann()
        var tapped = TappedNotification(try #require(subject(["kind": "chat_mentioned", "list_id": list])))
        #expect(tapped.next(in: store) == (.chat(list), true))
    }

    @Test func aListThatHasntSyncedIsWaitedFor() async throws {
        let (_, store, _) = try await ann()
        let at = Date()
        var tapped = TappedNotification(try #require(subject(["kind": "chat_answered", "list_id": "later"])), at: at)
        #expect(tapped.next(in: store, now: at) == (nil, false))
        #expect(tapped.next(in: store, now: at.addingTimeInterval(59)) == (nil, false))
        #expect(tapped.next(in: store, now: at.addingTimeInterval(61)) == (nil, true))
    }

    /// No chat to open (yet): its list, once, and the chat should the server turn out to have them.
    @Test func withNoChatItsListOpens() async throws {
        let (_, store, list) = try await ann(chats: false)
        var tapped = TappedNotification(try #require(subject(["kind": "chat_mentioned", "list_id": list])))
        #expect(tapped.next(in: store) == (.list(list), false))
        #expect(tapped.next(in: store) == (nil, false), "not again: you may have gone on")
        try store.setMeta(Store.listChatKey, "on")
        #expect(tapped.next(in: store) == (.chat(list), true))
    }

    @Test func aToDosOpensItOrItsListMeanwhile() async throws {
        let (engine, store, list) = try await ann()
        let task = try await engine.createTask(listID: list, title: "Pack the tent").id
        var here = TappedNotification(try #require(subject(["task_id": task])))
        #expect(here.next(in: store) == (.task(task, list: list), true))
        var later = TappedNotification(try #require(subject(["task_id": "later", "list_id": list, "kind": "commented"])))
        #expect(later.next(in: store) == (.list(list), false))
    }
}

private func == (a: (open: TappedNotification.Place?, done: Bool), b: (TappedNotification.Place?, Bool)) -> Bool { a.open == b.0 && a.done == b.1 }
