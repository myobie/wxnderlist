import Foundation

/// A list's chat over its list, on the Mac and the iPhone: a button with the other people's faces, which grows into
/// a new message for a few seconds, or into the chat. Everything is placed here from the state and how far each has
/// grown (`open`, `preview`, `compact`: 0 to 1), so it can be stopped and turned round anywhere. Both apps only draw it.
public enum FloatingChat {
    /// How long a new message shows in words.
    public static let previewFor: TimeInterval = 5
    /// How many faces the button has; more are "+N".
    public static let mostFaces = 3

    public struct Sizes: Equatable, Sendable {
        /// The button: its height, a face in it, how much they overlap, and from its left edge to the first.
        public let button, face, overlap, inset: Double
        /// After the last face: to the icon, and from that to the right edge.
        public let beforeIcon, afterIcon: Double
        public let icon: Double
        /// The count that takes the icon's place, and its room at the sides.
        public let count, countPad, countText: Double
        /// A new message: its height, its writer's face and where that is, and the count's height there.
        public let preview, previewFace, previewInset, previewCount: Double
        /// The open chat's header: its height, a face in it, and how much they overlap.
        public let header, headerFace, headerOverlap: Double
        /// From the card's edges to the faces, the messages and the box.
        public let inside: Double
        /// The card's corners. The bottom ones are round the box's own.
        public let top, bottom: Double
        /// How tall the card is at least (with messages in it), and at most.
        public let least, most: Double
    }

    public static let mac = Sizes(button: 32, face: 20, overlap: 4, inset: 6, beforeIcon: 6, afterIcon: 8, icon: 20, count: 24, countPad: 6, countText: 11,
                                  preview: 32, previewFace: 20, previewInset: 6, previewCount: 24,
                                  header: 48, headerFace: 24, headerOverlap: 3, inside: 12, top: 22, bottom: 22, least: 440, most: 600)
    public static let phone = Sizes(button: 36, face: 24, overlap: 4, inset: 6, beforeIcon: 8, afterIcon: 8, icon: 20, count: 28, countPad: 8, countText: 13,
                                    preview: PhoneDetail.bubbleHeight, previewFace: PhoneDetail.bubbleAvatar, previewInset: 9, previewCount: PhoneDetail.bubbleBadge,
                                    header: 44, headerFace: 28, headerOverlap: 3, inside: 12, top: 26, bottom: 33, least: 300, most: 455)

    // MARK: The button

    /// "3", "99+"; nil for none.
    public static func count(_ unread: Int) -> String? { unread > 99 ? "99+" : unread > 0 ? "\(unread)" : nil }
    /// In a new message it's there from two: one is what you're reading.
    public static func previewCount(_ unread: Int) -> String? { unread > 1 ? count(unread) : nil }

    /// `more`: how wide "+N" is, with its room. `count`: how wide the count's digits are (nil: the icon).
    public static func buttonWidth(faces: Int, more: Double = 0, count: Double?, _ s: Sizes) -> Double {
        let row = faces > 0 ? Double(faces) * (s.face - s.overlap) + s.overlap : 0
        let end = count.map { max(0, countWidth($0, s) - s.count) } ?? 0
        return s.inset + row + more + s.beforeIcon + s.icon + s.afterIcon + end
    }

    public static func countWidth(_ digits: Double, _ s: Sizes) -> Double { max(s.count, digits.rounded(.up) + 2 * s.countPad) }

    /// The Mac's new message is as wide as its words, up to this, and never over the title.
    public static let widestPreview = 328.0
    /// With less room there's no message, only the count.
    public static let leastPreview = 150.0

    /// nil: no room for words. `count`: the count's whole width (0: none).
    public static func macPreviewWidth(words: Double, count: Double, room: Double) -> Double? {
        let most = min(widestPreview, room)
        guard most >= leastPreview else { return nil }
        let wanted = mac.previewInset + mac.previewFace + 8 + words.rounded(.up) + (count > 0 ? 8 + count + 4 : 13)
        return min(wanted, most)
    }

