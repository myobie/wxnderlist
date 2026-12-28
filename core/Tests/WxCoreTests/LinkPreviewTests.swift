import Foundation
import Testing
@testable import WxCore

struct LinkPreviewFixtures: Decodable {
    struct Case: Decodable {
        let name: String
        let url: String
        let html: String
        let title: String?
        let image: String?
        let description: String?
        let icon: String?
    }
    let cases: [Case]
}

@Suite struct LinkPreviewTests {
    @Test func theSharedFixtures() throws {
        let fixtures = try Fixtures.load("link_preview.json", as: LinkPreviewFixtures.self)
        for c in fixtures.cases {
            let preview = LinkPreview.parse(html: c.html, url: URL(string: c.url)!)
            #expect(preview.title == c.title, "\(c.name)")
            #expect(preview.image?.absoluteString == c.image, "\(c.name)")
            #expect(preview.description == c.description, "\(c.name)")
            #expect(preview.icon?.absoluteString == c.icon, "\(c.name)")
        }
    }

    /// Anyone on a shared list can add a link to a page of their own.
    @Test func aPageMadeToBeSlowToReadIsReadAtOnce() {
        for part in ["<title>", "<title ", "<titles", "<meta ", "<metas", "<link ", "a"] {
            for (before, after) in [("", ""), ("<meta ", ">"), ("<link rel=", "='")] {
                let html = before + String(repeating: part, count: 512 * 1024 / part.utf8.count) + after
                let took = ContinuousClock().measure { _ = LinkPreview.parse(html: html, url: URL(string: "https://example.com/")!) }
                #expect(took < .seconds(5), "\(before)\(part)… took \(took)")
            }
        }
    }

    @Test func anUnreadablePageIsRememberedAsEmpty() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-lp-\(UUID().uuidString)")
        let previews = LinkPreviews(directory: dir)
        let result = await previews.preview("ftp://example.com/nothing")
        #expect(result.preview == LinkPreview() && result.image == nil)
        let again = LinkPreviews(directory: dir)
        #expect(await again.cached("ftp://example.com/nothing")?.preview == LinkPreview())
    }

    /// GitHub PR links: a private repository's page is a 404, and a build that didn't
    /// fetch site icons yet kept that empty read with nothing to draw, for good. An hour later
    /// it's read again (and this time GitHub's icon is kept); a read that kept its icon stays.
    @Test func anEmptyReadWithNothingToDrawIsReadAgainAfterAnHour() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-lp-\(UUID().uuidString)")
        let address = "https://github.com/someone/private/pull/74"
        let reads = ReadCounter()
        func previews(icon: Bool) -> LinkPreviews {
            LinkPreviews(directory: dir, loader: { _ in reads.add(); return nil }, fetcher: { _ in icon ? Data([1, 2, 3]) : nil })
        }
        let old = previews(icon: false)
        _ = await old.preview(address)
        #expect(reads.value == 1 && old.files(address) == (nil, nil))
        let meta = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })
        let written = try #require(FileManager.default.attributesOfItem(atPath: meta.path)[.modificationDate] as? Date)

        // Within the hour: still the kept answer, in this launch and the next.
        #expect(await previews(icon: true).cached(address, now: written.addingTimeInterval(LinkPreviews.retryEmpty - 60)) != nil)
        #expect(await old.cached(address, now: written.addingTimeInterval(LinkPreviews.retryEmpty * 2)) != nil)  // this launch keeps its answer

        // A later launch, past the hour: not kept, so it's read again; the icon comes this time and stays.
        let later = previews(icon: true)
        let past = written.addingTimeInterval(LinkPreviews.retryEmpty + 60)
        #expect(await later.cached(address, now: past) == nil)
        _ = await later.preview(address, now: past)
        #expect(reads.value == 2 && later.files(address).icon != nil)
        #expect(await previews(icon: true).cached(address, now: written.addingTimeInterval(LinkPreviews.retryEmpty * 100)) != nil)
    }
}

final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
