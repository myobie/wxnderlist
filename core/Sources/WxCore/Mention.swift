import Foundation

/// A name's initials for an avatar: the first letter of its first two words,
/// skipping anything that isn't a letter ("Claude (Ann)" is CA, not "C(").
public enum Initials {
    public static func of(_ name: String) -> String {
        name.split(separator: " ").compactMap { $0.first(where: \.isLetter) }.prefix(2).map(String.init).joined().uppercased()
    }
}

/// "@Helper plan the snacks" in the add field assigns the new to-do to the
/// member named Helper (an agent then works it) and takes the mention out of
/// the title. Names can have spaces: the longest member name the text after @
/// starts with wins (ignoring case, ending at a space or the end), so
/// "@Garden Claude fix it" is Garden Claude, not Garden and a title
/// "Claude fix it". Failing that, a member's first word; @"Full Name" (straight
/// or curly quotes) works too. fixtures/mentions.json holds the cases both
/// Swift and Elixir check.
public enum Mention {
    /// The title without the mention, and the index of the member it names.
    public static func extract(_ title: String, names: [String]) -> (title: String, member: Int?) {
        let chars = Array(title)
        for i in chars.indices where chars[i] == "@" && (i == 0 || chars[i - 1] == " ") {
            guard let (end, member) = name(in: chars, from: i + 1, names: names) else { continue }
            let rest = (String(chars[..<i]) + " " + String(chars[end...])).split(separator: " ").joined(separator: " ")
            // A title that's only a mention stays as typed.
            return rest.isEmpty ? (title, nil) : (rest, member)
        }
        return (title, nil)
    }

    /// The member named at `start` (just after an @), and where the name ends.
    static func name(in chars: [Character], from start: Int, names: [String]) -> (end: Int, member: Int)? {
        guard start < chars.count else { return nil }
        let endsAt = { (i: Int) in i == chars.count || chars[i] == " " }
        if chars[start] == "\"" || chars[start] == "“" {
            guard let close = chars[(start + 1)...].firstIndex(where: { $0 == "\"" || $0 == "”" }), endsAt(close + 1) else { return nil }
            let wanted = String(chars[(start + 1)..<close]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !wanted.isEmpty, let m = names.firstIndex(where: { matches($0, wanted) }) else { return nil }
            return (close + 1, m)
        }
        var best: (end: Int, member: Int)?
        for (m, name) in names.enumerated() {
            let length = name.count
            guard length > 0, start + length <= chars.count, endsAt(start + length),
                  String(chars[start..<(start + length)]).lowercased() == name.lowercased() else { continue }
            if best.map({ start + length > $0.end }) ?? true { best = (start + length, m) }
        }
        if let best { return best }
        let end = chars[start...].firstIndex(of: " ") ?? chars.count
        let wanted = String(chars[start..<end]).lowercased()
        guard !wanted.isEmpty, let m = names.firstIndex(where: { matches($0, wanted) }) else { return nil }
        return (end, m)
    }

    /// A member's whole name or its first word, ignoring case.
    static func matches(_ name: String, _ wanted: String) -> Bool {
        let lower = name.lowercased()
        return lower == wanted || lower.split(separator: " ").first.map(String.init) == wanted
    }

    /// Who a comment mentions: the indexes of the names it @mentions, each once,
    /// in the order first mentioned. "@" then a member's whole name (spaces and all:
    /// the longest that fits, as auto-complete writes it), or else a word that is a
    /// whole name or a first name. Punctuation around a mention doesn't count
    /// ("(@Bob)", "@John,"); an email address isn't a mention.
    /// fixtures/comment_mentions.json holds the cases both sides check.
    public static func inComment(_ text: String, names: [String]) -> [Int] {
        var found: [Int] = []
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let word = raw.drop { !$0.isLetter && !$0.isNumber && $0 != "@" }
            guard word.first == "@" else { continue }
            let after = text[text.index(after: word.startIndex)...]
            guard let i = wholeName(after, names) ?? wordName(word.dropFirst(), names) else { continue }
            if !found.contains(i) { found.append(i) }
        }
        return found
    }

    /// The longest member name `text` starts with (ignoring case), ending at a non-letter.
    static func wholeName(_ text: Substring, _ names: [String]) -> Int? {
        let lower = text.lowercased()
        var best: Int?
        for (i, name) in names.enumerated() where !name.isEmpty && lower.hasPrefix(name.lowercased()) {
            if let next = lower.dropFirst(name.lowercased().count).first, next.isLetter || next.isNumber { continue }
            if best.map({ name.count > names[$0].count }) ?? true { best = i }
        }
        return best
    }