    // MARK: Where things are

    public struct Box: Equatable, Sendable {
        /// From the top left of what it's in, down and to the right.
        public var x, y, width, height: Double
        public var top, bottom: Double
        public init(x: Double, y: Double, width: Double, height: Double, top: Double, bottom: Double) {
            (self.x, self.y, self.width, self.height, self.top, self.bottom) = (x, y, width, height, top, bottom)
        }
        public var maxX: Double { x + width }
        public var maxY: Double { y + height }
    }

    /// The Mac's open chat in its list, `width` by `height`, whose rows end `side` from both edges. `button`: where that
    /// ends, and its top. `title`: where the list's name ends. `tall`: how tall it would be (`macTall`); it
    /// never goes past the list. Beside the title if that fits, else under it, as wide as the list allows.
    public static func macCard(width: Double, height: Double, side: Double, button: (maxX: Double, y: Double), title: Double, tall: Double) -> Box {
        let beside = button.maxX - macWidth >= title + 16
        let y = beside ? button.y : button.y + mac.button + 12
        let wide = beside ? macWidth : min(macWidth, max(0, width - 2 * side))
        let right = beside ? button.maxX : width - side
        return Box(x: right - wide, y: y, width: wide, height: min(tall, max(0, height - y - side)), top: mac.top, bottom: mac.bottom)
    }

    /// How tall the Mac's open chat is where there's room. `content`: everything in it, with its header and its box. `bare`:
    /// nobody has written yet. `set`: the height you dragged it to.
    public static func macTall(content: Double, bare: Bool, set: Double?) -> Double {
        if bare { return min(content, mac.most) }
        return set.map { max(leastSet, $0) } ?? min(max(content, mac.least), mac.most)
    }
    /// Dragged, it's at least this tall.
    public static let leastSet = 240.0

    /// The height to keep for a card dragged to `height`, in a list that has room for `most`.
    public static func macSet(_ height: Double, most: Double) -> Double { max(leastSet, min(height, most)).rounded() }
    public static let macWidth = 376.0

    /// From the screen's sides to the iPhone's card and its new message, and from the keyboard to the card.
    public static let phoneSide = 8.0
    /// While a to-do is being added: the faces, and the newest message in two lines.
    public static let compactHeight = 104.0

    /// The iPhone's: under the title (`top`), in a screen `width` by `height` with the keyboard over its last `keyboard`.
    public static func phoneCard(width: Double, height: Double, keyboard: Double, top: Double, content: Double, box: Double, bare: Bool, writing: Bool) -> Box {
        let wanted = phone.header + content + box
        let tall: Double
        if writing, keyboard > 0 {
            let room = height - keyboard - phoneSide - top
            tall = bare ? min(wanted, room) : room
        } else {
            // (90: the bar at the bottom, where a to-do is added.)
            let most = min(phone.most, (height * 0.56).rounded(), height - top - 90)
            tall = min(max(wanted, bare ? 0 : phone.least), most)
        }
        return Box(x: phoneSide, y: top, width: width - 2 * phoneSide, height: max(0, tall), top: phone.top, bottom: phone.bottom)
    }

    /// The iPhone's new message, across the screen where the card would be.
    public static func phonePreview(width: Double, top: Double) -> Box {
        Box(x: phoneSide, y: top, width: width - 2 * phoneSide, height: phone.preview, top: phone.preview / 2, bottom: phone.preview / 2)
    }

