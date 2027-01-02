import Foundation

extension FloatingChat {
    /// The floating chat as one value: what it's on its way to, the springs that take it there, a finger that holds it, and
    /// where everything is meanwhile. Android draws its chat from it (docs/android.md). The Mac and the iPhone step the same springs
    /// with what their systems have for it (`ChatMotion` in each).
    public struct Motion: Equatable, Sendable {
        /// What it should be: the chat is open, a new message shows, a to-do is being added under the open chat, it's pulled tall.
        public struct Target: Equatable, Sendable {
            public var open, preview, compact, tall: Bool
            public init(open: Bool = false, preview: Bool = false, compact: Bool = false, tall: Bool = false) {
                (self.open, self.preview, self.compact, self.tall) = (open, preview && !open, compact && open, tall)
            }
        }

        /// What it's in, from the top left.
        public struct Room: Equatable, Sendable {
            public var width, height: Double
            /// Under the list's name: where the card's top is.
            public var top: Double
            public var button: Box
            /// How much of the bottom the chat's own keyboard covers now, and once it's up.
            public var keyboard, keyboardFull: Double
            /// In a wide list (`pad`): what stays free under the card, and how wide a new message's words are with their count (nil: no room).
            public var free: Double
            public var said: Double?
            public init(width: Double, height: Double, top: Double, button: Box, keyboard: Double = 0, keyboardFull: Double = 0, free: Double = 90, said: Double? = nil) {
                (self.width, self.height, self.top, self.button) = (width, height, top, button)
                (self.keyboard, self.keyboardFull, self.free, self.said) = (keyboard, keyboardFull, free, said)
            }
        }

        /// A wide list's card (`pad`), or the phone's.
        public var wide = false
        /// Nobody has written yet; how tall a wide one was dragged (nil: as its messages).
        public var bare = false
        public var set: Double?

        public private(set) var target = Target()
        public private(set) var open = Spring(0, phonePaces.opens), preview = Spring(0, phonePaces.preview)
        public private(set) var compact = Spring(0, phonePaces.compact), tall = Spring(0, phonePaces.compact), content = Spring(0, phonePaces.opens)
        private var messages = 0.0, box = 0.0
        private var held: Held?

        private struct Held: Equatable {
            var open: Double, preview: Double, reach: Double
            /// The handle's: how much taller tall is (a phone), or how tall the card was (a wide one).
            var span: Double?, height: Double?
        }

        public init() {}

        public var sizes: Sizes { wide ? pad : phone }
        public var isHeld: Bool { held != nil }
        /// There's more than the button.
        public var active: Bool { open.value != 0 || open.target != 0 || preview.value != 0 || preview.target != 0 || held != nil }
        public var rests: Bool { held == nil && open.rests && preview.rests && compact.rests && tall.rests && content.rests }

        // MARK: Where it goes

        /// `still`: at once (nothing moves by itself on this device).
        public mutating func go(_ new: Target, still: Bool = false) {
            guard new != target || still else { return }
            target = new
            guard held == nil else { return }
            head()
            if still { settle() }
        }

        private mutating func head() {
            open.target = target.open ? 1 : 0
            open.pace = target.open ? phonePaces.opens : phonePaces.closes
            preview.target = target.preview ? 1 : 0
            compact.target = target.compact ? 1 : 0
            tall.target = target.tall ? 1 : 0
            // (Closed, there's nothing to see of it.)
            if open.value == 0 { tall.settle() }
            open.hold(within: 8)
        }

        public mutating func settle() {
            open.settle()
            preview.settle()
            compact.settle()
            tall.settle()
            content.settle()
        }

        /// How tall the messages and the box came out (0: not known yet). The first time, and while it's hardly open, without moving there.
        public mutating func measured(messages: Double, box: Double) {
            (self.messages, self.box) = (messages, box)
            guard held?.height == nil, messages > 0, box > 0 else { return }
            let all = messages + box
            let wanted = wide ? macTall(content: pad.header + all, bare: bare, set: set) - pad.header : all
            guard abs(wanted - content.target) > 0.25 else { return }
            content.target = wanted
            if content.value == 0 || open.value < 0.3 { content.jump(to: wanted) }
        }

        // MARK: A finger

        /// It takes hold of the button, the header or a new message. `reach`: how far it is from closed to open.
        public mutating func hold(reach: Double) {
            guard held == nil else { return }
            held = Held(open: open.value, preview: preview.value, reach: reach)
            (open.speed, preview.speed, tall.speed) = (0, 0, 0)
        }

        /// It takes hold of the handle under the box.
        public mutating func holdHandle(_ room: Room) {
            guard held == nil else { return }
            let card = rest(room), span = span(room)
            hold(reach: wide ? leastReach : reach(card: card.height))
            if wide { held?.height = card.height } else { held?.span = span }
        }

        /// It's `moved` down since (up: less than 0).
        public mutating func drag(_ moved: Double, _ room: Room) {
            guard let held else { return }
            if let height = held.height {
                content.jump(to: macSet(height + moved, most: most(room)) - pad.header)
            } else if let span = held.span {
                (tall.value, open.value) = FloatingChat.pulled(moved: moved, wasTall: target.tall, span: span, reach: held.reach)
            } else {
                open.value = dragged(from: held.open, moved: moved, reach: held.reach)
                // Pulled open, the words make way.
                preview.value = held.preview * max(0, 1 - open.value)
            }
        }

