import Foundation

/// What a page item's mark shows of its page (fixtures/page_preview.json; `Wx.PagePreview` on the web).
///
/// The mark is four lines in the checkbox's colour, in an 18 box: 2 high, 5 apart, the last 13 long.
/// Over them, the page's first four lines draw in the text colour, worked out on each device from
/// the page's `plain_text` (nothing extra is synced, and the server never reads it):
/// - writing: a bar per word, as long as the word (3 to 10), 2 apart, cut at the line's end;
/// - a heading (`# `, `## `): one bar as long as its text (at least 4);
/// - a link's address: one bar 9 long;
/// - a list item (`- `, `1. `) or subtask (`[ ] `): a dot (2 long), then its words from 4;
///   a done subtask (`[x] `) draws dim;
/// - a quote line (`> `): its words from 3;
/// - a divider (`---`): nothing.
/// The first line is left out when it's the title (as the row's second text does). A page with
/// fewer lines leaves the rest bare; an empty page, or none, is the four lines alone.
public enum PagePreview {
    /// One bar: from `x`, `width` long, in the 18 box's units.
    public struct Bar: Equatable, Sendable {
        public let x: Int
        public let width: Int
        public init(_ x: Int, _ width: Int) { self.x = x; self.width = width }
    }

    /// One of the four lines' bars; `dim` draws them in the done colour.
    public struct Line: Equatable, Sendable {
        public let bars: [Bar]
        public let dim: Bool
        public init(_ bars: [Bar], dim: Bool = false) { self.bars = bars; self.dim = dim }
    }

    /// The box's side and the four lines' lengths, in its units.
    public static let side = 18
    public static let widths = [18, 18, 18, 13]
    /// From the box's top to each line's.
    public static let gap = 5

    /// The bars for each of the four lines (always four; a bare line has none).
    public static func lines(_ plainText: String?, title: String) -> [Line] {
        var texts = (plainText ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if texts.first == title.trimmingCharacters(in: .whitespaces) { texts.removeFirst() }
        return widths.enumerated().map { i, width in i < texts.count ? line(texts[i], width: width) : Line([]) }
    }

    /// The bars for a page item, from its page as stored.
    public static func lines(_ task: TaskRecord, store: Store) -> [Line] {
        lines((try? store.page(forTask: task.id))??.plainText, title: task.title)
    }

    static func line(_ text: String, width: Int) -> Line {
        func solid(_ length: Int) -> Line { Line([Bar(0, min(width, length))]) }
        if let rest = drop(text, ["# ", "## "]) { return solid(max(4, rest.count)) }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return solid(9) }
        if text == "---" { return Line([]) }
        if let rest = drop(text, ["[ ] "]) { return Line([Bar(0, 2)] + words(rest, from: 4, width: width)) }
        if let rest = drop(text, ["[x] "]) { return Line([Bar(0, 2)] + words(rest, from: 4, width: width), dim: true) }
        if let rest = drop(text, ["- "]) ?? numbered(text) { return Line([Bar(0, 2)] + words(rest, from: 4, width: width)) }
        if let rest = drop(text, ["> "]) { return Line(words(rest, from: 3, width: width)) }
        return Line(words(text, from: 0, width: width))
    }

    static func words(_ text: String, from start: Int, width: Int) -> [Bar] {
        var bars: [Bar] = [], x = start
        for word in text.split(whereSeparator: \.isWhitespace) {
            var length = min(10, max(3, word.count))
            if x + length > width { length = width - x }
            if length < 3 { break }
            bars.append(Bar(x, length))
            x += length + 2
        }
        return bars
    }

    private static func drop(_ text: String, _ prefixes: [String]) -> String? {
        prefixes.first { text.hasPrefix($0) }.map { String(text.dropFirst($0.count)) }
    }

    private static func numbered(_ text: String) -> String? {
        guard let match = text.firstMatch(of: #/^[0-9]+\. /#) else { return nil }
        return String(text[match.range.upperBound...])
    }
}
