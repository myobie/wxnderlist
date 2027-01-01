import AppKit
import QuartzCore
import WxCore

/// How things move. Everything here follows System Settings ▸ Accessibility
/// ▸ Display ▸ Reduce motion: with it on, changes fade instead of slide, and
/// nothing bounces.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Reduce Transparency: nothing shows through. (The checks say so themselves.)
    static var solid: Bool { solidInChecks ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    nonisolated(unsafe) static var solidInChecks: Bool?

    /// Whether changes animate in this window: only where someone's looking (the key window).
    /// The app checks run in the background, never key: `watched` (their "watched" step) has a
    /// window animate as if it were key, so they see what a person sees.
    @MainActor static func animates(in window: NSWindow?) -> Bool { window.map { $0.isKeyWindow || watched } ?? false }
    nonisolated(unsafe) static var watched = false

    /// Rows that appear or go away.
    static var insertRows: NSTableView.AnimationOptions { reduced ? .effectFade : [.effectFade, .slideDown] }
    static var removeRows: NSTableView.AnimationOptions { reduced ? .effectFade : [.effectFade, .slideUp] }

    /// How long a just-completed to-do stays (ticked and struck through)
    /// before it slides away into Completed, so you see what you did.
    static var completionPause: TimeInterval { reduced ? 0.15 : 0.55 }

    static let quick: TimeInterval = 0.18
    /// Going to another list.
    static let listSwitch: TimeInterval = 0.12
    static let standard: TimeInterval = 0.25

    /// Let the star land under the pointer before the table starts its move.
    static let starHold: TimeInterval = 0.14

    /// Only defer a single upward move. Inserts, deletes and other reorders win immediately.
    static func starMove<Key: Equatable>(from old: [Key], to new: [Key], key: Key) -> (source: Int, destination: Int)? {
        guard old.count == new.count, let source = old.firstIndex(of: key),
              let destination = new.firstIndex(of: key), destination < source,
              old[..<destination] == new[..<destination],
              old[destination..<source].elementsEqual(new[(destination + 1)...source]),
              old[(source + 1)...] == new[(source + 1)...] else { return nil }
        return (source, destination)
    }

    /// Only invalidate while an action is active. The caller cancels on cell reuse.
    @discardableResult
    static func playback(from start: Date?, draw: @escaping @MainActor (ActionMotion) -> Void) -> Task<Void, Never>? {
        guard let start, !reduced else { return nil }
        draw(ActionMotion(since: start))
        return Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                if reduced || Date().timeIntervalSince(start) >= ActionMotion.duration {
                    draw(.settled)
                    return
                }
                draw(ActionMotion(since: start))
            }
        }
    }

    /// A short cross-fade of a view's contents (another list, or all of a list's rows).
    static func crossfade(_ view: NSView, duration: TimeInterval = quick) {
        view.wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = reduced ? 0.08 : duration
        view.layer?.add(fade, forKey: kCATransition)
    }

    /// Runs a change animated (implicitly), or immediately with Reduce motion.
    static func animate(_ duration: TimeInterval = standard, _ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? 0 : duration
            context.allowsImplicitAnimation = true
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            changes()
        } completionHandler: { completion?() }
    }
}
