import Foundation

/// The page's text as Android's field holds it: `PageFlat`'s run without the tabs that say how
/// deep an item is (those go beside it, `levels`). A keyboard keeps its own connection to a text
/// field, and Android makes a new one each time an app puts other text in the field than was
/// typed: a letter typed until the new one is there is lost. Without the tabs, Return in an item
/// under another leaves the field's text as typed.
public enum PageField {
    /// The lines as the field has them.
    static func shown(_ lines: [PageKeys.Line]) -> [PageKeys.Line] {
        lines.map { tabs($0) == 0 ? $0 : PageKeys.flattened($0) }
    }

    private static func tabs(_ line: PageKeys.Line) -> Int { line.isWriting ? PageText.level(line.text, line.style) : 0 }

    public static func string(_ lines: [PageKeys.Line]) -> String { PageFlat.string(shown(lines)) }

    /// How deep each line is, a digit each.
    public static func levels(_ lines: [PageKeys.Line]) -> String {
        lines.map { String(min(9, tabs($0))) }.joined()
    }

    public static func looks(_ lines: [PageKeys.Line]) -> String { PageFlat.looks(shown(lines)) }

    /// A place in the field as one in `PageFlat`'s run (an item's start is its words').
    public static func flat(_ at: Int, in lines: [PageKeys.Line]) -> Int {
        var caret = PageFlat.caret(at: at, in: shown(lines))
        guard lines.indices.contains(caret.line) else { return 0 }
        caret.offset += tabs(lines[caret.line])
        return PageFlat.index(of: caret, in: lines)
    }

    /// A place in `PageFlat`'s run as one in the field.
    public static func place(_ flat: Int, in lines: [PageKeys.Line]) -> Int {
        var caret = PageFlat.caret(at: flat, in: lines)
        guard lines.indices.contains(caret.line) else { return 0 }
        caret.offset = max(0, caret.offset - tabs(lines[caret.line]))
        return PageFlat.index(of: caret, in: shown(lines))
    }

    /// The field's change (`start..<end` of its text became `put`; `back`: it was Backspace), by the page's rules.
    public static func edit(_ start: Int, _ end: Int, _ put: String, back: Bool, in lines: [PageKeys.Line],
                            newID: () -> String = { UUIDv7.generate() }) -> PageFlat.Edit {
        let from = flat(start, in: lines), to = max(from, flat(end, in: lines))
        let state = PageKeys.State(lines: lines, caret: PageFlat.caret(at: from, in: lines))
        return back ? PageFlat.backspace(NSRange(location: to, length: 0), in: state, newID: newID)
            : PageFlat.replace(NSRange(location: from, length: to - from), with: put, in: state, newID: newID)
    }

    /// The field already shows `after` with its caret in place, from its own change to `before`:
    /// it keeps its text (and so its keyboard's connection), whatever else the change made.
    public static func keeps(_ start: Int, _ end: Int, _ put: String, from before: [PageKeys.Line],
                             to after: [PageKeys.Line], caret: PageKeys.Caret) -> Bool {
        let old = string(before) as NSString
        guard start >= 0, start <= end, end <= old.length else { return false }
        return string(after) == old.replacingCharacters(in: NSRange(location: start, length: end - start), with: put)
            && place(PageFlat.index(of: caret, in: after), in: after) == start + (put as NSString).length
    }
}