    /// A word (trailing punctuation dropped) that's a member's whole name or first word.
    static func wordName(_ word: Substring, _ names: [String]) -> Int? {
        var wanted = word
        while let last = wanted.last, !(last.isLetter || last.isNumber || last == "_" || last == "-") { wanted = wanted.dropLast() }
        guard !wanted.isEmpty else { return nil }
        let lower = wanted.lowercased()
        return names.firstIndex { name in
            let n = name.lowercased()
            return n == lower || n.split(separator: " ").first.map(String.init) == lower
        }
    }

    /// Writing a comment, the caret just after "@" and some letters: what's being
    /// typed (the "@" at `start`, `query` after it, up to the caret), to offer the
    /// members it could be. Nil when the caret isn't in a mention being typed.
    public struct Typing: Equatable, Sendable {
        public let start: Int
        public let query: String

        public init(start: Int, query: String) {
            self.start = start
            self.query = query
        }
    }

    /// The mention being typed at `caret` (in characters), if any: an "@" at a word's
    /// start, then at most 40 characters on the same line. Spaces may follow (names
    /// have them); the members offered decide whether it still is one.
    public static func typing(_ text: String, caret: Int) -> Typing? {
        let chars = Array(text)
        guard caret <= chars.count else { return nil }
        var i = caret - 1
        while i >= 0, caret - i <= 41 {
            let c = chars[i]
            if c == "\n" { return nil }
            if c == "@" {
                let before = i > 0 ? chars[i - 1] : " "
                guard !(before.isLetter || before.isNumber) else { return nil }
                return Typing(start: i, query: String(chars[(i + 1)..<caret]))
            }
            i -= 1
        }
        return nil
    }

    /// Where the caret is after an edit turned `old` into `new`, for a field that doesn't say
    /// (Android's): just after what changed. Typing "@Be" in the middle of a comment puts it
    /// after the "e"; deleting puts it where the deleted text was. In characters.
    public static func caretAfterEdit(old: String, new: String) -> Int {
        let a = Array(old), b = Array(new)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        return b.count - suffix
    }

    /// The names to offer for `query` (indexes, in order): a name it starts, or (with no
    /// space typed yet) one with a word it starts. Empty: not a mention after all.
    public static func offers(_ query: String, names: [String]) -> [Int] {
        let q = query.lowercased()
        return names.indices.filter { i in
            let n = names[i].lowercased()
            if n.hasPrefix(q) { return true }
            return !q.contains(" ") && n.split(separator: " ").contains { $0.hasPrefix(q) }
        }
    }

    /// The text with the mention being typed replaced by "@Name " and where the caret goes.
    public static func complete(_ text: String, _ typing: Typing, name: String) -> (text: String, caret: Int) {
        let chars = Array(text)
        let end = typing.start + 1 + typing.query.count
        let rest = chars[min(end, chars.count)...]
        let inserted = "@" + name + (rest.first == " " ? "" : " ")
        return (String(chars[..<typing.start]) + inserted + String(rest), typing.start + inserted.count + (rest.first == " " ? 1 : 0))
    }
}

extension Store {
    /// Who a comment in this list can @mention (auto-complete): its other people's names, in order.
    public func mentionNames(inList listID: String, me: String) throws -> [String] {
        var names: [String] = []
        for id in try people(inList: listID) where id != me {
            if let name = try fetch(UserRecord.self, id: id)?.name, !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// The @mention names as drawn in the suggestions (an agent's with whose it is after it,
    /// MemberName), by name; a name two members share takes the first's.
    public func mentionMembers(inList listID: String, me: String) throws -> [String: MemberName] {
        var out: [String: MemberName] = [:]
        for id in try people(inList: listID) where id != me {
            if let user = try fetch(UserRecord.self, id: id), !user.name.isEmpty, out[user.name] == nil, let m = memberName(id) { out[user.name] = m }
        }
        return out
    }

    /// Finds a mention of one of the list's members (accepted) in a new to-do's title.
    public func mention(_ title: String, inList listID: String) throws -> (title: String, assigneeID: String?) {
        guard title.contains("@") else { return (title, nil) }
        let members = try memberships(ofList: listID).filter(\.isAccepted)
        let users = try members.map { m in try fetch(UserRecord.self, id: m.userID) }
        let named = users.compactMap { $0 }
        let (rest, index) = Mention.extract(title, names: named.map(\.name))
        return (rest, index.map { named[$0].id })
    }
}
