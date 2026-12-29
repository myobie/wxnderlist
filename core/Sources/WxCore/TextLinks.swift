import Foundation

/// What a page draws as links in its writing and opens on a tap or click: web addresses (and
/// mail links) written with their scheme, and what Apple's data detectors find: street
/// addresses (open in Maps), phone numbers (call), and flights (their status). Only drawn:
/// what's written stays what it is.
public enum TextLinks {
    public struct Found: Equatable, Sendable {
        /// In UTF-16 units, as NSString and the text views count.
        public var range: NSRange
        public var url: URL
    }

    #if canImport(Darwin)
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
        | NSTextCheckingResult.CheckingType.address.rawValue
        | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
        | NSTextCheckingResult.CheckingType.transitInformation.rawValue)

    public static func find(in text: String) -> [Found] {
        guard let detector, !text.isEmpty else { return [] }
        let ns = text as NSString
        return detector.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let written = ns.substring(with: m.range)
            guard let url = url(for: m, written: written) else { return nil }
            return Found(range: m.range, url: url)
        }
    }

    static func url(for m: NSTextCheckingResult, written: String) -> URL? {
        switch m.resultType {
        case .link:
            guard let url = m.url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
            // Written with its scheme ("https://…", "mailto:…"), not guessed from a bare word.
            let lower = written.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") else { return nil }
            return url
        case .address:
            return query("https://maps.apple.com/", "q", written)
        case .phoneNumber:
            let number = (m.phoneNumber ?? written).filter { $0.isNumber || $0 == "+" }
            return number.count >= 7 ? URL(string: "tel:" + number) : nil
        case .transitInformation:
            // A flight ("UA 123"): a search for it shows its status.
            return query("https://www.google.com/search", "q", written + " flight")
        default:
            return nil
        }
    }
    #else
    /// Linux and Android have no NSDataDetector: web and mail addresses only (docs/linux.md).
    public static func find(in text: String) -> [Found] { written(in: text) }
    #endif

    /// The web and mail addresses written with their scheme, without the punctuation after them (as in
    /// a comment, `CommentText.bare`): what `find` finds without Apple's data detectors.
    static func written(in text: String) -> [Found] {
        guard text.contains(":") else { return [] }
        let c = Array(text)
        var out: [Found] = [], i = 0, at = 0
        while i < c.count {
            let before = i > 0 ? c[i - 1] : " "
            if !before.isLetter, !before.isNumber, !"./@".contains(before), let (address, end) = address(c, i), let url = URL(string: address) {
                let length = String(c[i..<end]).utf16.count
                out.append(Found(range: NSRange(location: at, length: length), url: url))
                at += length
                i = end
            } else {
                at += String(c[i]).utf16.count
                i += 1
            }
        }
        return out
    }

    private static func address(_ c: [Character], _ i: Int) -> (String, Int)? {
        let head = String(c[i..<min(c.count, i + 8)]).lowercased()
        if head.hasPrefix("http://") || head.hasPrefix("https://") { return CommentText.bare(c, i) }
        guard head.hasPrefix("mailto:") else { return nil }
        var end = i + 7
        while end < c.count, !c[end].isWhitespace { end += 1 }
        while end > i + 7, ".,;:!?\"')]".contains(c[end - 1]) { end -= 1 }
        return c[(i + 7)..<end].contains("@") ? (String(c[i..<end]), end) : nil
    }

    static func query(_ base: String, _ name: String, _ value: String) -> URL? {
        var c = URLComponents(string: base)
        c?.queryItems = [URLQueryItem(name: name, value: value.replacingOccurrences(of: "\n", with: " "))]
        return c?.url
    }
}
