import Foundation
import Testing

/// The iPhone's to-do row once kept its own "completing" flag. SwiftUI keeps a
/// row's @State when the row moves between sections (same identity), so a
/// reopened to-do stayed ticked. Rows must draw from `TaskRowState` only; this
/// fails if `TaskRow` grows any @State.
struct RowsKeepNoStateTests {
    @Test func iPhoneTaskRowHasNoAppearanceState() throws {
        let repo = Fixtures.repo
        let source = try String(contentsOf: repo.appendingPathComponent("ios/Wxnderlist/Views.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "struct TaskRow: View {"), "TaskRow moved: update this test")
        let rest = source[start.upperBound...]
        let body = rest[..<(rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex)]
        let unexpected = body.split(separator: "\n").filter { $0.contains("@State") }
        #expect(unexpected.isEmpty, """
            TaskRow must not keep state that affects how it looks: draw from TaskRowState, \
            and put pending UI state in Session. Found: \(unexpected.map { $0.trimmingCharacters(in: .whitespaces) })
            """)
    }
}
