#if canImport(CoreText)
import CoreText
import Foundation

/// Letters or digits as an outline with what's drawn of them centred on 0,0 (y up), for a small
/// circle. Text is placed by its advance, which has uneven room beside the letters, and on whole
/// pixels: in a 16 point circle both show.
public enum CenteredLetters {
    /// Nil when a glyph has no outline (an emoji).
    public static func path(_ text: String, font: CTFont) -> CGPath? {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
        let letters = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            // The run's own font: another one stands in for letters this one lacks.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let drawn = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            for (glyph, position) in zip(glyphs, positions) {
                guard let outline = CTFontCreatePathForGlyph(drawn, glyph, nil) else { return nil }
                letters.addPath(outline, transform: CGAffineTransform(translationX: position.x, y: position.y))
            }
        }
        guard !letters.isEmpty else { return nil }
        // Up and down by the capitals' height, so an accent or a round letter doesn't move the line.
        var middle = CGAffineTransform(translationX: -letters.boundingBoxOfPath.midX, y: -CTFontGetCapHeight(font) / 2)
        return letters.copy(using: &middle)
    }
}
#endif
