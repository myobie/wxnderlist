import Foundation

/// A row of people's pictures, each overlapping the one before it and cut out of it by
/// a gap (a cut, not a ring of a colour, so it reads on a list's photo as on its
/// colour). The overlap is small enough that the initials of a picture partly under
/// the next one stay whole: the next disc and its gap start `size - overlap - gap`
/// from a picture's left edge, outside its initials (the Mac's tests measure the widest).
public struct AvatarStack: Equatable, Sendable {
    public let size: Double
    public let overlap: Double
    public let gap: Double
    /// The initials' size, as a part of the picture's.
    public let initialsScale: Double

    public init(size: Double, overlap: Double, gap: Double, initialsScale: Double) {
        self.size = size
        self.overlap = overlap
        self.gap = gap
        self.initialsScale = initialsScale
    }

    /// A list's header (Mac, iPhone and iPad).
    public static let header = AvatarStack(size: 28, overlap: 3, gap: 1.4, initialsScale: 0.36)

    /// A list's header while its chat is open beside it (Mac and iPad): smaller, so the capsule round them shows.
    public static let headerOpen = header.scaled(to: 20)
    /// How tall that capsule is; there's as much room beside the pictures as above and below them.
    public static let openCapsule = 32.0
    public static let openRoom = (openCapsule - headerOpen.size) / 2

    /// The same, larger or smaller (the overlap in half points).
    public func scaled(to size: Double) -> AvatarStack {
        let scale = size / self.size
        return AvatarStack(size: size, overlap: (overlap * scale * 2).rounded() / 2, gap: gap * scale, initialsScale: initialsScale)
    }

    public var initialsSize: Double { (size * initialsScale).rounded() }

    /// From a picture's left edge to where the next one's cut begins (on the line
    /// through their centres, where it reaches furthest in).
    public var uncovered: Double { size - overlap - gap }

    /// The widest initials (their ink, centred) a covered picture shows whole.
    public var widestWholeInitials: Double { 2 * (uncovered - size / 2) }

    /// The next picture's disc and its gap, cut out of a picture (in its own frame,
    /// x from its left edge): a circle `gap` wider all round.
    public var cut: (x: Double, y: Double, side: Double) {
        (x: size - overlap - gap, y: -gap, side: size + 2 * gap)
    }

    /// The next picture's own frame, in this one's (x from its left edge): its shape,
    /// grown by `gap` all round, is what's cut out.
    public var next: (x: Double, y: Double, side: Double) { (x: size - overlap, y: 0, side: size) }

    /// What the cut follows: the next picture's shape. People are round; an agent is its
    /// hexagon (AgentAvatar), so the gap in front of an agent is hexagonal, not a notch.
    public enum Shape: Sendable { case circle, hexagon }

    /// The outline cut out of a picture when `shape` is next, before it's grown by `gap`
    /// (drawers grow it: a circle by `cut`, a hexagon by stroking it `2 * gap` wide, so
    /// the gap is the same width all round).
    public func nextOutline(_ shape: Shape) -> [AgentAvatar.Segment] {
        let n = next
        switch shape {
        case .hexagon: return AgentAvatar.hexagon(x: n.x, y: n.y, side: n.side)
        case .circle: return []
        }
    }

    /// From a picture's left edge to where the cut begins, on the line through the centres
    /// (an agent's hexagon is flat there, so it reaches less far in than a disc).
    public func uncovered(_ shape: Shape) -> Double {
        switch shape {
        case .circle: return uncovered
        case .hexagon: return next.x + AgentAvatar.hexagonInset * next.side / 20 - gap
        }
    }
}

/// The comment field's rules (iPhone): Send clears it at once (the comment is in the
/// store as soon as it's written, so the thread shows it); a send that fails puts
/// the words back, ahead of anything typed since, and says why.
public enum CommentDraft {
    /// What Send posts: the field's words, trimmed; nil when there are none.
    public static func toSend(_ field: String) -> String? {
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The field after `sent` failed to post, with `field` typed since.
    public static func afterFailure(sent: String, field: String) -> String {
        let since = field.trimmingCharacters(in: .whitespacesAndNewlines)
        return since.isEmpty ? sent : sent + "\n" + since
    }

    /// What's said when it fails.
    public static func failure(_ reason: String) -> String {
        "Couldn't post your comment: \(reason)"
    }
}
