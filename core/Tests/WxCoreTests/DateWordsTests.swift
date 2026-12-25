import Foundation
import Testing
@testable import WxCore

@Suite struct DateWordsTests {
    struct Table: Decodable { let languages: [String: DateWords.Language] }

    /// bin/gen-date-words was run after the fixture changed.
    @Test func theTableIsTheFixtures() throws {
        #expect(try Fixtures.load("date_words.json", as: Table.self).languages == DateWords.all)
    }

    /// All languages can be read at once: a word never means two months or two weekdays.
    @Test func aWordMeansOneMonthOrWeekday() {
        for key in [\DateWords.Language.months, \.weekdays] {
            var seen: [String: Int] = [:]
            for language in DateWords.all.values {
                #expect(language[keyPath: key].count == (key == \.months ? 12 : 7))
                for (i, words) in language[keyPath: key].enumerated() {
                    for word in words {
                        #expect(seen[word, default: i] == i, "\(word)")
                        seen[word] = i
                    }
                }
            }
        }
    }

    @Test func knownLanguages() {
        #expect(DateWords.known(["de-DE", "en-US", "fr_CA", "ja", "DE"]) == ["de", "fr"])
        #expect(DateWords.known([]) == [])
    }
}
