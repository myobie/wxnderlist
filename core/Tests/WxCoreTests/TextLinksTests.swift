import Foundation
import Testing
@testable import WxCore

/// What Linux and Android find: web and mail addresses, no data detectors (docs/linux.md).
@Suite struct WrittenLinksTests {
    @Test func findsWebAndMailAddresses() {
        let text = "🎉 https://example.com/a_(b), or (http://example.com). mailto:sam@example.com!"
        let found = TextLinks.written(in: text), ns = text as NSString
        #expect(found.map { ns.substring(with: $0.range) } == ["https://example.com/a_(b)", "http://example.com", "mailto:sam@example.com"])
        #expect(found.map(\.url.absoluteString) == ["https://example.com/a_(b)", "http://example.com", "mailto:sam@example.com"])
    }

    @Test func leavesTheRestAlone() {
        for text in ["see example.com, www.example.com or sam@example.com", "ftp://example.com/file", "wx://task/1", "xhttp://example.com", "mailto:", "at 10:30", ""] {
            #expect(TextLinks.written(in: text).isEmpty, "\(text)")
        }
    }

    /// The page as Android's field draws it: marks counted in scalars become places in the whole text.
    @Test func aPagesLooks() {
        var first = PageKeys.Line.text("🎉 bold", block: "a")
        first.marks = [PageMark(.bold, 2, 6)]
        let lines = [first, .text("go to https://example.com now", block: "b")]
        #expect(PageFlat.looks(lines) == "b:3-7,l:14-33")
        #expect(PageFlat.address(at: 14, in: lines)?.absoluteString == "https://example.com")
        #expect(PageFlat.address(at: 33, in: lines) == nil)
        #expect(PageFlat.address(at: 3, in: lines) == nil)
    }

    @Test func aTitlesTags() {
        let title = "🎉 Buy #milk and #Bread, not#this"
        let found = QuickAdd.hashtagRanges(in: title), ns = title as NSString
        #expect(found.map { ns.substring(with: $0.range) } == ["#milk", "#Bread"])
        #expect(found.map(\.tag) == ["milk", "bread"])
    }
}

// Apple's data detectors, which Linux and Android don't have.
#if canImport(Darwin)
@Suite struct TextLinksTests {
    @Test func findsWrittenAddresses() {
        let text = "How to get there: https://claude.ai/artifact/FakeExampleArtifactId0000, or mail mailto:sam@example.com."
        let found = TextLinks.find(in: text)
        #expect(found.map(\.url.absoluteString) == ["https://claude.ai/artifact/FakeExampleArtifactId0000", "mailto:sam@example.com"])
        // The range is the address alone (not the comma or full stop after it).
        #expect((text as NSString).substring(with: found[0].range) == "https://claude.ai/artifact/FakeExampleArtifactId0000")
    }

    @Test func leavesBareWebWordsAndOtherSchemesAlone() {
        #expect(TextLinks.find(in: "see example.com or sam@example.com").isEmpty)
        #expect(TextLinks.find(in: "ftp://example.com/file").isEmpty)
        #expect(TextLinks.find(in: "").isEmpty)
    }

    /// Apple's data detectors: a street address opens in Maps, a phone number calls, a flight
    /// shows its status.
    @Test func findsAddressesPhoneNumbersAndFlights() throws {
        let text = "Meet at 1 Infinite Loop, Cupertino, CA 95014. Call (415) 555-0132 first. Landing on UA 123."
        let found = TextLinks.find(in: text)
        let ns = text as NSString
        let byText = Dictionary(found.map { (ns.substring(with: $0.range), $0.url.absoluteString) }, uniquingKeysWith: { a, _ in a })
        let address = try #require(byText.first { $0.key.contains("Infinite Loop") })
        #expect(address.value.hasPrefix("https://maps.apple.com/?q=1%20Infinite%20Loop"), "\(address)")
        #expect(byText["(415) 555-0132"] == "tel:4155550132", "\(byText)")
        let flight = try #require(byText.first { $0.key.contains("123") && $0.value.contains("google") }, "\(byText)")
        #expect(flight.value.contains("flight"))
    }

    @Test func countsInUTF16() {
        let text = "🎉 http://example.com"
        let found = TextLinks.find(in: text)
        #expect(found.first?.range == NSRange(location: 3, length: 18))
    }
}
#endif
