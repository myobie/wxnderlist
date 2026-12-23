#if canImport(CoreText)
import CoreText
import Foundation
import Testing
@testable import WxCore

struct CenteredLettersTests {
    let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 8, nil)!

    @Test(arguments: ["B", "C", "J", "L", "1", "3", "12"]) func whatIsDrawnIsInTheMiddle(_ text: String) throws {
        let box = try #require(CenteredLetters.path(text, font: font)).boundingBoxOfPath
        #expect(abs(box.midX) < 0.001)
        #expect(abs(box.midY) < 0.1)
        #expect(box.width > 1 && box.width < 12)
    }

    @Test func anAccentDoesNotLowerItsLetter() throws {
        let plain = try #require(CenteredLetters.path("E", font: font)).boundingBoxOfPath
        let accented = try #require(CenteredLetters.path("É", font: font)).boundingBoxOfPath
        #expect(abs(plain.minY - accented.minY) < 0.01)
    }
}
#endif
