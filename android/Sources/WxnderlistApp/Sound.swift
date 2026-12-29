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

    nonisolated static func json(_ value: some Encodable) -> String? {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    nonisolated static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }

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

    /// A to-do ticked in the widget. With the app open, as a tick in the app (its sync sends it).
    /// Otherwise as the iPhone's widget does (WxCore WidgetActions): queued, out of the snapshot,
    /// and sent to the server; the app applies the queue when it next opens.
    static func complete(_ taskID: String) async {
        if let session = Session.current {
            session.setCompleted(taskID, true)
            return
        }
        guard let account = Account.load(), let url = URL(string: account.server) else { return }
        _ = await WidgetActions.complete(taskID, base: base, transport: HTTPTransport(baseURL: url, token: account.token))
        if let snapshot = WidgetSnapshot.load(base: base) {
            drawn = false
            publish(snapshot)
        }
    }

    /// Whether this launch has drawn the widget: the first snapshot redraws it even when unchanged
    /// (after an update Android shows the widget's bare layout until it's drawn).
    private static var drawn = false

    /// The account's theme for the widget, light and dark (the phone's dark mode picks; an
    /// appearance of light or dark gives the same both times), as the iPhone's widget takes it:
    /// JSON of Android colours (0xAARRGGBB).
    static func colors(_ snapshot: WidgetSnapshot) -> String {
        let look = snapshot.look
        func palette(_ dark: Bool) -> [String: Int] {
            let c = look.colors(systemDark: dark)
            return ["background": argb(c.bgBase), "text": argb(c.fgPrimary), "secondary": argb(c.fgSecondary), "overdue": argb(c.fgDanger),
                    // Drawn over the background: a widget's colours replace a picture's, so none is see-through.
                    "box": argb(c.fillBase, over: c.bgBase), "star": argb(c.ribbon, over: c.bgBase),
                    // The update dialog's (Updates.kt).
                    "raised": argb(c.bgRaised), "accent": argb(c.buttons)]
        }
        // The font setting's kind, as Android names it (none: the phone's own).
        let font = switch look.font { case .serif: "serif"; case .mono: "monospace"; default: "" }
        let all: [String: Any] = ["light": palette(false), "dark": palette(true), "font": font]
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// A role's colour, "#rrggbb" or "rgba(r, g, b, a)", as an Android colour.
    static func argb(_ css: String) -> Int {
        var parts: [Double]
        if css.hasPrefix("#") {
            parts = ColorSystem.M.rgb(css) + [1]
        } else {
            parts = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard parts.count == 4 else { return 0xFF000000 }
        let (r, g, b, a) = (Int(parts[0].rounded()), Int(parts[1].rounded()), Int(parts[2].rounded()), Int((parts[3] * 255).rounded()))
        return (a << 24) | (r << 16) | (g << 8) | b
    }

    /// The same without any see-through in it: as it looks over `below`.
    static func argb(_ css: String, over below: String) -> Int {
        let top = argb(css), under = argb(below), alpha = (top >> 24) & 0xFF
        func part(_ shift: Int) -> Int { (((top >> shift) & 0xFF) * alpha + ((under >> shift) & 0xFF) * (255 - alpha)) / 255 }
        return (0xFF << 24) | (part(16) << 16) | (part(8) << 8) | part(0)
    }

    /// Writes the snapshot (signing out writes an empty one) and redraws the widget when it changed.
    static func publish(_ snapshot: WidgetSnapshot) {
        let changed = snapshot.save(base: base)
        guard changed || !drawn else { return }
        drawn = true
        #if os(Android)
        do {
            let widget = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.TodayWidget")
            try widget.refresh(colors(snapshot)) as Void
        } catch {
            print("widget: \(error)")
        }
        #endif
    }
}