    /// The one shape between the three. (A spring goes a little past its end; the corners don't.)
    public static func shape(button: Box, preview: Box, card: Box, open: Double, preview v: Double) -> Box {
        let rest = 1 - open - v
        func at(_ key: KeyPath<Box, Double>) -> Double { button[keyPath: key] * rest + preview[keyPath: key] * v + card[keyPath: key] * open }
        let width = max(at(\.width), 1), height = max(at(\.height), 1)
        func corner(_ key: KeyPath<Box, Double>) -> Double { min(max(0, at(key)), height / 2, width / 2) }
        return Box(x: at(\.x), y: at(\.y), width: width, height: height, top: corner(\.top), bottom: corner(\.bottom))
    }

    public struct Face: Equatable, Sendable {
        /// Its top left in the shape.
        public var x, y, size, opacity: Double
    }

    /// Where the `index`th face is as the button grows: the same one from the button into the header. `writes`: it's the
    /// one who wrote the new message. `extra`: it's only there for that (not one of the button's).
    public static func face(_ index: Int, writes: Bool, extra: Bool = false, open: Double, preview v: Double, _ s: Sizes) -> Face {
        let rest = 1 - open - v, i = Double(index)
        let small = (x: s.inset + i * (s.face - s.overlap), y: (s.button - s.face) / 2, size: s.face)
        let large = (x: s.inside + i * (s.headerFace - s.headerOverlap), y: s.inside, size: s.headerFace)
        let said = writes ? (x: s.previewInset, y: (s.preview - s.previewFace) / 2, size: s.previewFace)
            : (x: s.previewInset + (s.previewFace - s.face) / 2, y: (s.preview - s.face) / 2, size: s.face)
        let opacity = extra ? step(0.3, 0.9, v) : writes ? 1 : 1 - step(0.1, 0.75, v)
        return Face(x: small.x * rest + said.x * v + large.x * open, y: small.y * rest + said.y * v + large.y * open,
                    size: max(1, small.size * rest + said.size * v + large.size * open), opacity: opacity)
    }

    /// How much of each part shows on the way.
    public struct Parts: Equatable, Sendable {
        /// The button's icon or count; the new message's words; the chat; its ⋯ and ×; the shadow, and the card's own colour.
        public var icon, words, chat, controls, lift: Double
        /// The chat comes down into its place by this much.
        public var chatY: Double
    }

    /// `previewFloats`: a new message has a shadow (the iPhone's; the Mac's is flat in the header).
    public static func parts(open: Double, preview v: Double, previewFloats: Bool) -> Parts {
        Parts(icon: 1 - step(0.02, 0.25, open + v), words: step(0.5, 0.95, v) * (1 - step(0, 0.3, open)), chat: step(0.05, 0.4, open),
              controls: step(0.45, 0.9, open), lift: step(0, 0.3, previewFloats ? open + v : open), chatY: (1 - step(0.3, 1, open)) * -8)
    }

