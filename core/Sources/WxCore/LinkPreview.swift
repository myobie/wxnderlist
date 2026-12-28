import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A link item's preview (its page's og:image and title), read on the device:
/// the server never fetches a page for the apps. Not synced; kept in Caches by
/// the link's address, so the same address draws the same preview everywhere.
/// The rules are in fixtures/link_preview.json (shared with Wx.LinkPreview).
public struct LinkPreview: Equatable, Sendable, Codable {
    public var title: String?
    public var image: URL?
    public var description: String?
    /// The site's icon from the page's `<link rel>` (apple-touch-icon first, then icon); not SVG.
    /// A link row draws it when the page has no image (LinkMarks).
    public var icon: URL?

    public init(title: String? = nil, image: URL? = nil, description: String? = nil, icon: URL? = nil) {
        self.title = title
        self.image = image
        self.description = description
        self.icon = icon
    }

    public static func parse(html: String, url: URL) -> LinkPreview {
        var metas: [(key: String, content: String)] = []
        let ns = html as NSString
        for attrs in tags("meta", in: ns) {
            if let key = (attrs["property"] ?? attrs["name"])?.lowercased(), let content = attrs["content"] {
                metas.append((key, decode(content)))
            }
        }
        func meta(_ key: String) -> String? {
            metas.first { $0.key == key }.map(\.content).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        var title = meta("og:title")
        if title == nil {
            if let open = nextTag("title", in: ns, from: 0) {
                let end = ns.range(of: "</title>", options: [.caseInsensitive, .literal], range: NSRange(location: open.upperBound, length: ns.length - open.upperBound))
                if end.location != NSNotFound { title = decode(ns.substring(with: NSRange(location: open.upperBound, length: end.location - open.upperBound))) }
            }
        }
        title = title.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        let raw = meta("og:image") ?? meta("og:image:url") ?? meta("twitter:image")
        let image = raw.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces), relativeTo: url)?.absoluteURL }
            .flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        let description = (meta("og:description") ?? meta("description"))
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        return LinkPreview(title: title, image: image, description: description, icon: icon(html: html, url: url))
    }

    /// The site's icon: the first apple-touch-icon (or -precomposed), else the first icon
    /// (`rel` holds the word icon, so "shortcut icon" too); resolved against the page, http(s)
    /// only; SVG skipped (by type or by a path ending .svg), as the apps can't draw it small.
    static func icon(html: String, url: URL) -> URL? {
        let ns = html as NSString
        var touch: URL?, plain: URL?
        for attrs in tags("link", in: ns) {
            guard let rel = attrs["rel"]?.lowercased().split(whereSeparator: \.isWhitespace).map(String.init),
                  let href = attrs["href"].map({ decode($0).trimmingCharacters(in: .whitespaces) }), !href.isEmpty,
                  attrs["type"]?.lowercased() != "image/svg+xml",
                  let resolved = URL(string: href, relativeTo: url)?.absoluteURL,
                  ["http", "https"].contains(resolved.scheme?.lowercased() ?? ""),
                  !resolved.path.lowercased().hasSuffix(".svg") else { continue }
            if touch == nil, rel.contains(where: { $0 == "apple-touch-icon" || $0 == "apple-touch-icon-precomposed" }) { touch = resolved }
            if plain == nil, rel.contains("icon") { plain = resolved }
        }
        return touch ?? plain
    }

    /// A name only starts where the one before it ended, so a long run of letters is read once.
    private static let attribute = try! NSRegularExpression(pattern: "(?<![a-zA-Z:_-])([a-zA-Z:_-]+)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')", options: [])

    /// The attributes of every `<name …>`. Anyone can write the page, so finding its tags goes
    /// through it once, however it's made (a pattern like <title[^>]*>.*?</title> starts over at every <title).
    private static func tags(_ name: String, in html: NSString) -> [[String: String]] {
        var found: [[String: String]] = []
        var from = 0
        while let tag = nextTag(name, in: html, from: from) {
            from = tag.upperBound
            let text = html.substring(with: tag) as NSString
            var attrs: [String: String] = [:]
            for a in attribute.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: a.range(at: 1)).lowercased()
                let value = a.range(at: 3).location != NSNotFound ? text.substring(with: a.range(at: 3)) : text.substring(with: a.range(at: 4))
                if attrs[name] == nil { attrs[name] = value }
            }
            found.append(attrs)
        }
        return found
    }

    /// The next `<name …>` (not a tag whose name only starts so), from `<` to `>`.
    private static func nextTag(_ name: String, in html: NSString, from: Int) -> NSRange? {
        var from = from
        while true {
            let open = html.range(of: "<" + name, options: [.caseInsensitive, .literal], range: NSRange(location: from, length: html.length - from))
            guard open.location != NSNotFound else { return nil }
            from = open.upperBound
            if from < html.length, let c = Unicode.Scalar(html.character(at: from)), c == "_" || (c.isASCII && c.properties.isAlphabetic) || ("0"..."9").contains(c) { continue }
            let close = html.range(of: ">", options: .literal, range: NSRange(location: from, length: html.length - from))
            guard close.location != NSNotFound else { return nil }
            return NSRange(location: open.location, length: close.upperBound - open.location)
        }
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Fetches a page once, reads its preview, and keeps the image in Caches.
public actor LinkPreviews {
    public static let shared = LinkPreviews()
    let directory: URL
    var memory: [String: (LinkPreview, URL?)] = [:]
    var inFlight: [String: Task<(LinkPreview, URL?), Never>] = [:]
    /// Reads a page: its HTML and the address it ended at (nil: it couldn't be read). Tests give their own.
    public typealias Loader = @Sendable (URL) async -> (html: String, url: URL)?
    let loader: Loader
    /// Downloads a picture (the page's image, the site's icon): its bytes, or nil. Tests give their own.
    public typealias Fetcher = @Sendable (URL) async -> Data?
    let fetcher: Fetcher

    public init(directory: URL? = nil, loader: Loader? = nil, fetcher: Fetcher? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Wxnderlist/link-previews")
        self.directory = base
        self.loader = loader ?? { url in
            guard let (data, response) = try? await URLSession.shared.data(for: LinkPreviews.request(url)),
                  let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return (String(decoding: data.prefix(512 * 1024), as: UTF8.self), http.url ?? url)
        }
        self.fetcher = fetcher ?? { url in
            guard let (data, response) = try? await URLSession.shared.data(for: LinkPreviews.request(url)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (compatible; Wxnderlist)", forHTTPHeaderField: "User-Agent")
        return request
    }

    nonisolated func key(_ address: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in address.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }

    /// Where a site keeps its icon when the page names none.
    static func favicon(_ page: URL) -> URL? {
        guard let scheme = page.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = page.host else { return nil }
        return URL(string: "\(scheme)://\(host)\(page.port.map { ":\($0)" } ?? "")/favicon.ico")
    }

    /// The kept copies of this address's page image and site icon (nil: none kept).
    public nonisolated func files(_ address: String) -> (image: URL?, icon: URL?) {
        let k = key(address), fm = FileManager.default
        let image = directory.appendingPathComponent(k + ".img"), icon = directory.appendingPathComponent(k + ".ico")
        return (fm.fileExists(atPath: image.path) ? image : nil, fm.fileExists(atPath: icon.path) ? icon : nil)
    }

    /// Drops what was kept for this address, so the next preview reads the page again.
    public func forget(_ address: String) {
        memory[address] = nil
        let k = key(address)
        for ext in ["json", "img", "ico"] { try? FileManager.default.removeItem(at: directory.appendingPathComponent(k + "." + ext)) }
    }

    /// A read that kept nothing to draw (no page image, no site icon) is read again after this
    /// long, as the server's Wx.LinkPreview retries a failed read: a page that couldn't be read
    /// then (offline, a sign-in, a site down), or kept by a build that didn't fetch icons yet,
    /// isn't left with no picture for good. Within one launch the first answer stands.
    public static let retryEmpty: TimeInterval = 60 * 60

    /// What's already known for this address, without fetching (for drawing). nil when nothing
    /// is kept, or only a read that kept nothing to draw, longer ago than `retryEmpty`.
    public func cached(_ address: String, now: Date = Date()) -> (preview: LinkPreview, image: URL?)? {
        if let hit = memory[address] { return hit }
        let meta = directory.appendingPathComponent(key(address) + ".json")
        guard let data = try? Data(contentsOf: meta), let preview = try? JSONDecoder().decode(LinkPreview.self, from: data) else { return nil }
        let image = directory.appendingPathComponent(key(address) + ".img")
        let kept = files(address)
        if kept.image == nil, kept.icon == nil,
           let written = (try? FileManager.default.attributesOfItem(atPath: meta.path))?[.modificationDate] as? Date,
           now.timeIntervalSince(written) > Self.retryEmpty { return nil }
        let hit = (preview, FileManager.default.fileExists(atPath: image.path) ? image : nil)
        memory[address] = hit
        return hit
    }

    /// The preview and a local copy of its image (fetching the first time). A
    /// page that can't be read gives an empty preview, remembered like any other.
    /// `fresh`: read the page again, not what was kept (Refresh Link Details).
    public func preview(_ address: String, fresh: Bool = false, now: Date = Date()) async -> (preview: LinkPreview, image: URL?) {
        if fresh { forget(address) }
        if let hit = cached(address, now: now) { return hit }
        if let task = inFlight[address] { return await task.value }
        let k = key(address), dir = directory, loader = loader, fetcher = fetcher
        let task = Task<(LinkPreview, URL?), Never> {
            var preview = LinkPreview()
            if let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
               let page = await loader(url) {
                preview = LinkPreview.parse(html: page.html, url: page.url)
            }
            var local: URL?
            if let image = preview.image, let data = await fetcher(image), data.count < 10_000_000 {
                let file = dir.appendingPathComponent(k + ".img")
                if (try? data.write(to: file, options: .atomic)) != nil { local = file }
            }
            // No page image: the site's icon (its own, else /favicon.ico), for the row's mark.
            if local == nil, let page = URL(string: address), let icon = preview.icon ?? LinkPreviews.favicon(page),
               let data = await fetcher(icon), data.count < 1_000_000 {
                try? data.write(to: dir.appendingPathComponent(k + ".ico"), options: .atomic)
            }
            if let data = try? JSONEncoder().encode(preview) { try? data.write(to: dir.appendingPathComponent(k + ".json"), options: .atomic) }
            return (preview, local)
        }
        inFlight[address] = task
        let result = await task.value
        inFlight[address] = nil
        memory[address] = result
        return result
    }
}
