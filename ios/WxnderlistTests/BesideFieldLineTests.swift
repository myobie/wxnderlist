import XCTest
@testable import Wxnderlist

/// The + and Send at the end of a comment field sit in the middle of its one line at every text size.
final class BesideFieldLineTests: XCTestCase {
    func testTheyAreInTheMiddleOfOneLine() {
        for line: CGFloat in [21, 22, 28, 40, 64] {
            // As the field is laid out: its line with 13 above and below, 48 at least.
            let field = max(48, line + 26)
            for side: CGFloat in [28, 32] {
                let below = BesideFieldLine.below(side: side, control: 48, line: line)
                XCTAssertEqual(below, field - side - below, "a line of \(line), a button of \(side)")
            }
        }
    }
}
