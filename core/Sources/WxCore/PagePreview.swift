import Foundation

/// How much is on a page, as its item's mark shows it (fixtures/page_preview.json; `Wx.PagePreview` on the web).
///
/// The mark is four lines in the checkbox's colour, in an 18 box: 2 high, 5 apart, the last 13 long.
/// Over them, in the tertiary text colour (fg.tertiary): the first line, the title, always whole; then the next three fill
/// from the left, one after another, with the page's length in characters: the second is full at
/// 50, the third at 200, the fourth at 600. Longer pages look the same. The length is worked out on
/// each device from the page's `plain_text` (its lines, trimmed, without newlines, and without a
/// first line that's the title), so nothing extra is synced and the server never reads it.
public enum PagePreview {
    /// One bar: from `x`, `width` long, in the 18 box's units.
    public struct Bar: Equatable, Sendable {
        public let x: Int
        public let width: Int
        public init(_ x: Int, _ width: Int) { self.x = x; self.width = width }
    }

    /// The box's side and the four lines' lengths, in its units.
    public static let side = 18
    public static let widths = [18, 18, 18, 13]
    /// From the box's top to each line's.
    public static let gap = 5
    /// The page's length at which the second, third and fourth lines are full.
    public static let full = [50, 200, 600]

    /// Each of the four lines' bar, or nil where it's bare.
    public static func lines(_ plainText: String?, title: String) -> [Bar?] {
        let count = length(plainText, title: title)
        var start = 0
        let filled = zip(widths.dropFirst(), full).map { width, end -> Bar? in
            defer { start = end }
            let part = width * min(max(count - start, 0), end - start) / (end - start)
            return part > 0 ? Bar(0, max(2, part)) : nil
        }
        return [Bar(0, widths[0])] + filled
    }

    /// The bars for a page item, from its page as stored.
    public static func lines(_ task: TaskRecord, store: Store) -> [Bar?] {
        lines((try? store.pageText(forTask: task.id)) ?? nil, title: task.title)
    }

    /// The page's length: the characters of its lines, trimmed, without a first line that's the title.
    public static func length(_ plainText: String?, title: String) -> Int {
        var texts = (plainText ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if texts.first == title.trimmingCharacters(in: .whitespaces) { texts.removeFirst() }
        return texts.reduce(0) { $0 + $1.count }
    }
}
