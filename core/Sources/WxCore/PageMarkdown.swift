import Foundation

extension PageText {
    /// The page as Markdown (Copy Page as Markdown; fixtures/pages.json, `markdown`): what's
    /// drawn, in order, written so that `written(_:)` turns it back into the same page. A text
    /// block's lines with its style ("# ", "## ", "- ", "1. ", "> ") and marks (**bold**,
    /// _italic_ or *italic* inside a word, `code`; underline has no Markdown and is left out),
    /// "[ ] title" or "[x] title" for a subtask, a link's address alone on its line, "---" for a
    /// divider. Files aren't writing and are left out. A blank line between blocks; subtasks
    /// and links side by side are one line each.
    public static func markdown(_ blocks: [PageBlock], _ children: PageChildren) -> String {
        var out = ""
        var lastWasRow = false
        for drawn in draw(blocks, children) {
            let (piece, row): (String?, Bool) = switch drawn {
            case .text(let b): (b.isBlank ? nil : styled(markdownLines(b.text ?? "", b.allMarks), b.style), false)
            case .divider: ("---", false)
            case .child(.file, _): (nil, false)
            case .child(let child, _): (child.plainText, true)
            case .end: (nil, false)
            }
            guard let piece else { continue }
            if !out.isEmpty { out += row && lastWasRow ? "\n" : "\n\n" }
            out += piece
            lastWasRow = row
        }
        return out
    }

    /// A text block's writing with its marks as Markdown, line by line (`inline` reads a line at a time).
    static func markdownLines(_ text: String, _ marks: [PageMark]) -> String {
        var start = 0
        return text.components(separatedBy: "\n").map { line in
            let count = line.unicodeScalars.count
            let words = start + tabs(line)  // (an item's level isn't marked)
            let mine = marks.compactMap { m -> PageMark? in
                let s = max(m.start, words), e = min(m.end, start + count)
                return e > s ? PageMark(m.name, s - start, e - start) : nil
            }
            start += count + 1
            return markdownLine(Array(line.unicodeScalars), mine)
        }.joined(separator: "\n")
    }

    static func markdownLine(_ src: [Unicode.Scalar], _ marks: [PageMark]) -> String {
        func space(_ i: Int) -> Bool { CharacterSet.whitespaces.contains(src[i]) }
        func word(_ i: Int) -> Bool { i >= 0 && i < src.count && CharacterSet.alphanumerics.contains(src[i]) }
        // Bold and italic never start or end on a space (Markdown wouldn't read them back).
        var ranges: [(PageMark.Name, Int, Int)] = []
        for m in marks where m.name != .underline {
            var s = m.start, e = m.end
            if m.name != .code {
                while s < e, space(s) { s += 1 }
                while e > s, space(e - 1) { e -= 1 }
            }
            if e > s { ranges.append((m.name, s, e)) }
        }
        // Italic as `_` at word edges (so it never runs into a bold's `**`), `*` inside a word.
        func italicMarker(_ s: Int, _ e: Int) -> String { word(s - 1) || word(e) ? "*" : "_" }
        let cuts = Set([0, src.count] + ranges.flatMap { [$0.1, $0.2] }).sorted()
        var out = ""
        var open: [(PageMark.Name, String)] = []  // bold and italic, outermost first
        var held = ""  // a segment's trailing spaces, written after any markers that close there
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let on = ranges.filter { $0.1 <= a && $0.2 >= b }
            let emphasis = [PageMark.Name.bold, .italic].filter { n in on.contains { $0.0 == n } }
            if let k = open.firstIndex(where: { !emphasis.contains($0.0) }) {
                for (_, marker) in open[k...].reversed() { out += marker }
                open.removeSubrange(k...)
            }
            var text = src[a..<b]
            let code = on.contains { $0.0 == .code }
            var lead = ""
            if !code { while let c = text.first, CharacterSet.whitespaces.contains(c) { lead.unicodeScalars.append(c); text = text.dropFirst() } }
            out += held + lead
            held = ""
            for n in emphasis where !open.contains(where: { $0.0 == n }) {
                let r = on.first { $0.0 == n }!
                let marker = n == .bold ? "**" : italicMarker(r.1, r.2)
                out += marker
                open.append((n, marker))
            }
            if code {
                var ticks = 1
                while String(String.UnicodeScalarView(text)).contains(String(repeating: "`", count: ticks)) { ticks += 1 }
                let fence = String(repeating: "`", count: ticks)
                out += fence + String(String.UnicodeScalarView(text)) + fence
            } else {
                var trail = ""
                while let c = text.last, CharacterSet.whitespaces.contains(c) { trail.unicodeScalars.insert(c, at: trail.unicodeScalars.startIndex); text = text.dropLast() }
                for c in text {
                    if "*_`".unicodeScalars.contains(c) { out += "\\" }
                    out.unicodeScalars.append(c)
                }
                held = trail
            }
        }
        for (_, marker) in open.reversed() { out += marker }
        return out + held
    }
}