    /// 0 up to `a`, 1 from `b`, and eased between.
    public static func step(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Movement

    /// How fast a spring is, in seconds, and how little it swings past its end (1: not at all).
    public struct Pace: Equatable, Sendable {
        public var response, damping: Double
        public init(_ response: Double, _ damping: Double) { (self.response, self.damping) = (response, damping) }
    }

    /// An app's own: for opening, closing, a new message, and the small card while a to-do is added.
    public struct Paces: Sendable { public let opens, closes, preview, compact: Pace }
    public static let macPaces = Paces(opens: Pace(0.26, 0.9), closes: Pace(0.22, 1), preview: Pace(0.28, 0.9), compact: Pace(0.28, 0.95))
    public static let phonePaces = Paces(opens: Pace(0.30, 0.88), closes: Pace(0.26, 1), preview: Pace(0.30, 0.9), compact: Pace(0.28, 0.95))

    /// A spring. Both apps step it themselves. It can change its pace and its target on its way, and keeps its speed.
    public struct Spring: Equatable, Sendable {
        public var value: Double, speed = 0.0, target: Double
        public var pace: Pace

        public init(_ value: Double, _ pace: Pace) { self.value = value; target = value; self.pace = pace }
        /// However hard it was let go, it's no faster than `most`, and on its way to its end no faster than it can stop there.
        public mutating func hold(within most: Double) {
            let left = target - value, limit = speed * left > 0 ? min(most, abs(left) * 2 * .pi / pace.response) : most
            speed = min(limit, max(-limit, speed))
        }
        /// There at once.
        public mutating func jump(to end: Double) { (value, speed, target) = (end, 0, end) }
        public mutating func settle() { jump(to: target) }
        public var rests: Bool { value == target && speed == 0 }

        /// `seconds` later. Turned round on its way, it keeps its speed.
        public mutating func move(_ seconds: Double) {
            guard !rests else { return }
            let w = 2 * Double.pi / pace.response, steps = 4, h = min(max(0, seconds), 0.034) / Double(steps)
            for _ in 0..<steps {
                speed += (-w * w * (value - target) - 2 * pace.damping * w * speed) * h
                value += speed * h
            }
            if abs(value - target) < 0.0006, abs(speed) < 0.01 { (value, speed) = (target, 0) }
        }
    }

    // MARK: The finger (iPhone)

    /// Pushing the header up by this much would close a card this tall.
    public static func reach(card height: Double) -> Double { max(150, height * 0.8) }
    /// Pulling the button down by this much would open it.
    public static let pull = 230.0

    /// How open the card is with the finger `moved` down (up: less than 0) from where it was `from`. Pulled further
    /// than open, it gives a little.
    public static func dragged(from: Double, moved: Double, reach: Double) -> Double {
        let to = from + moved / reach
        return to <= 1 ? max(0, to) : 1 + 0.02 * (1 - 1 / (1 + (to - 1) * reach / 90))
    }

    /// Let go there, at `speed` (points a second, down): whether the chat is open then.
    public static func opens(at open: Double, speed: Double, wasOpen: Bool) -> Bool {
        wasOpen ? open >= 0.7 && speed >= -450 : open > 0.35 || speed > 450
    }

    /// Whether a new message pushed up by this much folds away.
    public static func folds(moved: Double, speed: Double) -> Bool { moved < -18 || speed < -250 && moved < 0 }

    // MARK: The iPhone's path

    /// What the screens' stack has of the path: the chat floats over its list, so it's no screen of its own.
    public static func stack<Screen>(_ path: [Screen], isChat: (Screen) -> Bool) -> [Screen] { path.filter { !isChat($0) } }

    /// The path after the stack went somewhere: the chat stays open over its list, also with a to-do over both.
    public static func went<Screen: Equatable>(to stack: [Screen], from path: [Screen], isChat: (Screen) -> Bool) -> [Screen] {
        guard path.count > 1, isChat(path[1]), let list = stack.first, list == path[0] else { return stack }
        return [list, path[1]] + stack.dropFirst()
    }
}

extension ColorSet {
    /// The set for a card floating over the rows, and everything on it: in dark, where a shadow hardly shows, all its
    /// grounds are 3 points of OKLCH lightness nearer white. In light, as it is.
    public var floating: ColorSet {
        guard dark else { return self }
        var lifted = resolved.filter { values[$0.key] != nil }
        for id in ["bg.raised", "bg.selected", "fill.base", "fill.hover", "fill.pressed"] {
            guard let hex = resolved[id] else { continue }
            let c = ColorSystem.M.oklch(hex)
            lifted[id] = ColorSystem.M.color(c.lightness + 0.03, c.chroma, c.hue)
        }
        return ColorSet(dark: dark, values: lifted)
    }
}

/// The shadow of what floats over the rows: a wide one and a close one.
public enum FloatingShadow {
    public static let wide = (y: 16.0, blur: 44.0, spread: -10.0), close = (y: 3.0, blur: 12.0)
    public static func opacity(dark: Bool) -> (wide: Double, close: Double) { dark ? (0.42, 0.18) : (0.17, 0.06) }
    /// The light one's colour.
    public static let color = "#34261A"
}
