import Foundation
import SkipFuse
import WxCore

/// Reminders as Android notifications, as the iPhone's (Notifications.reconcile): every future
/// reminder on an open to-do, worked out from the store a second after changes settle, handed to
/// ReminderAlarms.kt, which keeps Android's alarms the same and shows each one when it's due.
/// A relative reminder fires from the to-do's due date as it is here now. What a reminder says
/// (the to-do's title and its list) is part of its key, so a rename or a move replaces it.
@MainActor
enum Reminders {
    private static var queued = false

    /// A second from now, once however many changes come meanwhile.
    static func reconcileSoon(_ session: Session) {
        guard !queued else { return }
        queued = true
        Task { @MainActor [weak session] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            queued = false
            if let session { reconcile(session) }
        }
    }

    /// What should be scheduled now: none when signed out.
    static func wanted(_ session: Session?) -> [[String: Any]] {
        guard let session else { return [] }
        var wanted: [[String: Any]] = []
        for r in (try? session.store.fetchAll(ReminderRecord.self)) ?? [] {
            guard let task = session.task(r.taskID), !task.completed,
                  let date = ReminderRule.effectiveDate(r, due: task.dueDate), date > Date()
            else { continue }
            let list = session.list(task.listID)?.displayName ?? ""
            wanted.append([
                "key": "\(r.id)@\(ReminderRule.iso(date))@\(StableHash.fnv1a(task.title + "\n" + list))",
                "task": task.id, "title": task.title, "list": list,
                "at": Int64(date.timeIntervalSince1970 * 1000),
            ])
        }
        return wanted.sorted { ($0["key"] as? String ?? "") < ($1["key"] as? String ?? "") }
    }

    static func reconcile(_ session: Session?) {
        guard let data = try? JSONSerialization.data(withJSONObject: wanted(session)),
              let json = String(data: data, encoding: .utf8) else { return }
        #if os(Android)
        do {
            let alarms = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.ReminderAlarms")
            try alarms.schedule(json) as Void
        } catch {
            print("reminders: \(error)")
        }
        #endif
    }

    /// Setting a reminder asks to show notifications (Android 13 and later ask once), as the iPhone does.
    static func askToNotify() {
        #if os(Android)
        do {
            let alarms = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.ReminderAlarms")
            try alarms.askToNotify() as Void
        } catch {
            print("reminders: \(error)")
        }
        #endif
    }
}
