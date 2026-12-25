import Foundation

/// The page's "/" menu: what it offers, and (for a page kept as lines, as Android's is) which line is
/// a "/" command and what choosing makes of it.
public enum PageSlashItem: CaseIterable, Hashable, Sendable {
    case subtask, link, photo, file, heading, subheading, bullet, number, quote, divider

    public var title: String {
        switch self {
        case .subtask: String(localized: "Subtask")
        case .link: String(localized: "Link")
        case .photo: String(localized: "Photo")
        case .file: String(localized: "File")
        case .heading: String(localized: "Heading")
        case .subheading: String(localized: "Subheading")
        case .bullet: String(localized: "Bulleted List")
        case .number: String(localized: "Numbered List")
        case .quote: String(localized: "Quote")
        case .divider: String(localized: "Divider")
        }
    }

    public var symbol: String {
        switch self {
        case .subtask: "checklist"
        case .link: "link"
        case .photo: "photo"
        case .file: "doc"
        case .heading: "textformat.size.larger"
        case .subheading: "textformat.size"
        case .bullet: "list.bullet"
        case .number: "list.number"
        case .quote: "text.quote"
        case .divider: "minus"
        }
    }

    public var style: PageBlock.Style? {
        switch self {
        case .heading: .heading
        case .subheading: .subheading
        case .bullet: .bullet
        case .number: .number
        case .quote: .quote
        default: nil
        }
    }

    /// What typing makes the same line (PageKeys' shortcuts); nil for Link, Photo and File, which open a picker.
    public var shortcut: String? {
        switch self {
        case .subtask: "[ ] "
        case .heading: "# "
        case .subheading: "## "
        case .bullet: "- "
        case .number: "1. "
        case .quote: "> "
        case .divider: "---"
        case .link, .photo, .file: nil
        }
    }

    /// The choices whose title has what was typed after the "/".
    public static func matching(_ query: String) -> [PageSlashItem] {
        let q = query.lowercased()
        return allCases.filter { q.isEmpty || $0.title.lowercased().contains(q) }
    }
}

public enum PageSlashLines {
    /// The "/" command the caret ends: a line of writing that is "/" and letters, numbers or spaces,
    /// with the caret at its end. Its line and what follows the "/".
    public static func find(in lines: [PageKeys.Line], caret: PageKeys.Caret) -> (line: Int, query: String)? {
        guard lines.indices.contains(caret.line) else { return nil }
        let line = lines[caret.line]
        guard line.isWriting, line.text.hasPrefix("/"), caret.offset == line.length else { return nil }
        let query = String(line.text.dropFirst())
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }) else { return nil }
        return (caret.line, query)
    }

    /// Choosing `item` for the "/" command on `line`: the "/…" goes, and the line becomes what was
    /// chosen, as typing its shortcut there would make it. Link, Photo and File only take the "/…"
    /// away (the page opens their picker). `newID` makes the ids of blocks and rows a choice makes.
    public static func choose(_ item: PageSlashItem, line: Int, in lines: [PageKeys.Line],
                              newID: () -> String = { UUIDv7.generate() }) -> PageKeys.State {
        guard lines.indices.contains(line) else { return PageKeys.State(lines: lines, caret: PageKeys.Caret(line: 0, offset: 0)) }
        let start = PageFlat.index(of: PageKeys.Caret(line: line, offset: 0), in: lines)
        var state = PageKeys.State(lines: lines, caret: PageKeys.Caret(line: line, offset: lines[line].length))
        state = PageFlat.replace(NSRange(location: start, length: lines[line].length), with: "", in: state, newID: newID).state
        for character in item.shortcut ?? "" {
            let at = PageFlat.index(of: state.caret, in: state.lines)
            state = PageFlat.replace(NSRange(location: at, length: 0), with: String(character), in: state, newID: newID).state
        }
        return state
    }
}
