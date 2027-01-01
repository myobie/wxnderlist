import Foundation

/// Where a chat is scrolled to, and where it goes by itself when its messages or its room change
/// (fixtures/list_chat.json, "scroll"). It follows its end until you scroll up, and again once you're back there.
public struct ChatScroll: Equatable, Sendable {
    /// How tall its messages are; how far down the bottom of what shows is (above the box); how much shows.
    public var end: Double, bottom: Double, height: Double

    public init(end: Double, bottom: Double, height: Double) { (self.end, self.bottom, self.height) = (end, bottom, height) }

    public enum Move: String, Sendable { case end, top }

    /// Let go less than this from the end, it follows the end.
    public static let near: Double = 24
    public var isAtEnd: Bool { bottom >= end - Self.near }

    /// nil: it stays where it is. `.end`: it follows its end, and that isn't what shows (a new message, the keyboard, a
    /// taller box, larger text). `.top`: it all fits, but isn't at its top.
    public func move(follows: Bool) -> Move? {
        if end <= height { return abs(bottom - height) > 0.5 ? .top : nil }
        // Past its end there's nothing: back to it, whatever it follows.
        return bottom > end + 0.5 || (follows && bottom < end - 0.5) ? .end : nil
    }

    /// It was at its end, and there's less room now (the keyboard) or more to show (a new message): nothing was
    /// scrolled, so it follows its end, also where it opened at what's new.
    public func leftItsEnd(since old: ChatScroll) -> Bool {
        old.isAtEnd && !isAtEnd && (height != old.height || (end > old.end && abs(bottom - old.bottom) < 1))
    }
}
