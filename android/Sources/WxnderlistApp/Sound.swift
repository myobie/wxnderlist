import Foundation
import SkipFuse
import WxCore

/// Plays a theme's completion sound on Android: WxCore synthesizes it (ThemeSoundSynth, as on
/// the iPhone and Mac), written once as a WAV file in the caches folder and played with
/// Android's MediaPlayer. One player for each sound, started again from the beginning.
@MainActor
final class CompletionSound {
    static let shared = CompletionSound()
    #if os(Android)
    private var players: [Theme.Sound: AnyDynamicObject] = [:]
    #endif

    func play(_ sound: Theme.Sound) {
        #if os(Android)
        do {
            if let player = players[sound] {
                try player.seekTo(0) as Void
                try player.start() as Void
                return
            }
            let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let file = folder.appendingPathComponent("sound-\(sound.rawValue).wav")
            if !FileManager.default.fileExists(atPath: file.path) {
                try ThemeSoundSynth.wav(sound.spec).write(to: file)
            }
            let player = try AnyDynamicObject(className: "android.media.MediaPlayer")
            try player.setDataSource(file.path) as Void
            try player.prepare() as Void
            try player.start() as Void
            players[sound] = player
        } catch {
            // A sound is a nicety.
        }
        #endif
    }
}

/// Android's Today widget (TodayWidget.kt): WxCore's WidgetSnapshot, written to the app's files
/// a second after changes settle (as the iPhone's), then the widget is told to draw it again.
@MainActor
enum TodayWidget {
    private static var queued = false

    static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }

    /// A second from now, once however many changes come meanwhile.
    static func publishSoon(_ store: Store) {
        guard !queued else { return }
        queued = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            queued = false
            publish((try? WidgetSnapshot.make(store)) ?? .empty)
        }
    }

    /// Whether this launch has drawn the widget: the first snapshot redraws it even when unchanged
    /// (after an update Android shows the widget's bare layout until it's drawn).
    private static var drawn = false

    /// Writes the snapshot (signing out writes an empty one) and redraws the widget when it changed.
    static func publish(_ snapshot: WidgetSnapshot) {
        let changed = snapshot.save(base: base)
        guard changed || !drawn, let file = WidgetSnapshot.file(base: base) else { return }
        drawn = true
        #if os(Android)
        do {
            let widget = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.TodayWidget")
            try widget.refresh(file.path) as Void
        } catch {
            print("widget: \(error)")
        }
        #endif
    }
}
