import AppKit

/// A view whose dump description says all it draws: the dump doesn't walk inside it.
protocol DumpLeaf: DumpDescribed {}

#if DEBUG
/// A canonical text description of everything visible in the app's windows,
/// for proving the UI is a function of state: bin/mac-check compares the dump
/// after a session of live changes with the dump of a fresh launch on the same
/// data. Any difference is something on screen that the state doesn't explain.
///
/// It walks views generically (no per-feature code), so new screens are
/// covered automatically. Siblings are ordered by on-screen position (table
/// cells are reused in any order). Relative times are normalized, since the
/// two runs happen at different moments.
enum ViewDump {
    static func isPopover(_ window: NSWindow) -> Bool { String(describing: type(of: window)).contains("Popover") }

    static func dump() -> String {
        var lines: [String] = []
        let windows = NSApp.windows
            .filter { $0.isVisible && (!($0 is NSPanel && $0.title.isEmpty) || Self.isPopover($0)) }
            .sorted { $0.title < $1.title }
        for window in windows {
            // Popovers (sharing, the due date) are drawn too, named by what they show.
            let name = Self.isPopover(window) ? "popover" : "window"
            lines.append("\(name) \(quote(window.title))" + (window.subtitle.isEmpty ? "" : " subtitle \(quote(window.subtitle))"))
            if let content = window.contentView?.superview ?? window.contentView {
                walk(content, depth: 1, into: &lines)
            }
        }
        return lines.map(normalize).joined(separator: "\n") + "\n"
    }

    private static func walk(_ view: NSView, depth: Int, into lines: inout [String]) {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01, view.window != nil else { return }
        if let visible = visibleRect(of: view), visible.isEmpty { return }
        // (A description of several lines, like the sharing sheet's, is indented as one.)
        if let line = describe(view) { lines += line.split(separator: "\n", omittingEmptySubsequences: false).map { String(repeating: "  ", count: depth) + $0 } }
        // Views that describe everything inside them (SwiftUI's views aren't NSViews to walk).
        if view is DumpLeaf { return }
        if let themed = view as? ThemeDrawn { lines.append(String(repeating: "  ", count: depth) + "drawn in \(quote(themed.drawnTheme ?? "nothing"))") }
        // Controls draw their own contents; don't descend into their internals.
        if view is NSButton || view is NSTextField || view is NSPopUpButton || view is NSSegmentedControl
            || view is NSDatePicker || view is NSImageView || view is NSTextView || view is NSProgressIndicator { return }
        for child in ordered(view.subviews) { walk(child, depth: depth + 1, into: &lines) }
    }

    /// The part of the view inside its enclosing clip view (rows scrolled away aren't on screen).
    private static func visibleRect(of view: NSView) -> NSRect? {
        guard let clip = view.enclosingScrollView?.contentView, clip !== view, view.isDescendant(of: clip) else { return nil }
        return view.convert(view.bounds, to: clip).intersection(clip.bounds)
    }

    private static func ordered(_ views: [NSView]) -> [NSView] {
        views.sorted { a, b in
            let fa = a.convert(a.bounds, to: nil), fb = b.convert(b.bounds, to: nil)
            // Window coordinates: larger y is higher on screen.
            if abs(fa.maxY - fb.maxY) > 2 { return fa.maxY > fb.maxY }
            return fa.minX < fb.minX
        }
    }

    private static func describe(_ view: NSView) -> String? {
        // Views that say what they draw (the detail page's text and blocks).
        if let described = view as? DumpDescribed { return described.dumpDescription }
        switch view {
        case let b as NSPopUpButton:
            return "popup \(quote(b.titleOfSelectedItem ?? ""))\(b.isEnabled ? "" : " disabled")"
        case let b as NSButton:
            var parts = ["button"]
            // Every button's state: checkboxes and toggles show it; push buttons are always off.
            parts.append(b.state == .on ? "[x]" : (b.state == .mixed ? "[-]" : "[ ]"))
            if !b.title.isEmpty { parts.append(quote(b.title)) }
            if let image = b.image?.accessibilityDescription, !image.isEmpty { parts.append("image=\(quote(image))") }
            if let tip = b.toolTip, !tip.isEmpty { parts.append("tip=\(quote(tip))") }
            // Back and forward follow where you've been this session, which a
            // fresh launch never has: whether they're on isn't part of the screen.
            if !b.isEnabled, b.identifier != MainWindowController.historyButton { parts.append("disabled") }
            return parts.joined(separator: " ")
        case let s as NSSegmentedControl:
            return "segments selected=\(s.selectedSegment)"
        case let f as NSTextField:
            let text = f.attributedStringValue
            guard text.length > 0 || f.isEditable else { return nil }
            var parts = [f.isEditable ? "field" : "text", quote(text.string)]
            if f.isEditable, text.length == 0, let placeholder = f.placeholderString { parts.append("placeholder=\(quote(placeholder))") }
            if text.length > 0, text.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil { parts.append("struck") }
            return parts.joined(separator: " ")
        case let t as NSTextView:
            return "textview \(quote(t.string))"
        case let i as NSImageView:
            guard let d = i.image?.accessibilityDescription, !d.isEmpty else { return nil }
            return "image \(quote(d))"
        case let d as NSDatePicker:
            return "date \(quote(d.dateValue.formatted(date: .abbreviated, time: .shortened)))"
        default:
            // Custom views that describe themselves (avatars, badges).
            // Views that describe themselves: avatars, badges, the themed background.
            // The chat's button: who's here (their rings) and what's new are its value.
            if let chat = view as? FloatingChatView.Area, !chat.label.isEmpty { return "chat \(quote(chat.label))" + (chat.said.isEmpty ? "" : " says \(quote(chat.said))") }
            if let label = view.accessibilityLabel(), !label.isEmpty, view.subviews.isEmpty || view is ListBackgroundView { return "view \(quote(label))" }
            return nil
        }
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    /// Relative times differ between two runs a few seconds apart; they're
    /// checked separately (never in the future), not compared.
    static func normalize(_ line: String) -> String {
        let patterns = [
            #"\b(in )?\d+ (second|minute|hour|day|week|month|year)s?( ago)?\b"#,
            #"\bjust now\b"#, #"\byesterday\b"#, #"\btoday\b"#,
            #"\b\d{1,2}:\d{2}( ?[AP]M)?\b"#,
            // The activity popover's short times ("now", "2m", "9h"), a label of their own.
            #"(?<=")(now|\d+[mh])(?=")"#,
        ]
        var out = line
        for p in patterns {
            out = out.replacingOccurrences(of: p, with: "<time>", options: [.regularExpression, .caseInsensitive])
        }
        return out
    }
}
#endif
