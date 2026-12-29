import AppKit
import Quartz
import WxCore

/// The backdrop behind the to-dos: the account theme's ground colour (the
/// `theme` setting).
final class ListBackgroundView: NSView {
    var listID: String?
    /// The theme drawn (its name is the view's accessibility label, so the
    /// state oracle's view dump sees which theme is on screen).
    var theme = Theme.named(nil) {
        didSet {
            if theme != oldValue { needsDisplay = true }
            setAccessibilityLabel("theme \(theme.name)\(dark ? " dark" : "")")
        }
    }
    /// Which of the theme's sets is drawn.
    var dark = false {
        didSet {
            if dark != oldValue { needsDisplay = true }
            setAccessibilityLabel("theme \(theme.name)\(dark ? " dark" : "")")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.color(theme.set(dark: dark).colors.bgBase).setFill()
        bounds.fill()
    }
}

/// A view whose y runs down (layouts built top to bottom).
final class FlippedView: NSView {
    nonisolated override var isFlipped: Bool { true }
}

/// Sounds: the theme's completion sound (synthesized, see ThemeSound) when a
/// to-do is completed, a soft pop when one is added. Off with the `sounds` setting.
enum Sounds {
    enum Effect { case complete, add }

    nonisolated(unsafe) static var store: Store?

    static func play(_ effect: Effect) {
        let appearance = store?.appearance() ?? .default
        guard appearance.soundOn else { return }
        switch effect {
        case .complete: ThemeSoundPlayer.shared.play(appearance.sound)
        case .add: SystemSound.play(URL(fileURLWithPath: "/System/Library/Sounds/Pop.aiff"))
        }
    }

    /// Plays a theme's sound even when sounds are off (the preview button in Settings).
    static func preview(_ sound: Theme.Sound) { ThemeSoundPlayer.shared.play(sound) }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
