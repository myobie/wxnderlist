import Foundation

/// A list's chat over its list, on the Mac, the iPhone, the iPad and Android: a button with the other people's faces, which grows into
/// a new message for a few seconds, or into the chat. Everything is placed here from the state and how far each has
/// grown (`open`, `preview`, `compact`: 0 to 1), so it can be stopped and turned round anywhere. The apps only draw it.
/// The cases every client passes: fixtures/floating_chat.json.
public enum FloatingChat {
    /// How long a new message shows in words.
    public static let previewFor: TimeInterval = 5
    /// Beside a list's name there's Share while nobody else is on it, and the people's button once someone is. Not for the
    /// Inbox, which can't be shared, nor a list you're only invited to.
    public static func offersShare(inbox: Bool, others: Int, invited: Bool) -> Bool { !inbox && others == 0 && !invited }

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
    /// Beside or under a wide list's name (an iPad, an open folding iPhone): the iPhone's, with the Mac's new message and heights.
    public static let pad = Sizes(button: 36, face: 24, overlap: 4, inset: 6, beforeIcon: 8, afterIcon: 8, icon: 20, count: 28, countPad: 8, countText: 13,
                                  preview: 36, previewFace: 24, previewInset: 6, previewCount: 28,
                                  header: 44, headerFace: 28, headerOverlap: 3, inside: 12, top: 26, bottom: 33, least: 440, most: 600)

    /// The iPhone's and the iPad's round buttons in the header (⋯, and × on an iPad): their size, and the same room to the card's top,
    /// to its right edge and between them. Their middle is the faces', and their round edge follows the card's corner.
    public static let control = 32.0, controlGap = 10.0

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
    public static func macPreviewWidth(words: Double, count: Double, room: Double) -> Double? { previewWidth(words, count, room, widest: widestPreview, mac) }
    /// The iPad's, the same way.
    public static func padPreviewWidth(words: Double, count: Double, room: Double) -> Double? { previewWidth(words, count, room, widest: widestPadPreview, pad) }
    public static let widestPadPreview = 380.0
    /// From the words to the line's right edge, without a count.
    public static let afterWords = 13.0

