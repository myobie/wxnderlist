import Foundation
import SkipFuse
import SwiftUI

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

    /// The Today widget's circle was tapped (TodayWidget.kt): complete the to-do.
    /* SKIP @bridge */public func completeFromWidget(_ taskID: String) {
        Task { @MainActor in await TodayWidget.complete(taskID) }
    }

    /* SKIP @bridge */public func onLowMemory() {
        logger.debug("onLowMemory")
    }
}
