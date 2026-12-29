import Foundation
import Testing
@testable import WxCore

struct RowDragTests {
    let even: [Double] = [50, 50, 50, 50, 50]

    @Test func staysUntilItsEdgeCrossesTheNeighboursMiddle() {
        #expect(RowDrag(index: 1, distance: 24).target(heights: even) == 1)
        #expect(RowDrag(index: 1, distance: 25).target(heights: even) == 2)
        #expect(RowDrag(index: 1, distance: -24).target(heights: even) == 1)
        #expect(RowDrag(index: 1, distance: -25).target(heights: even) == 0)
    }

    @Test func passesSeveralRowsAndStopsAtTheEnds() {
        #expect(RowDrag(index: 0, distance: 130).target(heights: even) == 3)
        #expect(RowDrag(index: 0, distance: 1000).target(heights: even) == 4)
        #expect(RowDrag(index: 4, distance: -1000).target(heights: even) == 0)
    }

    @Test func tallRowsTakeLongerToPass() {
        // A row with a second line is taller: half of it has to be crossed.
        let heights: [Double] = [50, 80, 50]
        #expect(RowDrag(index: 0, distance: 39).target(heights: heights) == 0)
        #expect(RowDrag(index: 0, distance: 40).target(heights: heights) == 1)
        #expect(RowDrag(index: 0, distance: 104).target(heights: heights) == 1)
        #expect(RowDrag(index: 0, distance: 105).target(heights: heights) == 2)
    }

    @Test func passedRowsStepAsideByTheDraggedRowsHeight() {
        let heights: [Double] = [60, 50, 50, 50]
        let down = RowDrag(index: 0, distance: 80)  // passes rows 1 and 2
        #expect(down.target(heights: heights) == 2)
        #expect(down.shift(of: 0, heights: heights) == 0)
        #expect(down.shift(of: 1, heights: heights) == -60)
        #expect(down.shift(of: 2, heights: heights) == -60)
        #expect(down.shift(of: 3, heights: heights) == 0)
        let up = RowDrag(index: 3, distance: -30)  // passes row 2
        #expect(up.shift(of: 2, heights: heights) == 50)
        #expect(up.shift(of: 1, heights: heights) == 0)
    }

    @Test func theMoveIsInOnMovesTerms() {
        // Down two: `to` counts before the row is taken out, as SwiftUI's onMove does.
        let down = RowDrag(index: 1, distance: 80).move(heights: even)
        #expect(down?.from == IndexSet(integer: 1))
        #expect(down?.to == 4)
        let up = RowDrag(index: 3, distance: -60).move(heights: even)
        #expect(up?.from == IndexSet(integer: 3))
        #expect(up?.to == 2)
        #expect(RowDrag(index: 2, distance: 10).move(heights: even) == nil)
    }

    @Test func movingTheRowsAsTheMoveSaysPutsItWhereItLanded() {
        // The move applied to the rows gives the order the drag showed.
        for index in 0..<5 {
            for distance in stride(from: -260.0, through: 260.0, by: 13) {
                let drag = RowDrag(index: index, distance: distance)
                var rows = Array(0..<5)
                // As SwiftUI's move(fromOffsets:toOffset:), which Linux doesn't have.
                if let move = drag.move(heights: even), let from = move.from.first {
                    let row = rows.remove(at: from)
                    rows.insert(row, at: move.to > from ? move.to - 1 : move.to)
                }
                #expect(rows.firstIndex(of: index) == drag.target(heights: even))
            }
        }
    }
}
