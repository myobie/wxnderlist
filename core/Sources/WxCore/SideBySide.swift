import Foundation

/// An iPhone that folds, open and wider than it's tall: the lists (or a list) in the left half and
/// what's opened beside it (a to-do, or the list's chat) in the right one, the same width, so they
/// meet at the fold. Everywhere else the iPhone shows one screen at a time. Both are drawn from the one path, so folding the phone
/// with a to-do open shows that to-do, with Back to its list.
public enum SideBySide {
    /// Halves narrower than this would be less than an iPhone's width.
    public static let narrowest = 375.0

    /// `tall`: there's room for more than a phone on its side has (a regular height).
    public static func shows(width: Double, tall: Bool) -> Bool { tall && width >= narrowest * 2 }

    /// How wide each half is inside a window's safe area, so both reach its middle.
    public static func halves(width: Double, leading: Double, trailing: Double) -> (left: Double, right: Double) {
        let half = (leading + width + trailing) / 2
        return (max(0, half - leading), max(0, half - trailing))
    }

    /// The path's two parts: what's on the left, and on the right what's opened beside a list
    /// (`isBeside`: a to-do or the list's chat), then the to-dos opened from it.
    public static func split<Screen>(_ path: [Screen], isBeside: (Screen) -> Bool) -> (left: [Screen], right: [Screen]) {
        let at = path.firstIndex(where: isBeside) ?? path.count
        return (Array(path[..<at]), Array(path[at...]))
    }

    /// The path after the left half went somewhere: what's beside a list stays only while the list does.
    public static func leftWent<Screen: Equatable>(to left: [Screen], from path: [Screen], isBeside: (Screen) -> Bool) -> [Screen] {
        left == split(path, isBeside: isBeside).left ? path : left
    }

    /// The path after the right half went deeper, or back (`deeper`: what's over its first one).
    public static func rightWent<Screen>(to deeper: [Screen], from path: [Screen], isBeside: (Screen) -> Bool) -> [Screen] {
        let parts = split(path, isBeside: isBeside)
        return parts.left + parts.right.prefix(1) + deeper
    }
}

/// The iPad's three panes, shaped as the Mac's: the lists narrow on the left, the open to-do narrow on
/// the right (gone when none is open), and the list with all the room between them.
public enum PadPanes {
    public static let lists = (least: 260.0, usual: 300.0, most: 360.0)

    /// The lists' rows, as the Mac's: the open one's tint 10 in from the pane's edges, the icon (20) and
    /// the count 12 inside that, the words 10 after the icon.
    public static let rowTint = 10.0
    public static let rowInset = 22.0
    public static let rowIcon = 20.0
    public static let rowIconGap = 10.0
    /// Your picture beside your name, its middle on the icons' and the name where the rows' words start.
    public static let avatar = 24.0
    public static let avatarInset = rowInset + (rowIcon - avatar) / 2
    public static let avatarGap = rowInset + rowIcon + rowIconGap - avatarInset - avatar

    /// The open to-do's width in a window this wide.
    public static func todo(window: Double) -> Double { min(max((window * 0.28).rounded(), 352), 440) }

    /// The card's width while you write in it, in the middle of the window: as wide as fits there clear of the
    /// lists beside it (`lists` wide; 0 when they aren't), and never narrower than it was. Where it about fills
    /// the window (an iPad mini held upright), there's as much ground at its sides as above it (`above`).
    public static func writing(window: Double, lists: Double, above: Double) -> Double {
        let most = 680.0, even = window - 2 * above
        let wide = lists == 0 && even < most + 24 ? even : min(window - 2 * (lists + cardMargin.side), most)
        return max(todo(window: window), wide)
    }

    /// The least a list is left with beside the lists and the open to-do.
    public static let list = 320.0

    /// The least room for the list and an open to-do together: with less, the lists go over them. The same with
    /// no to-do open, so opening one never moves the lists.
    public static func rest(window: Double) -> Double { list + todo(window: window) }

    /// Whether the lists go over the rest instead of beside it.
    public static func listsGoOver(window: Double) -> Bool { window - lists.usual < rest(window: window) }

