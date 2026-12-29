import Foundation

/// Where a chat is scrolled to, and where it goes by itself when its messages or its room change
/// (fixtures/list_chat.json, "scroll"). At its end it stays there; scrolled up, it stays put.
public struct ChatScroll: Equatable, Sendable {
    /// How tall its messages are; how far down the bottom of what shows is (above the box); how much shows.
    public var end: Double, bottom: Double, height: Double

    public init(end: Double, bottom: Double, height: Double) { (self.end, self.bottom, self.height) = (end, bottom, height) }

    public enum Move: String, Sendable { case end, top }

    /// Less than this from the end counts as there.
    public static let near: Double = 24
    public var isAtEnd: Bool { bottom >= end - Self.near }

    /// nil: it stays where it is. `.end`: it was at the end and that moved away (a new message, the keyboard, a
    /// taller box); scrolling up yourself changes neither the end nor how much shows. `.top`: it all fits, but was
    /// left lower than its top as its room changed (a finger pulling it down is the caller's to know).
    public func move(from old: ChatScroll) -> Move? {
        if old.isAtEnd, !isAtEnd, end > old.end || height < old.height { return .end }
        return end <= height && bottom < height - 0.5 ? .top : nil
    }
}
