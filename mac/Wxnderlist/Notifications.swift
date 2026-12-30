import AppKit
import UserNotifications
import WxCore

/// Reminders as local notifications. The store's reminder rows (which sync, and
/// live under the user) are the source of truth; after every change this
/// reconciles what's scheduled with them, so a reminder set on the phone rings
/// on the Mac too, even with the socket closed. Clicking one, or a push about a
/// to-do (docs/push.md), opens the to-do.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()
    weak var model: AppModel?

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
        case .quiet: String(localized: "Delivered quietly")
        case .off: String(localized: "Off")
        case .turningOn: String(localized: "Turning on…")
        case .on: String(localized: "On")
        case .unavailable: String(localized: "Not available in this build")
        case .failed: String(localized: "Couldn’t turn on")
        }
    }

    static func title(_ action: PushSetting.Action) -> String {
        switch action {
        case .ask: String(localized: "Allow…")
        case .openSystemSettings: String(localized: "System Settings…")
        case .turnOn: String(localized: "Turn On")
        }
    }

    /// Why there's no device token, once that's known.
    @MainActor static var pushFailure: PushSetting.Failure?

    /// Asks Apple for a device token. A build signed without the push entitlement never gets an
    /// answer, so that's looked up first.
    @MainActor static func registerForPush() {
        let signed = SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, "com.apple.developer.aps-environment" as CFString, nil) } != nil
        pushFailure = signed ? nil : .notSigned
        if signed { NSApp.registerForRemoteNotifications() }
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
            let id = Bundle.main.bundleIdentifier ?? ""
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
        case .turnOn:
            PushSetting.wanted = true
            registerForPush()
            changed()
        }
    }

    /// A reminder's notification: its buttons put it off (WxCore Snooze).
    private static let reminder = "reminder"

    /// Set before launching ends (applicationWillFinishLaunching), so a tap
    /// that launches the app is delivered.
    func listen() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let snoozes = Snooze.allCases.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title) }
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.reminder, actions: snoozes, intentIdentifiers: [])])
    }

    func start(_ model: AppModel) {
        self.model = model
        listen()
        // Asked at launch once signed in (macOS shows it only the first time): reminders and
        // pushes both need it, and without it macOS drops them silently.
        // Not under make mac-check (WX_SNAPSHOT), where a system prompt would sit over the window.
        if !Checks.running { Self.requestPermission() }
        NotificationCenter.default.addObserver(self, selector: #selector(reconcile), name: .storeDidChange, object: model)
        reconcile()
        openPending()
        let waiting = snoozes
        snoozes = []
        for s in waiting { snooze(s.reminderID, s.snooze) }
    }

    @objc func reconcile() {
        guard let model else { return }
        if pending != nil { openPending() }
        let notices = (try? ReminderNotice.wanted(model.store)) ?? []
        Task { await schedule(notices) }
        NSApp.dockTile.badgeLabel = { let n = (try? model.store.badgeCount()) ?? 0; return n > 0 ? "\(n)" : nil }()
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

    /// macOS's scheduled notifications become the store's reminders: those no longer among them go, new ones are added.
    private func schedule(_ notices: [ReminderNotice]) async {
        let center = UNUserNotificationCenter.current()
        let have = Set(await center.pendingNotificationRequests().map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: Array(have.subtracting(notices.map(\.key))))
        for notice in notices where !have.contains(notice.key) { try? await center.add(Self.request(notice)) }
    }

    /// Snoozed from its notification, before an account was open: done as it opens.
    private var snoozes: [(reminderID: String, snooze: Snooze)] = []

    /// Snoozed from its notification: rings again then, on every device.
    func snooze(_ reminderID: String, _ snooze: Snooze) {
        guard let model else { return snoozes.append((reminderID, snooze)) }
        model.perform { try await $0.snooze(reminder: reminderID, snooze) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let chosen = Snooze(rawValue: response.actionIdentifier) {
            if let reminder = info["reminder_id"] as? String { await snooze(reminder, chosen) }
            return
        }
        guard let taskID = info["task_id"] as? String else { return }
        let listID = info["list_id"] as? String
        await MainActor.run {
            pending = (taskID, listID, Date())
            openPending()
            NSApp.activate()
        }
    }

    /// A tapped notification not opened yet: it launched the app before an
    /// account was open, or it's a push (docs/push.md) about a to-do that
    /// hasn't synced (its list opens meanwhile). Tried again after each change,
    /// for a minute.
    private var pending: (taskID: String, listID: String?, at: Date)?

    func openPending() {
        guard let p = pending, let model else { return }
        if let task = model.task(p.taskID) {
            model.open(p.taskID, in: task.listID)
            pending = nil
        } else {
            if let listID = p.listID, model.list(listID) != nil, model.selection != .list(listID) { model.selection = .list(listID) }
            if Date().timeIntervalSince(p.at) > 60 { pending = nil }
        }
    }
}

extension Notification.Name {
    /// Push for this Mac changed (permission asked, registered, turned on or off): Settings redraws.
    static let pushDidChange = Notification.Name("WxPushDidChange")
}
