import AppKit
import Testing
import WxCore
@testable import Wxnderlist

@MainActor struct QueryFieldTests {
    /// As wide as in a narrow column: "Due in the next 7 days" and "Me" fit, with little room after them.
    func field(_ text: String, width: CGFloat = 388) -> QueryField {
        let field = QueryField()
        field.show(ItemQuery(text), words: QueryWords(), palette: Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false))
        field.frame = NSRect(x: 0, y: 0, width: width, height: 44)
        field.layout()
        return field
    }

    @Test func pillsThatFitAreOneLineWithNothingTyped() {
        for width in stride(from: CGFloat(300), through: 420, by: 5) {
            let f = field("due:week who:me", width: width)
            let lines = Set(f.pills.map(\.frame.minY)).count
            #expect(f.height == CGFloat(lines) * QueryField.lineHeight + CGFloat(lines - 1) * QueryField.gap + 18, "\(width)")
        }
    }

    @Test func wordsThatDontFitGoOnALineOfTheirOwn() {
        // The narrowest that keeps the pills on one line: no room after them.
        let width = stride(from: CGFloat(200), through: 500, by: 1).first { Set(field("due:week who:me", width: $0).pills.map(\.frame.minY)).count == 1 }!
        #expect(field("due:week who:me", width: width).height == 44)
        let f = field("due:week who:me groceries", width: width)
        #expect(f.height == 76 && f.field.frame.minX == 48)
        #expect(field("due:week who:me groceries", width: width + 120).height == 44)
    }
}
