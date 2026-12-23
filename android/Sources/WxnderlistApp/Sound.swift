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
