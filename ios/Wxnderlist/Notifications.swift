import Foundation
import UIKit
import UserNotifications
import WxCore

/// Reminders as local notifications, reconciled from the synced reminder rows
/// after every change (so a reminder set on the Mac rings on the phone, even
/// offline), plus the app badge. Tapping a notification, or a push about a to-do
/// or a list's chat (docs/push.md), opens that.
@MainActor
final class Notifications: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    static let shared = Notifications()
    weak var session: Session?

    static func requestPermission(then done: (@Sendable () -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in done?() }
    }

    // MARK: Settings ▸ Notifications (PushSetting's rules)

    static func permission() async -> PushSetting.Permission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        case .provisional: .quiet
        default: .allowed
        }
    }

    static func words(_ status: PushSetting.Status) -> String {
        switch status {
        case .connecting: String(localized: "Connecting…")
        case .serverOff: String(localized: "This server doesn’t send them")
        case .notAsked: String(localized: "Not allowed yet")
        case .denied: String(localized: "Off")
        case .quiet: String(localized: "Quietly, without banners")
        case .off: String(localized: "Off")
        case .turningOn: String(localized: "Turning on…")
        case .on: String(localized: "On")
        case .unavailable: String(localized: "Not available in this build")
        case .failed: String(localized: "Couldn’t turn on")
        }
    }

    static func title(_ action: PushSetting.Action) -> String {
        switch action {
        case .ask: String(localized: "Allow Notifications")
        case .openSystemSettings: String(localized: "Open Settings")
        case .turnOn: String(localized: "Turn On")
        }
    }

    /// Why there's no device token, once that's known.
    @MainActor static var pushFailure: PushSetting.Failure?

    /// Asks Apple for a device token.
    @MainActor static func registerForPush() {
        pushFailure = nil
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Does what the Settings button offers, then says it changed (.pushDidChange).
    @MainActor static func perform(_ action: PushSetting.Action, transport: SocketTransport) {
        let changed: @Sendable () -> Void = {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .pushDidChange, object: nil) }
        }
        switch action {
        case .ask:
            requestPermission {
                DispatchQueue.main.async {
                    if PushSetting.wanted { registerForPush() }
                    changed()
                }
            }
        case .openSystemSettings:
            UIApplication.shared.open(URL(string: UIApplication.openNotificationSettingsURLString)!)
        case .turnOn:
            PushSetting.wanted = true
            registerForPush()
            changed()
        }
    }

    /// A reminder's notification: its buttons put it off (WxCore Snooze).
    private static let reminder = "reminder"

    /// Set as launching ends (AppDelegate), so a tap that launches the app is delivered.
    func listen() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let snoozes = Snooze.allCases.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title) }
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.reminder, actions: snoozes, intentIdentifiers: [])])
    }

    func start(_ session: Session) {
        self.session = session
        listen()
        openPending()
        // Provisional permission needs no prompt (reminders arrive quietly in
        // Notification Center until you allow them); setting a reminder asks for more.
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .provisional])
            }
            reconcile()
        }
    }

    func reconcile() {
        guard let session else { return }
        if pending != nil { openPending() }
        UNUserNotificationCenter.current().setBadgeCount((try? session.store.badgeCount()) ?? 0)
        let notices = (try? ReminderNotice.wanted(session.store)) ?? []
        Task { await schedule(notices) }
    }

    private static func request(_ notice: ReminderNotice) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.list
        content.sound = .default
        content.categoryIdentifier = reminder
        content.userInfo = ["task_id": notice.taskID, "reminder_id": notice.reminderID]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: notice.at)
        return UNNotificationRequest(identifier: notice.key, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    /// iOS's scheduled notifications become the store's reminders: those no longer among them go, new ones are added.
    private func schedule(_ notices: [ReminderNotice]) async {
        let center = UNUserNotificationCenter.current()
        let have = Set(await center.pendingNotificationRequests().map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: Array(have.subtracting(notices.map(\.key))))
        for notice in notices where !have.contains(notice.key) { try? await center.add(Self.request(notice)) }
    }

    /// Snoozed from its notification. iOS may have launched the app in the background for it, and stops it
    /// soon after: scheduled first, so it rings here whatever happens, then synced to the other devices.
    func snooze(_ reminderID: String, _ snooze: Snooze) async {
        guard let session = AppState.instance.session else { return }
        try? await session.engine.snooze(reminder: reminderID, snooze)
        await schedule((try? ReminderNotice.wanted(session.store)) ?? [])
        if UIApplication.shared.applicationState == .background {
            _ = await session.backgroundRun().run()
        } else {
            await session.coordinator.nudge()
        }
    }

    /// What's scheduled (for automated checks).
    func pendingCount() async -> Int { await UNUserNotificationCenter.current().pendingNotificationRequests().count }

    #if DEBUG
    /// iOS's notification service takes a notification from this app (bin/ios-check asks
    /// before its reminder check). Asks for the quiet permission first, as `start` does. Waits for as long
    /// as the service does: after a boot it can be minutes before it answers anything.
    func takesOne() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await Self.permission() == .notAsked {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
        }
        let request = UNNotificationRequest(identifier: "automation-probe", content: UNMutableNotificationContent(),
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 86400, repeats: false))
        do { try await center.add(request) } catch { return false }
        center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
        return true
    }
    #endif

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The chat it's about is in front of you: it's there already.
        if let subject = NotificationSubject(notification.request.content.userInfo), let list = subject.listID, subject.isAbout(chat: list),
           UIApplication.shared.applicationState == .active, session?.looksAtChat(list) == true { return [] }
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let chosen = Snooze(rawValue: response.actionIdentifier) {
            if let reminder = info["reminder_id"] as? String { await snooze(reminder, chosen) }
            return
        }
        guard let subject = NotificationSubject(info) else { return }
        pending = TappedNotification(subject)
        openPending()
    }

    /// The list's chat was read: what's still in Notification Center about it goes.
    func chatRead(_ listID: String) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let read = delivered.filter { NotificationSubject($0.request.content.userInfo)?.isAbout(chat: listID) == true }.map(\.request.identifier)
            if !read.isEmpty { center.removeDeliveredNotifications(withIdentifiers: read) }
        }
    }

    /// Not opened yet: tried again after each change.
    private var pending: TappedNotification?

    func openPending() {
        guard var tapped = pending, let session else { return }
        let (place, done) = tapped.next(in: session.store)
        // (Before going there: that can ask again.)
        pending = done ? nil : tapped
        switch place {
        case .task(let id, let list): session.path = [.list(list), .task(id)]
        case .chat(let list): session.openChat(list)
        case .list(let list): if session.path != [.list(list)] { session.path = [.list(list)] }
        case nil: break
        }
    }
}

extension Notification.Name {
    /// Push for this iPhone changed (permission asked, registered, turned on or off): Settings redraws.
    static let pushDidChange = Notification.Name("WxPushDidChange")
}
