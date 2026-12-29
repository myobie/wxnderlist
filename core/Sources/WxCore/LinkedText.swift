import Foundation

/// What's being written in a message or a comment, with to-dos in it by their titles: the box shows
/// "Bring the Buy firewood list", and what's sent has the title as a link, `[Buy firewood](wx://task/<id>)`
/// (CommentText reads it). Each link keeps its place as the text around it changes; a change
/// inside a title makes it plain text. Counted in characters. fixtures/linked_text.json.
public struct LinkedText: Equatable, Sendable {
    public struct Link: Equatable, Sendable {
        public var start: Int, count: Int
        public let taskID: String
        public var end: Int { start + count }
    }

    public private(set) var text: String
    public private(set) var links: [Link] = []

    public init() { text = "" }

    /// From what was sent (or kept as a draft): the links to to-dos as their titles, the rest as it's written.
    public init(markdown: String) {
        let c = Array(markdown)
        var out: [Character] = [], i = 0
        while i < c.count {
            if let end = Self.code(c, i) { out += c[i..<end]; i = end; continue }
            if c[i] == "[", let (url, close, next) = CommentText.labelled(c, i), let id = Self.taskID(url) {
                links.append(Link(start: out.count, count: close - i - 1, taskID: id))
                out += c[(i + 1)..<close]
                i = next
                continue
            }
            out.append(c[i])
            i += 1
        }
        text = String(out)
    }