    private static func previewWidth(_ words: Double, _ count: Double, _ room: Double, widest: Double, _ s: Sizes) -> Double? {
        let most = min(widest, room)
        guard most >= leastPreview else { return nil }
        let wanted = s.previewInset + s.previewFace + 8 + words.rounded(.up) + (count > 0 ? 8 + count + 4 : afterWords)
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

    /// The iPad's open chat in its list, placed as the Mac's. `under`: its top where it doesn't fit beside the name. `free`: what stays
    /// free under it; the `keyboard` covers the list's last points, and the card ends `padOverKeyboard` above it. `tall`: as `macTall` says.
    public static func padCard(width: Double, height: Double, keyboard: Double, side: Double, button: (maxX: Double, y: Double), title: Double, under: Double, free: Double, tall: Double) -> Box {
        let beside = button.maxX - padWidth >= title + 16
        let y = beside ? button.y : under
        let wide = beside ? padWidth : min(padWidth, max(0, width - 2 * side))
        let end = keyboard > 0 ? max(free, keyboard + padOverKeyboard) : free
        return Box(x: (beside ? button.maxX : width - side) - wide, y: y, width: wide, height: min(tall, max(0, height - y - end)), top: pad.top, bottom: pad.bottom)
    }
    public static let padWidth = 386.0, padOverKeyboard = 12.0

    /// From the screen's sides to the iPhone's card and its new message, and from the keyboard to the card.
    public static let phoneSide = 8.0
    /// While a to-do is being added: the faces, and the newest message in two lines.
    public static let compactHeight = 104.0

    /// The iPhone's: under the title (`top`), in a screen `width` by `height` with the keyboard over its last `keyboard`.
    /// `tall`: how far it's pulled from as tall as its messages (0) to down to the bar at the bottom (1).
    public static func phoneCard(width: Double, height: Double, keyboard: Double, top: Double, content: Double, box: Double, bare: Bool, writing: Bool, tall pulled: Double = 0) -> Box {
        let wanted = phone.header + content + box
        let tall: Double
        if writing, keyboard > 0 {
            let room = height - keyboard - phoneSide - top
            tall = bare ? min(wanted, room) : room
        } else {
            let normal = min(max(wanted, bare ? 0 : phone.least), phoneMost(height: height, top: top))
            tall = bare ? normal : normal + (max(normal, phoneTall(height: height, top: top)) - normal) * pulled
        }
        return Box(x: phoneSide, y: top, width: width - 2 * phoneSide, height: max(0, tall), top: phone.top, bottom: phone.bottom)
    }

    /// The most it is by itself, and how tall it is pulled down. (90: the bar at the bottom, where a to-do is added.)
    public static func phoneMost(height: Double, top: Double) -> Double { min(phone.most, (height * 0.56).rounded(), height - top - 90) }
    public static func phoneTall(height: Double, top: Double) -> Double { height - top - 90 }

    /// Whether the iPhone's card has a handle under its box: with more messages than fit, and while it's tall (to get back).
    /// `content`: the messages and the box.
    public static func phoneHandle(height: Double, top: Double, content: Double, tall: Bool, bare: Bool, keyboard: Bool, compact: Bool) -> Bool {
        guard !bare, !keyboard, !compact, phoneTall(height: height, top: top) - phoneMost(height: height, top: top) >= 40 else { return false }
        return tall || phone.header + content > phoneMost(height: height, top: top)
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

    /// A spring. The apps step it themselves. It can change its pace and its target on its way, and keeps its speed.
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

    // MARK: A window of its own (Mac)

    /// The open chat's header, dragged this far from its place: what becomes of the card.
    public enum Pull: Equatable, Sendable {
        /// A click, or a hand that isn't quite still.
        case still
        /// It's with the pointer, and springs back when it's let go.
        case held
        /// It's a window.
        case out
    }

    public static let pullStarts = 4.0, pullsOut = 36.0

    /// `caught`: it was already on its way (springing back), so it's with the pointer from the first point.
    public static func pull(x: Double, y: Double, caught: Bool = false) -> Pull {
        let far = (x * x + y * y).squareRoot()
        return far >= pullsOut ? .out : caught || far >= pullStarts ? .held : .still
    }

    /// The window the first time it's opened, and how small it can be.
    public static let windowSize = CGSize(width: macWidth, height: 620), leastWindow = 320.0
    /// In it, the faces and the name make room for the window's buttons: from the last of those to the first face.
    public static let afterLights = 12.0

    // (From here on as the Mac counts: from the bottom left of the screens, up.)

    /// The window a pulled card becomes: the card, where it is. A smaller one grows to the right and down.
    public static func window(pulled card: CGRect) -> CGRect {
        let width = max(card.width, leastWindow), height = max(card.height, leastWindow)
        return CGRect(x: card.minX, y: card.maxY - height, width: width, height: height)
    }

    /// Where the pointer has moved it: its header never goes under the menu bar. `screen`: what's free of the pointer's screen.
    public static func window(_ frame: CGRect, movedBy x: Double, _ y: Double, screen: CGRect?) -> CGRect {
        let moved = frame.offsetBy(dx: x, dy: y)
        guard let screen, moved.maxY > screen.maxY else { return moved }
        return moved.offsetBy(dx: 0, dy: screen.maxY - moved.maxY)
    }

    /// Where the window opens without being pulled. `kept`: where you left it, if its header can still be reached there. Else
    /// beside the lists' window, or over its right side where the screen has no room. `taken`: other chats' windows.
    public static func window(kept: CGRect?, lists: CGRect?, screens: [CGRect], taken: [CGRect] = []) -> CGRect {
        var frame = kept.flatMap { reachable($0, screens) } ?? first(lists, screens)
        while taken.contains(where: { abs($0.minX - frame.minX) < 1 && abs($0.maxY - frame.maxY) < 1 }) { frame = frame.offsetBy(dx: 28, dy: -28) }
        return frame
    }

    private static func reachable(_ kept: CGRect, _ screens: [CGRect]) -> CGRect? {
        let frame = window(pulled: kept), header = CGRect(x: frame.minX, y: frame.maxY - mac.header, width: frame.width, height: mac.header)
        return screens.contains { let seen = $0.intersection(header); return seen.width >= 120 && seen.height >= mac.header / 2 } ? frame : nil
    }

    private static func first(_ lists: CGRect?, _ screens: [CGRect]) -> CGRect {
        func shared(_ screen: CGRect) -> Double { lists.map { let both = screen.intersection($0); return both.width * both.height } ?? 0 }
        guard let screen = screens.max(by: { shared($0) < shared($1) }) else { return CGRect(origin: .zero, size: windowSize) }
        let width = windowSize.width, height = max(leastWindow, min(windowSize.height, screen.height - 16))
        guard let lists else { return CGRect(x: screen.midX - width / 2, y: screen.midY - height / 2, width: width, height: height) }
        let right = lists.maxX + 12, left = lists.minX - 12 - width
        let x = right + width <= screen.maxX ? right : left >= screen.minX ? left : screen.maxX - 8 - width
        let top = min(screen.maxY - 8, max(screen.minY + 8 + height, lists.maxY - 72))
        return CGRect(x: max(screen.minX, x), y: top - height, width: width, height: height)
    }

    // MARK: The finger (iPhone and iPad)

    /// Pushing the header up by this much would close a card this tall.
    public static func reach(card height: Double) -> Double { max(leastReach, height * 0.8) }
    /// An iPad's card, however tall: its header is near the screen's top, so a finger can't go further.
    public static let leastReach = 150.0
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

    public enum PhoneSize: Equatable, Sendable { case normal, tall, closed }

    /// The handle under the box, `moved` down from a card that was tall or not: how tall it is now (0 to 1), and how open.
    /// `span`: how much taller tall is. Pushed up past its normal height, it closes as with the header.
    public static func pulled(moved: Double, wasTall: Bool, span: Double, reach: Double) -> (tall: Double, open: Double) {
        let at = (wasTall ? span : 0) + moved
        if at < 0 { return (0, dragged(from: 1, moved: at, reach: reach)) }
        // Past its end it gives a little.
        let over = max(0, at - span)
        return (min(1, at / span) + 12 * (1 - 1 / (1 + over / 90)) / span, 1)
    }

    /// Let go there, at `speed` (points a second, down).
    public static func size(moved: Double, speed: Double, wasTall: Bool, span: Double, reach: Double) -> PhoneSize {
        let now = pulled(moved: moved, wasTall: wasTall, span: span, reach: reach)
        if now.open < 1 { return opens(at: now.open, speed: speed, wasOpen: true) ? .normal : .closed }
        // A tall one goes back first: only a very fast push closes it at once.
        if wasTall, speed < -2200 { return .closed }
        if abs(speed) > 450 { return speed > 0 ? .tall : .normal }
        return now.tall >= 0.5 ? .tall : .normal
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

/// What lies over the messages (the box, the round buttons) is see-through, over a stronger blur of them.
extension ColorSet.Colors {
    /// How much of its own colour it has, and how much of the card's colour lies over the blurred messages behind it.
    public static let surfaceAlpha = 0.88, surfaceVeil = 0.4

    /// The box's and the round buttons' colour: half a step stronger than a bubble's, so they stand out from one beside them.
    public var fillOver: String {
        let ground = Self.parts(bgRaised)
        return Self.hex(zip(Self.parts(fillArea, over: ground), Self.parts(fillBase, over: ground)).map { ($0 + $1) / 2 })
    }

    /// The card's colour over the messages under the header and the box: from the inner end of that edge in even steps to
    /// `veilSoft` further out, and then at the card's edge.
    public static let veil: [Double] = [0, 0.05, 0.18, 0.36, 0.56, 0.7]
    public static let veilSoft = 60.0

    /// `color` for something that lies over the messages: where there are none it looks like `color` on the card.
    public func surface(_ color: String, alpha: Double = surfaceAlpha) -> String {
        let ground = Self.parts(bgRaised), own = Self.parts(color, over: ground)
        let c = zip(own, ground).map { min(255, max(0, ($0 - $1 * (1 - alpha)) / alpha)) }
        return "rgba(\(c[0]), \(c[1]), \(c[2]), \(alpha))"
    }

    /// `ink` on the surface of `color`, nearer the text's colour where it would have less contrast than `least`: on the card,
    /// and with one of your own messages behind it.
    public func ink(_ ink: String, on color: String, least: Double) -> String {
        let ground = Self.parts(bgRaised), grounds = [ground, behind].map { Self.hex(Self.parts(surface(color), over: $0)) }
        let from = Self.parts(ink, over: ground), to = Self.parts(fgPrimary, over: ground)
        // (A few themes' text has less than that too: on from there to white or black.)
        let end = [Double](repeating: dark ? 255 : 0, count: 3)
        for step in 0...40 {
            let t = Double(step) / 20, c = t <= 1 ? zip(from, to).map { $0 * (1 - t) + $1 * t } : zip(to, end).map { $0 * (2 - t) + $1 * (t - 1) }
            if grounds.allSatisfy({ ColorSystem.M.contrast(Self.hex(c), $0) >= least }) { return step == 0 ? ink : Self.hex(c) }
        }
        return dark ? "#FFFFFF" : "#000000"
    }

    /// One of your own messages, as it is behind what lies over it.
    var behind: [Double] { zip(Self.parts(myBubble, over: Self.parts(bgRaised)), Self.parts(bgRaised)).map { $0 * (1 - Self.surfaceVeil) + $1 * Self.surfaceVeil } }

    /// Red, green and blue (0 to 255) of "#rrggbb" or "rgba(r, g, b, a)" on a ground.
    static func parts(_ css: String, over ground: [Double] = [0, 0, 0]) -> [Double] {
        if css.hasPrefix("#") { return ColorSystem.M.rgb(css).map { Double($0) } }
        let c = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard c.count == 4 else { return ground }
        return zip(c, ground).map { $0 * c[3] + $1 * (1 - c[3]) }
    }

    static func hex(_ c: [Double]) -> String { "#" + c.map { String(format: "%02X", Int($0.rounded())) }.joined() }
}

/// The shadow of what floats over the rows: a wide one and a close one.
public enum FloatingShadow {
    public static let wide = (y: 16.0, blur: 44.0, spread: -10.0), close = (y: 3.0, blur: 12.0)
    public static func opacity(dark: Bool) -> (wide: Double, close: Double) { dark ? (0.2, 0.08) : (0.17, 0.06) }
    /// The light one's colour.
    public static let color = "#34261A"
}