        /// Android's back, this far along (0 to 1): the chat begins to close, and goes on or comes back from there. (Held first.)
        public mutating func back(_ progress: Double) {
            guard let held else { return }
            open.value = held.open * (1 - 0.3 * min(1, max(0, progress)))
        }

        /// What letting go asks for. The state says so next (`go`), and it goes on from there at its speed.
        public enum Release: Equatable, Sendable {
            case open, closed
            case tall(Bool)
            /// A wide one's height, to keep.
            case height(Double)
            /// A new message, pushed away.
            case folded
        }

        /// Let go, `moved` down since, at `speed` (a second, down).
        public mutating func letGo(_ moved: Double, speed: Double, _ room: Room) -> Release {
            guard let held else { return target.open ? .open : .closed }
            self.held = nil
            defer { head() }
            if let height = held.height {
                let kept = moved == 0 ? set : macSet(height + moved, most: most(room))
                set = kept
                measured(messages: messages, box: box)
                return .height(kept ?? height)
            }
            if let span = held.span {
                switch size(moved: moved, speed: speed, wasTall: target.tall, span: span, reach: held.reach) {
                case .closed:
                    open.speed = speed / held.reach
                    return .closed
                case .tall:
                    tall.speed = max(-8, min(8, speed / span))
                    return .tall(true)
                case .normal:
                    tall.speed = max(-8, min(8, speed / span))
                    return .tall(false)
                }
            }
            let opens = opens(at: open.value, speed: speed, wasOpen: target.open)
            open.speed = speed / held.reach
            if target.preview, !opens || moved <= 0, folds(moved: moved, speed: speed) { return .folded }
            return opens ? .open : .closed
        }

        // MARK: Moving

        public mutating func move(_ seconds: Double) {
            if held == nil {
                open.move(seconds)
                preview.move(seconds)
                tall.move(seconds)
            }
            compact.move(seconds)
            content.move(seconds)
        }

        // MARK: Where everything is

        /// The card once it's open. `pulled`: how tall a phone's is (0 to 1).
        private func card(_ room: Room, keyboard: Double, pulled: Double = 0, wanted: Double? = nil) -> Box {
            guard wide else {
                return phoneCard(width: room.width, height: room.height, keyboard: keyboard, top: room.top, content: content.value > 0 ? content.value : 1000, box: 0,
                                 bare: bare, writing: keyboard > 0, tall: pulled)
            }
            let wanted = wanted ?? (content.value > 0 ? pad.header + content.value : macTall(content: 1000, bare: bare, set: set))
            return padCard(width: room.width, height: room.height, keyboard: keyboard, side: 16, button: (room.button.maxX, room.button.y), title: .infinity,
                           under: room.top, free: room.free, tall: wanted)
        }

        private func rest(_ room: Room) -> Box { card(room, keyboard: 0, pulled: tall.value) }
        private func most(_ room: Room) -> Double { card(room, keyboard: 0, wanted: .greatestFiniteMagnitude).height }
        private func span(_ room: Room) -> Double { max(1, phoneTall(height: room.height, top: room.top) - card(room, keyboard: 0).height) }

        public struct Frame: Equatable, Sendable {
            /// The shape that is the button, the new message, the chat and everything between.
            public var box: Box
            /// How large the chat in it is: that size all along, the shape uncovers it.
            public var width, height: Double
            /// How much is drawn of the chat (not while it's small for a to-do being added), and of the small card's words.
            public var parts: Parts
            public var small: Double
            public var faces: [Face]
            /// The handle under the box: how far down the screen its middle is; nil: there's none.
            public var handle: Double?
        }

        /// `faces`: how many the button has. `writer`: which of them wrote the new message; `extra`: someone else did, whose face comes last.
        public func frame(_ room: Room, faces: Int, writer: Int? = nil, extra: Bool = false) -> Frame {
            let rest = rest(room), up = card(room, keyboard: room.keyboardFull, pulled: tall.value)
            let k = room.keyboardFull > 0 ? min(1, room.keyboard / room.keyboardFull) : 0
            let full = rest.height + (up.height - rest.height) * k
            var end = rest
            end.height = full + (compactHeight - full) * compact.value
            let said = wide ? Box(x: room.button.maxX - (room.said ?? room.button.width), y: room.button.y, width: room.said ?? room.button.width, height: pad.preview, top: pad.preview / 2, bottom: pad.preview / 2)
                : phonePreview(width: room.width, top: room.top)
            let o = open.value, v = preview.value
            var parts = FloatingChat.parts(open: o, preview: v, previewFloats: !wide)
            parts.chat *= 1 - step(0, 0.5, compact.value)
            parts.controls *= 1 - step(0, 0.5, compact.value)
            var all = (0..<faces).map { face($0, writes: $0 == writer, open: o, preview: v, sizes) }
            if extra { all.append(face(0, writes: true, extra: true, open: o, preview: v, sizes)) }
            let handled = wide ? !bare && room.keyboard < 200
                : phoneHandle(height: room.height, top: room.top, content: content.value, tall: target.tall || held?.span != nil, bare: bare, keyboard: room.keyboard > 0, compact: target.compact || compact.value > 0)
            let bottom = (rest.y + full) * o + room.button.maxY * (1 - o)
            return Frame(box: shape(button: room.button, preview: said, card: end, open: o, preview: v), width: rest.width, height: full, parts: parts,
                         small: step(0.4, 1, compact.value) * o, faces: all, handle: target.open && handled ? bottom - sizes.inside / 2 : nil)
        }
    }
}