    /// What's sent.
    public var markdown: String {
        let c = Array(text)
        var out = "", i = 0
        for link in links {
            var title = String(c[link.start..<link.end])
            // A "]" would end the link's words early.
            if title.contains("]") { title = title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")") }
            out += String(c[i..<link.start]) + "[\(title)](\(TaskLink.string(for: link.taskID)))"
            i = link.end
        }
        return out + String(c[i...])
    }

    /// The text was changed to `new`, with the caret now at `caret`.
    public mutating func edit(to new: String, caret: Int) {
        guard new != text else { return }
        let a = Array(text), b = Array(new)
        /// How much is the same at the end, up to `most`.
        func same(_ most: Int) -> Int {
            var n = 0
            while n < min(most, a.count, b.count), a[a.count - 1 - n] == b[b.count - 1 - n] { n += 1 }
            return n
        }
        // What follows the caret didn't change (typing, pasting, deleting). If it did (undo), any change is possible.
        let after = max(0, b.count - caret)
        var suffix = same(after)
        if suffix < after { suffix = same(b.count) }
        var prefix = 0
        while prefix < min(a.count, b.count) - suffix, a[prefix] == b[prefix] { prefix += 1 }
        replaced(prefix..<(a.count - suffix), with: b.count - suffix - prefix)
        text = new
    }

    /// Puts a to-do in place of `range` (what was typed to find it), a space after it. Where the caret goes.
    public mutating func put(_ taskID: String, title: String, at range: Range<Int>) -> Int {
        var c = Array(text)
        let range = range.clamped(to: 0..<c.count), words = Array(Self.line(title))
        guard !words.isEmpty else { return range.upperBound }
        let spaced = range.upperBound < c.count && c[range.upperBound] == " "
        c.replaceSubrange(range, with: words + (spaced ? [] : [" "]))
        replaced(range, with: words.count + (spaced ? 0 : 1))
        text = String(c)
        links.append(Link(start: range.lowerBound, count: words.count, taskID: taskID))
        links.sort { $0.start < $1.start }
        return range.lowerBound + words.count + 1
    }

    /// Puts "@Name " in place of what was typed to find it. Where the caret goes.
    public mutating func write(_ name: String, at typing: Mention.Typing) -> Int {
        let done = Mention.write(name, in: text, at: typing)
        edit(to: done.text, caret: done.caret)
        return done.caret
    }

    /// Puts a to-do in place of the "@…" typed to find it. Where the caret goes.
    public mutating func put(_ taskID: String, title: String, at typing: Mention.Typing) -> Int {
        put(taskID, title: title, at: typing.start..<(typing.start + 1 + typing.query.count))
    }

    /// Turns the to-dos' links that stand there as an address (pasted) into their titles; one `title` doesn't know
    /// stays. Copied together, to-dos are "Title — address": those become the title once. The caret after it.
    @discardableResult
    public mutating func titleLinks(caret: Int = 0, title: (String) -> String?) -> Int {
        var caret = caret, i = 0
        while i < text.count {
            let c = Array(text)
            if let link = links.first(where: { $0.start == i && $0.count > 0 }) { i = link.end; continue }
            if let end = Self.code(c, i) { i = end; continue }
            let before = i > 0 ? c[i - 1] : " "
            // (Not the address of a link that's being written: "[car](wx://…".)
            guard c[i] == "w", !before.isLetter, !before.isNumber, !"./@".contains(before), !(before == "(" && i > 1 && c[i - 2] == "]"),
                  let (url, end) = Self.address(c, i), let id = Self.taskID(url),
                  case let words = Array(Self.line(title(id) ?? "")), !words.isEmpty else { i += 1; continue }
            var range = i..<end
            let named = words + Array(" — ")
            if i >= named.count, Array(c[(i - named.count)..<i]) == named { range = (i - named.count)..<end }
            // Written as <wx://task/…>.
            if range.lowerBound > 0, c[range.lowerBound - 1] == "<", end < c.count, c[end] == ">" { range = (range.lowerBound - 1)..<(end + 1) }
            var new = c
            new.replaceSubrange(range, with: words)
            replaced(range, with: words.count)
            text = String(new)
            links.append(Link(start: range.lowerBound, count: words.count, taskID: id))
            links.sort { $0.start < $1.start }
            if caret >= range.upperBound { caret += words.count - range.count } else if caret > range.lowerBound { caret = range.lowerBound + words.count }
            i = range.lowerBound + words.count
        }
        return caret
    }

    /// `range` became `count` characters: links after it move, one it reaches into is plain text now.
    private mutating func replaced(_ range: Range<Int>, with count: Int) {
        links = links.compactMap { link in
            if range.upperBound <= link.start {
                var moved = link
                moved.start += count - range.count
                return moved
            }
            return range.lowerBound >= link.end ? link : nil
        }
    }

    /// The address at `i`, and where it ends; in <wx://task/…> without the ">".
    private static func address(_ c: [Character], _ i: Int) -> (String, Int)? {
        guard let (url, end) = CommentText.bare(c, i) else { return nil }
        return i > 0 && c[i - 1] == "<" && url.hasSuffix(">") ? (String(url.dropLast()), end - 1) : (url, end)
    }

    /// A to-do's id in one of our links (a web address stays an address).
    private static func taskID(_ url: String) -> String? {
        guard let scheme = url.split(separator: ":").first?.lowercased(), TaskLink.schemes.contains(scheme) else { return nil }
        return TaskLink.id(from: url)
    }

    /// The end of the `code` that starts here: nothing in it is read.
    private static func code(_ c: [Character], _ i: Int) -> Int? {
        guard c[i] == "`" else { return nil }
        var k = i + 1
        while k < c.count, !c[k].isNewline {
            if c[k] == "`" { return k > i + 1 ? k + 1 : nil }
            k += 1
        }
        return nil
    }

    private static func line(_ title: String) -> String {
        title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// To-dos offered while typing "@…", after the people.
extension Mention {
    /// The to-dos whose title has a word that starts with what's typed (indexes, at most `most`): ones the title
    /// itself starts with first, then in the order given. Nothing before a letter is typed, nor after a person's whole name.
    public static func taskOffers(_ query: String, titles: [String], names: [String], most: Int = 5) -> [Int] {
        let q = query.lowercased()
        guard let first = q.first, !first.isWhitespace else { return [] }
        if let i = wholeName(query[...], names), query.count > names[i].count { return [] }
        var starts: [Int] = [], has: [Int] = []
        for (i, title) in titles.enumerated() {
            let t = title.lowercased()
            if t.hasPrefix(q) { starts.append(i); continue }
            var word = t[...]
            while let space = word.firstIndex(where: { !$0.isLetter && !$0.isNumber }) {
                word = word[word.index(after: space)...]
                if word.hasPrefix(q) { has.append(i); break }
            }
        }
        return Array((starts + has).prefix(most))
    }
}

extension Store {
    /// The to-dos "@…" could be in this list: open ones first, not `except` (the one it's written on).
    public func taskOffers(_ query: String, inList listID: String, names: [String], except: String? = nil) throws -> [(id: String, title: String)] {
        let all = try tasks(inList: listID).filter { $0.id != except }
        let ordered = all.filter { !$0.completed } + all.filter(\.completed)
        return Mention.taskOffers(query, titles: ordered.map(\.title), names: names).map { (ordered[$0].id, ordered[$0].title) }
    }

    /// A to-do's title, for a link to it.
    public func linkTitle(_ taskID: String) -> String? { (try? fetch(TaskRecord.self, id: taskID))?.title }

    /// A comment or message as it's shown: a to-do's bare address is its title now, if it's here.
    public func titled(_ text: String) -> String {
        guard text.contains("://task/") else { return text }
        var linked = LinkedText(markdown: text)
        linked.titleLinks(title: linkTitle)
        return linked.markdown
    }
}
