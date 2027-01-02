import Foundation
import SkipFuse
import SwiftUI
import WxCore

/// Launch-time automation for bin/android-check, as the iPhone's (ios/Wxnderlist/Automation.swift).
/// A debug build's launching intent carries it as extras (Main.kt), e.g.
/// `adb shell am start -n <app>/wxnderlist.app.MainActivity --es WX_ROUTE list:Inbox`:
///
///   WX_SERVER_URL=http://localhost:<port>   WX_SIGN_IN_EMAIL=ann@example.com   WX_SIGN_IN_NAME="Ann Avery"
///   a development server's sign-in (DevAuth), as the iPhone's
///   WX_ACTIONS="new-list:Trip; add-to:Trip=Pack; complete:Pack; star:Pack; wait:500"
///   ("send-message:Trip=I will", "write:Trip=half a message", "tall:Trip": its chat)
///   WX_ROUTE=home | list:Trip | chat:Trip | smart:today | saved:Garden | task:Pack | in:all:Pack | settings | activity
///
/// Actions run in order once the first sync has brought the Inbox, through the same session calls
/// the screens use; then the route opens.
@MainActor
enum Automation {
    static func run(_ json: String) async {
        guard let data = json.data(using: .utf8),
              let env = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return }
        let model = AppModel.shared
        if model.session == nil, let email = env["WX_SIGN_IN_EMAIL"], let server = env["WX_SERVER_URL"] {
            do {
                try await model.devSignIn(server: server, email: email, name: env["WX_SIGN_IN_NAME"])
            } catch {
                return logger.info("automation: \(error)")
            }
        }
        guard let session = model.session else { return }
        for _ in 0..<200 where session.inbox == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        for step in (env["WX_ACTIONS"] ?? "").split(separator: ";") {
            await perform(step.trimmingCharacters(in: .whitespaces), session)
        }
        if let route = env["WX_ROUTE"] { open(route, session) }
    }

    /// "verb:rest" → (verb, rest); "a=b" → (a, b).
    static func split(_ s: String, at mark: Character) -> (String, String) {
        guard let i = s.firstIndex(of: mark) else { return (s, "") }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    /// A list or an open to-do by its name, waiting a little for one just written.
    static func list(_ name: String, _ session: Session) async -> ListRecord? {
        for _ in 0..<50 {
            if let list = session.lists().first(where: { $0.displayName == name }) { return list }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    static func task(_ title: String, _ session: Session) async -> TaskRecord? {
        for _ in 0..<50 {
            if let task = ((try? session.store.fetchAll(TaskRecord.self)) ?? []).first(where: { $0.title == title && !$0.completed }) { return task }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    static func perform(_ step: String, _ session: Session) async {
        let (verb, rest) = split(step, at: ":")
        switch verb {
        case "": return
        case "new-list": session.newList(rest)
        case "add-to":
            let (name, text) = split(rest, at: "=")
            guard let list = await list(name, session) else { return logger.info("automation: no list \(name)") }
            session.add(text, to: .list(list.id))
        case "complete":
            guard let task = await task(rest, session) else { return logger.info("automation: no to-do \(rest)") }
            session.setCompleted(task.id, true)
        case "star":
            guard let task = await task(rest, session) else { return logger.info("automation: no to-do \(rest)") }
            session.setStarred(task.id, true)
        case "group":
            // Group By picked in a list's menu ("group:Inbox=tag").
            let (name, by) = split(rest, at: "=")
            guard let list = await list(name, session), let grouping = Grouping(rawValue: by) else { return logger.info("automation: can't group \(rest)") }
            session.setGrouping(.list(list.id), grouping)
        case "send-message", "write":
            let (name, text) = split(rest, at: "=")
            guard let list = await list(name, session) else { return logger.info("automation: no list \(name)") }
            session.chat.changeWriting(list.id) { $0.draft = LinkedText(markdown: text) }
            if verb == "send-message" { session.sendDraft(list.id) }
        case "tall":
            guard let list = await list(rest, session) else { return logger.info("automation: no list \(rest)") }
            session.chat.setTall(true, list.id)
        case "wait":
            try? await Task.sleep(nanoseconds: UInt64(Int(rest) ?? 0) * 1_000_000)
        default:
            logger.info("automation: unknown step \(step)")
        }
    }

    /// The route opens over the lists, as a tap there would.
    static func open(_ route: String, _ session: Session) {
        let (kind, name) = split(route, at: ":")
        Task { @MainActor in
            var path = NavigationPath()
            switch kind {
            case "list": if let list = await list(name, session) { path.append(Place.list(list.id)) }
            case "chat":
                // The list, and its chat over it once it's on screen.
                if let list = await list(name, session) {
                    session.path = { var p = NavigationPath(); p.append(Place.list(list.id)); return p }()
                    for _ in 0..<100 where session.onScreen != .list(list.id) || !session.hasChat(list.id) { try? await Task.sleep(nanoseconds: 50_000_000) }
                    session.openChat(list.id)
                }
                return
            case "smart": path.append(Place.smart(name))
            case "saved": if let search = session.savedSearches().first(where: { $0.search.title == name })?.search { path.append(Place.saved(search.id)) }
            case "task": if let task = await task(name, session) { path.append(TaskRoute(id: task.id)) }
            case "in":
                // A to-do from a smart list ("in:all:Pack"), as a tap on its row there.
                let (kind, title) = split(name, at: ":")
                if let task = await task(title, session) {
                    path.append(Place.smart(kind))
                    path.append(TaskRoute(id: task.id))
                }
            case "settings": path.append(SettingsRoute())
            case "activity": path.append(ActivityRoute())
            case "trash": path.append(TrashRoute())
            default: break
            }
            session.path = path
        }
    }
}
