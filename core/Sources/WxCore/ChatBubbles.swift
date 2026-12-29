import Foundation

/// How a chat's bubbles sit together: who has the face, which corners are joined, how wide they get.
/// The same on every client: fixtures/list_chat.json, `bubbles`. (Your own bubble's colour is
/// `ColorTemplate.myBubble`.)
public enum ChatBubbles {
    /// How big they are on a kind of device; everything else about them is the same.
    public struct Sizes: Equatable, Sendable {
        /// The message's text, and from line to line of it.
        public let text, line: Double
        /// Space inside a bubble, left and right, above and below.
        public let padX, padY: Double
        public let corner, joinedCorner: Double
        /// Between bubbles of one run, and between runs (who and when shows in there).
        public let joinedGap, gap: Double
        public let faceSize: Double
        /// Between a face and the bubble it's beside.
        public let faceGap: Double
    }

    public static let mac = Sizes(text: DetailDesign.commentText, line: DetailDesign.commentLine, padX: 10, padY: 6, corner: 12, joinedCorner: 6, joinedGap: 3, gap: 18, faceSize: 20, faceGap: 4)
    /// iPhone and iPad.
    public static let phone = Sizes(text: 16, line: 22, padX: 12.5, padY: 7.5, corner: 15, joinedCorner: 7.5, joinedGap: 4, gap: 22, faceSize: 25, faceGap: 5)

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
    public static func corners(width: Double, above: Double?, below: Double?, _ sizes: Sizes) -> Corners {
        func far(_ other: Double?) -> Double { other.map { width <= $0 + 1 } == true ? sizes.joinedCorner : sizes.corner }
        return Corners(nearTop: above == nil ? sizes.corner : sizes.joinedCorner, nearBottom: sizes.joinedCorner, farTop: far(above), farBottom: far(below))
    }

    // MARK: The face

    /// Where the face of someone else's run is.
    public enum Face: String, CaseIterable, Sendable {
        /// Beside the last bubble, level with its bottom.
        case beside
        /// Over the first bubble's left edge, level with the first line of its text.
        case firstLine = "first_line"

        /// How far in the bubbles start.
        public func indent(_ sizes: Sizes) -> Double {
            switch self {
            case .beside: sizes.faceSize + sizes.faceGap
            case .firstLine: sizes.faceSize - 4
            }
        }

        /// The gap around it in the card's colour, where it's over a bubble.
        public var ring: Double { self == .firstLine ? 2 : 0 }

        public func isOn(_ place: Place) -> Bool { self == .beside ? place.isLast : place.isFirst }
    }

    /// The one the apps draw.
    public static let face = Face.beside

    // MARK: Width

    /// What a bubble always leaves free of the chat's width.
    public static let margin = 72.0
    /// The widest a bubble gets in a chat this wide: a long answer never takes the full width.
    public static func maxWidth(chat: Double) -> Double { max(120, chat - margin) }
}
