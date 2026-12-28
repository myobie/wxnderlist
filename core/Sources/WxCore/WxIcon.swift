/// Our own icons: SVGs drawn 20 by 20, and some again at 16 (a name ending in ".16") for beside counts, dates and letters (apple/Icons.xcassets in both apps, server/assets/icons on the web).
/// The apps' values still name SF Symbols; this says which drawing stands for each, and where there is none
/// the apps keep Apple's symbol.
public enum WxIcon {
    /// Every drawing, by its name in the asset catalog.
    public static let drawn: Set<String> = [
        "agent", "agents", "agents.outline", "agents.outline.16", "arrow.clockwise", "arrow.clockwise.16", "arrow.down", "arrow.left", "arrow.right",
        "arrow.right.to.line", "arrow.trianglehead.2.clockwise", "arrow.up", "arrow.up.arrow.down", "arrow.up.circle.fill", "arrow.up.left",
        "arrow.up.right", "arrow.up.right.square", "arrow.uturn.backward", "at", "bell", "bell.16", "bell.badge.fill", "bell.fill", "bell.ringing",
        "bold", "bubble.left", "bubble.left.16", "bubble.left.fill", "bubble.left.fill.16", "calendar", "calendar.16",
        "calendar.fill", "calendar.fill.16", "calendar.planned",
        "calendar.today", "calendar.tomorrow", "camera", "character.cursor.ibeam", "checklist", "checklist.16", "checkmark", "chevron.backward", "chevron.down", "chevron.down.16",
        "chevron.left", "chevron.left.16", "chevron.right", "chevron.right.16", "chevron.right.bold.16", "chevron.up", "chevron.up.16", "circle.lefthalf.filled", "clock",
        "clock.arrow.circlepath", "cloud.slash", "command", "command.16", "control", "control.16", "cube", "decrease.indent", "delete.left", "delete.left.16", "doc", "doc.fill", "doc.on.doc", "doc.plaintext",
        "doc.text.fill", "ellipsis", "ellipsis.circle", "envelope", "envelope.badge", "eye", "folder", "gearshape", "globe", "hand.raised", "heart",
        "hero-arrow-path", "hero-computer-desktop-micro", "hero-exclamation-circle", "hero-information-circle", "hero-moon-micro", "hero-sun-micro",
        "hero-x-mark", "increase.indent", "infinity", "ipad", "iphone", "italic", "key", "link", "link.16", "link.break", "list.bullet", "list.number",
        "magnifyingglass", "mic", "minus", "music.note", "my.day", "note.text", "option", "option.16", "paperclip", "pencil", "person", "person.16", "person.2.16",
        "person.crop.circle", "person.crop.circle.16", "photo", "play.fill", "plus", "questionmark", "rectangle.grid.1x2", "rectangle.portrait.and.arrow.right", "return", "return.16",
        "ribbon", "safari", "shift", "shift.16", "sidebar.left", "slider.horizontal.2", "slider.horizontal.2.16", "someday", "sparkle", "sparkles", "speaker.wave.2", "square", "square.and.arrow.up",
        "square.and.pencil", "star", "star.fill", "terminal", "text.insert", "text.quote", "textformat.size",
        "textformat.size.larger", "themes", "tomorrow", "trash", "tray", "underline", "waveform", "xmark", "xmark.square", "xmark.square.16"
    ]

    /// Symbols with no drawing of the same name, and the drawing used for them instead.
    public static let alias: [String: String] = [
        "arrow.down.circle": "arrow.down",
        "arrow.triangle.2.circlepath": "arrow.trianglehead.2.clockwise",
        "calendar.badge.clock": "calendar.planned",
        "calendar.badge.minus": "calendar",
        "calendar.badge.plus": "calendar",
        "calendar.day.timeline.right": "calendar.tomorrow",
        "camera.fill": "camera",
        "checkmark.circle": "checkmark",
        "checkmark.circle.fill": "checkmark",
        "checkmark.square": "xmark.square",
        "chevron.up.chevron.down": "chevron.down",
        "circle": "square",
        "doc.on.clipboard": "doc.on.doc",
        "doc.text": "doc.plaintext",
        "doc.viewfinder": "camera",
        "exclamationmark.arrow.triangle.2.circlepath": "hero-exclamation-circle",
        "exclamationmark.bubble": "hero-exclamation-circle",
        "exclamationmark.icloud": "hero-exclamation-circle",
        "folder.badge.person.crop": "folder",
        "hexagon": "agents.outline",
        "icloud.slash": "cloud.slash",
        "keyboard": "command",
        "laptopcomputer": "hero-computer-desktop-micro",
        "link.badge.plus": "link",
        "macwindow.badge.plus": "arrow.up.right.square",
        "moon": "hero-moon-micro",
        "paintpalette": "themes",
        "paragraphsign": "textformat.size",
        "person.badge.plus": "person.crop.circle",
        "person.crop.circle.fill": "person.crop.circle",
        "photo.on.rectangle": "photo",
        "play.circle": "play.fill",
        "play.rectangle": "play.fill",
        "plus.circle": "plus",
        "plus.circle.fill": "plus",
        "plus.square.on.square": "doc.on.doc",
        "rectangle.3.group": "rectangle.grid.1x2",
        "repeat": "arrow.trianglehead.2.clockwise",
        "server.rack": "globe",
        "slider.horizontal.3": "gearshape",
        "square.and.arrow.down": "arrow.down",
        "star.slash": "star.fill",
        "sun.max": "hero-sun-micro",
        "swatchpalette": "themes",
        "text.alignleft": "text.insert",
        "textformat": "textformat.size",
        "tray.2": "tray",
        "tray.full": "infinity",
        "xmark.circle": "xmark",
    ]

    /// The smart lists' symbols (`SmartList.symbol`) where a smart list is shown: Today is its own calendar.
    public static let smartList: [String: String] = [
        "calendar": "calendar.today",
        "calendar.day.timeline.right": "calendar.tomorrow",
        "hexagon": "agents.outline",
        "tray.full": "infinity",
        "checkmark.circle": "xmark.square",
    ]

    /// Drawings for 16 that aren't the same shape as at 20: a repeating to-do is one arrow round.
    static let small: [String: String] = ["repeat": "arrow.clockwise.16"]

    /// The drawing for a symbol shown `side` points square, as its asset name ("Icons/…"), or nil to keep Apple's
    /// symbol. At 16 it's the one drawn at 16, where there is one.
    public static func asset(_ symbol: String, side: Double = 20) -> String? {
        guard let name = drawn.contains(symbol) ? symbol : alias[symbol] else { return nil }
        guard side <= 16 else { return "Icons/" + name }
        return "Icons/" + (small[symbol] ?? (drawn.contains(name + ".16") ? name + ".16" : name))
    }

    /// The keys and marks with a drawing, by the character a shortcut or a hint names them with ("⌘↩", "›").
    public static let key: [Character: String] = [
        "⌘": "command", "⇧": "shift", "⌥": "option", "⌃": "control", "↩": "return", "⌫": "delete.left",
        "↑": "arrow.up", "↓": "arrow.down", "›": "chevron.right", "✓": "checkmark", "↻": "arrow.clockwise",
    ]

    /// The drawing for a smart list's symbol.
    public static func smartListAsset(_ symbol: String) -> String? {
        smartList[symbol].map { "Icons/" + $0 } ?? asset(symbol)
    }
}
