import Foundation

/// How a chat's bubbles sit together: who has the face, which corners are joined, how wide they get.
/// The same on every client: fixtures/list_chat.json, `bubbles`. (Your own bubble's colour is
/// `ColorTemplate.myBubble`.)
public enum ChatBubbles {
    /// Space inside a bubble, left and right, above and below.
    public static let padX = 10.0, padY = 6.0
    public static let corner = 12.0, joinedCorner = 6.0
    /// Between bubbles of one run, and between runs (who and when shows in there).
    public static let joinedGap = 3.0, gap = 18.0

    // MARK: Runs

    /// Where a bubble is in its run: messages in a row by one author.
    public struct Place: Equatable, Sendable {
        public let isFirst: Bool, isLast: Bool
        public init(isFirst: Bool, isLast: Bool) {
            self.isFirst = isFirst
            self.isLast = isLast
        }
    }

    /// `authors`: who wrote each bubble, from top to bottom.
    public static func places(_ authors: [String]) -> [Place] {
        authors.indices.map { i in
            Place(isFirst: i == 0 || authors[i - 1] != authors[i], isLast: i == authors.count - 1 || authors[i + 1] != authors[i])
        }
    }

    // MARK: Corners

    /// `near`: on the side its run lines up on (left for others, right for you). `far`: the other side.
    public struct Corners: Equatable, Sendable {
        public let nearTop, nearBottom, farTop, farBottom: Double
        public init(nearTop: Double, nearBottom: Double, farTop: Double, farBottom: Double) {
            self.nearTop = nearTop
            self.nearBottom = nearBottom
            self.farTop = farTop
            self.farBottom = farBottom
        }
    }

    /// Tighter corners where a bubble is joined to the one above or below in its run (their widths; nil: none).
    /// The far corner of a wider one meets nothing, so it stays round. At the bottom, on the
    /// author's side, it's always tight.
    public static func corners(width: Double, above: Double?, below: Double?) -> Corners {
        func far(_ other: Double?) -> Double { other.map { width <= $0 + 1 } == true ? joinedCorner : corner }
        return Corners(nearTop: above == nil ? corner : joinedCorner, nearBottom: joinedCorner, farTop: far(above), farBottom: far(below))
    }

    // MARK: The face

    /// Where the face of someone else's run is.
    public enum Face: String, CaseIterable, Sendable {
        /// Beside the last bubble, level with its bottom.
        case beside
        /// Over the first bubble's left edge, level with the first line of its text.
        case firstLine = "first_line"

        /// How far in the bubbles start.
        public var indent: Double {
            switch self {
            case .beside: ChatBubbles.faceSize + ChatBubbles.faceGap
            case .firstLine: ChatBubbles.faceSize - 4
            }
        }

        /// The gap around it in the card's colour, where it's over a bubble.
        public var ring: Double { self == .firstLine ? 2 : 0 }

        public func isOn(_ place: Place) -> Bool { self == .beside ? place.isLast : place.isFirst }
    }

    public static let faceSize = 20.0
    /// Between a face and the bubble it's beside.
    public static let faceGap = 4.0
    /// The one the apps draw.
    public static let face = Face.beside

    // MARK: Width

    /// The widest a bubble gets in a chat this wide: a long answer never takes the full width.
    public static func maxWidth(chat: Double) -> Double { max(120, chat - 72) }
}