    /// The open to-do is a card, as on the Mac: this much ground to its right and below it (none to its
    /// left: it follows the list), and a little under the status bar.
    public static let cardMargin = (top: 4.0, side: 12.0)
    /// Letting go of the card after swiping it `dragged` to the right at `speed` (points a second) closes it:
    /// it's a third of its `width` away, or would soon be; not when it's on its way back.
    public static func swipeCloses(dragged: Double, speed: Double, width: Double) -> Bool {
        dragged > 0 && speed > -100 && dragged + speed * 0.2 > width / 3
    }
    /// The card's top corners.
    public static let cardTopRadius = 24.0
    /// From the card's sides and bottom to the comment field and ⋯: the same all round, so they nest in its round corners.
    public static let cardNavigation = 12.0
    /// The card's comment field, + and ⋯: the size of the system's own buttons, less than an iPhone's.
    public static let cardControl = 44.0
    /// The newest comment's bubble over them.
    public static let cardBubble = 48.0
    /// Its author's picture and its count are both this size, with the same room on every side.
    public static let cardBubbleEnd = 36.0
    public static let cardBubbleInset = (cardBubble - cardBubbleEnd) / 2
    /// Under the newest comment, so that at the thread's end it's this much above the comment field.
    public static let cardThreadEnd = cardNavigation * 3 + cardControl
    /// The card's bottom corners follow the screen's, and are never less round than this: around the comment
    /// field's own round ends with the same gap everywhere.
    public static let cardBottomRadius = cardNavigation + cardControl / 2

    /// How far under the status bar the panes' first line has its middle: the lists' buttons, the list's
    /// name and the open to-do's title (its first line) are level.
    public static let titleCentre = cardMargin.top + PhoneDetail.sheetBelowStatusBar + PhoneDetail.topSpacer
        + PhoneDetail.titlePadding + PhoneDetail.titleLine / 2
    /// A list's name is drawn this much higher: with its capitals in the middle, its small letters and emoji look low.
    public static let titleLift = 1.0
    /// The buttons' height, and a list's name row's.
    public static let titleRow = 48.0
    public static let titleTop = titleCentre - titleRow / 2

    /// A window's own buttons (close, resize) at the top left, as the first line under the window's top meets them.
    public struct WindowButtons: Equatable, Sendable {
        /// How far they reach into the line from its left, and down from its top. 0: there are none.
        public var width = 0.0, height = 0.0
        /// Their middle, from the line's top: what's beside them is level with them. (Their room is 63 high.)
        public var centre: Double { height - 31 }
        /// Where a list's name goes, in a row of its own under them.
        public var below: Double { max(0, height - 4) }

        /// Their room, from the window's safe area down. The corner's insets say the same, and more in a window
        /// at the screen's top: there they count the status bar twice.
        public static let room = 53.0
        /// How much of their room is empty, under them: an open to-do's star hangs from their bottom edge.
        public static let under = 20.0

        public init() {}
        /// From the line's corner insets. A corner with nothing in it
        /// still has insets, for its roundness: less than the buttons are wide.
        public init(width: Double, height: Double) {
            if width > 32, height > 0 { (self.width, self.height) = (width, min(height, Self.room - titleTop)) }
        }
    }
}

/// What an iPad opens on, as the Mac does: the list you last had open, or the Inbox (the first time, or
/// when that list is gone). An iPhone opens on the lists.
public enum LastPlace: Hashable, Sendable {
    case list(String)
    case smart(Store.SmartList)
    /// A saved search, by its id.
    case saved(String)

    /// How it's kept ("list:…", "smart:today", "saved:…").
    public var saved: String {
        switch self {
        case .list(let id): "list:" + id
        case .smart(let kind): "smart:" + kind.rawValue
        case .saved(let id): "saved:" + id
        }
    }

    public init?(saved: String) {
        if saved.hasPrefix("list:") { self = .list(String(saved.dropFirst(5))) }
        else if saved.hasPrefix("smart:"), let kind = Store.SmartList(rawValue: String(saved.dropFirst(6))) { self = .smart(kind) }
        else if saved.hasPrefix("saved:") { self = .saved(String(saved.dropFirst(6))) }
        else { return nil }
    }

    /// Nil while there's nothing to open yet (a first sign-in, before its lists are here).
    public static func opening(saved: String?, inbox: String?, exists: (String) -> Bool, searchExists: (String) -> Bool = { _ in false }) -> LastPlace? {
        switch saved.flatMap(LastPlace.init(saved:)) {
        case .smart(let kind)?: .smart(kind)
        case .list(let id)? where exists(id): .list(id)
        case .saved(let id)? where searchExists(id): .saved(id)
        default: inbox.map { .list($0) }
        }
    }
}
