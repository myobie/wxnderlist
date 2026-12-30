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
        return ((try? ReminderNotice.wanted(session.store)) ?? []).map {
            ["key": $0.key, "reminder": $0.reminderID, "task": $0.taskID, "title": $0.title, "list": $0.list,
             "at": Int64($0.at.timeIntervalSince1970 * 1000)]
        }
    }

    /// Snoozed from its notification (ReminderAlarms.kt). Android may have started the app for it, with no
    /// screen: AppModel opens the account's session either way. Its alarm is set first, then it syncs.
    static func snooze(_ reminderID: String, _ snooze: Snooze) async {
        guard let session = AppModel.shared.session else { return }
        try? await session.engine.snooze(reminder: reminderID, snooze)
        reconcile(session)
        await session.coordinator.nudge()
    }

    /// The notification's buttons: {id, title}, as JSON.
    nonisolated static var snoozes: String {
        TodayWidget.json(Snooze.allCases.map { ["id": $0.rawValue, "title": $0.shortTitle] }) ?? "[]"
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
