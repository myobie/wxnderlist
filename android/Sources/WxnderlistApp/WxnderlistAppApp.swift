import Foundation
import SkipFuse
import SwiftUI
import WxCore

/// The app's log (adb logcat).
let logger: Logger = Logger(subsystem: "wxnderlist.app", category: "WxnderlistApp")

/// The app's top view, loaded by the Kotlin side (Android/app/src/main/kotlin/Main.kt).
/* SKIP @bridge */public struct WxnderlistAppRootView : View {
    /* SKIP @bridge */public init() {
    }

    public var body: some View {
        AppRoot()
    }
}

/// The app's life, as Android tells it.
/* SKIP @bridge */public final class WxnderlistAppAppDelegate : Sendable {
    /* SKIP @bridge */public static let shared = WxnderlistAppAppDelegate()

    private init() {
    }

    /* SKIP @bridge */public func onInit() {
        logger.debug("onInit")
    }

    /* SKIP @bridge */public func onLaunch() {
        logger.debug("onLaunch")
    }

    /* SKIP @bridge */public func onResume() {
        logger.debug("onResume")
    }

    /* SKIP @bridge */public func onPause() {
        logger.debug("onPause")
    }

    /* SKIP @bridge */public func onStop() {
        logger.debug("onStop")
    }

    /* SKIP @bridge */public func onDestroy() {
        logger.debug("onDestroy")
    }

    /// Launch-time automation for bin/android-check: the launching intent's WX_ extras, as JSON
    /// (Main.kt; debug builds only).
    /* SKIP @bridge */public func automate(_ json: String) {
        Task { @MainActor in await Automation.run(json) }
    }

    /// Files picked, photographed, scanned or shared to the app: a JSON array of {path, name, type} (FilePick.kt).
    /* SKIP @bridge */public func picked(_ files: String, _ target: String) {
        let all = (try? JSONDecoder().decode([PickedFile].self, from: Data(files.utf8))) ?? []
        Task { @MainActor in AppModel.shared.picked(all, for: target) }
    }

    /// Picking didn't work (FilePick.kt).
    /* SKIP @bridge */public func pickProblem(_ words: String) {
        Task { @MainActor in Session.current?.showToast(.problem(words)) }
    }

    /// The phone's name, for signing in (Main.kt).
    /* SKIP @bridge */public func deviceName(_ name: String) {
        if !name.isEmpty { AppModel.device = String(name.prefix(96)) }
    }

    /// What a widget shows (TodayWidget.kt draws it): WxCore's WidgetFace as JSON. `show`: the id
    /// picked ("": the Inbox); `sort`: its Sort By ("": as the app shows the list); `ticked`: ids, "," between them.
    /* SKIP @bridge */public func widgetFace(_ show: String, _ day: String, _ sort: String, _ ticked: String) -> String {
        TodayWidget.json(WidgetFace(WidgetSnapshot.load(base: TodayWidget.base), show: show, day: day, sort: WidgetSnapshot.Sort(rawValue: sort) ?? .list, ticked: ticked.split(separator: ",").map(String.init))) ?? "{}"
    }

    /// What a widget can be set to show, as JSON (WidgetSetup.kt).
    /* SKIP @bridge */public func widgetChoices(_ show: String, _ day: String) -> String {
        TodayWidget.json(WidgetFace.choices(WidgetSnapshot.load(base: TodayWidget.base), show: show, day: day)) ?? "[]"
    }

    /// A widget's Sort By choices, as JSON (WidgetSetup.kt).
    /* SKIP @bridge */public func widgetSorts(_ sort: String) -> String {
        TodayWidget.json(WidgetFace.sorts(WidgetSnapshot.Sort(rawValue: sort) ?? .list)) ?? "[]"
    }

    /// How many to-dos fit a widget this high (dp), with the phone's text this much larger, and how
    /// high each is.
    /* SKIP @bridge */public func widgetRows(_ height: Double, _ text: Double) -> Int { WidgetFace.room(height: height, text: text).rows }
    /* SKIP @bridge */public func widgetRowHeight(_ height: Double, _ text: Double) -> Double { WidgetFace.room(height: height, text: text).each }

    /// A to-do's box in a widget was tapped (TodayWidget.kt): complete it.
    /* SKIP @bridge */public func completeFromWidget(_ taskID: String) {
        Task { @MainActor in await TodayWidget.complete(taskID) }
    }

    /// A reminder's notification was snoozed (ReminderAlarms.kt); its buttons.
    /* SKIP @bridge */public func snooze(_ reminderID: String, _ choice: String) {
        guard let snooze = Snooze(rawValue: choice) else { return }
        Task { @MainActor in await Reminders.snooze(reminderID, snooze) }
    }
    /* SKIP @bridge */public func snoozes() -> String { Reminders.snoozes }

    /* SKIP @bridge */public func onLowMemory() {
        logger.debug("onLowMemory")
    }
}
