import Foundation
import SwiftUI
import WxCore
#if os(Android)
import SkipBridge
#endif

/// A copy of a file picked, photographed, scanned or shared, in a folder of its own.
struct PickedFile: Codable, Sendable {
    let path: String
    let name: String
    let type: String
}

/// Android's own pickers, camera and document scanner (`FilePick.kt`). What's chosen comes back to
/// `Session.addPicked` with where it goes: "task:<id>" or "list:<id>".
@MainActor enum FilePick {
    enum Source: String { case photos, camera, scan, files }

    static func open(_ source: Source, for target: String) {
        #if os(Android)
        do {
            let pick = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.FilePick")
            try pick.open(source.rawValue, target) as Void
        } catch {
            logger.error("couldn't open a picker: \(error)")
        }
        #endif
    }
}

/// The + menus' choices, in the iPhone's words.
struct FilePickButtons: View {
    let target: String

    var body: some View {
        Button("Photo Library") { FilePick.open(.photos, for: target) }
        Button("Take Photo") { FilePick.open(.camera, for: target) }
        Button("Scan Document") { FilePick.open(.scan, for: target) }
        Button("Choose File") { FilePick.open(.files, for: target) }
    }
}
