import Foundation
import Testing
@testable import WxCore

/// The icon names the apps use, against the drawings in the repository.
struct WxIconTests {
    static let repo = Fixtures.repo

    @Test func everyDrawingIsInTheCatalogAndOnTheWebTheSame() throws {
        let catalog = Self.repo.appendingPathComponent("apple/Icons.xcassets/Icons")
        let inCatalog = Set(try FileManager.default.contentsOfDirectory(atPath: catalog.path).filter { $0.hasSuffix(".imageset") }.map { String($0.dropLast(9)) })
        #expect(inCatalog == WxIcon.drawn)
        for name in WxIcon.drawn {
            let apple = try Data(contentsOf: catalog.appendingPathComponent("\(name).imageset/\(name).svg"))
            let web = try Data(contentsOf: Self.repo.appendingPathComponent("server/assets/icons/\(name.replacingOccurrences(of: ".", with: "-")).svg"))
            #expect(apple == web, "\(name) differs between the apps and the web")
        }
    }

    @Test func aliasesPointAtDrawings() {
        for (symbol, name) in WxIcon.alias.merging(WxIcon.smartList, uniquingKeysWith: { a, _ in a }) {
            #expect(WxIcon.drawn.contains(name), "\(symbol) → \(name) has no drawing")
        }
        #expect(WxIcon.key.values.allSatisfy { WxIcon.drawn.contains($0) })
        #expect(WxIcon.small.values.allSatisfy { WxIcon.drawn.contains($0) })
        #expect(WxIcon.alias.keys.allSatisfy { !WxIcon.drawn.contains($0) })
    }

    @Test func symbolsResolve() {
        #expect(WxIcon.asset("trash") == "Icons/trash")
        #expect(WxIcon.asset("checkmark.square") == "Icons/xmark.square")
        #expect(WxIcon.asset("applelogo") == nil)
        // At 16, the drawing made for 16; without one, the usual one.
        #expect(WxIcon.asset("checkmark.square", side: 16) == "Icons/xmark.square.16")
        // Subtasks: open boxes, not the ticked one of a finished to-do.
        #expect(WxIcon.asset("checklist") == "Icons/checklist")
        #expect(WxIcon.asset("checklist", side: 16) == "Icons/checklist.16")
        #expect(WxIcon.asset("command", side: 16) == "Icons/command.16")
        #expect(WxIcon.asset("repeat", side: 16) == "Icons/arrow.clockwise.16")
        #expect(WxIcon.asset("repeat") == "Icons/arrow.trianglehead.2.clockwise")
        #expect(WxIcon.asset("trash", side: 16) == "Icons/trash")
        #expect(WxIcon.asset("calendar") == "Icons/calendar")
        #expect(WxIcon.asset("calendar.fill", side: 16) == "Icons/calendar.fill.16")
        #expect(WxIcon.smartListAsset("calendar") == "Icons/calendar.today")
        #expect(WxIcon.smartListAsset("star") == "Icons/star")
    }

    @Test func everySmartListHasADrawing() {
        for list in Store.SmartList.allCases { #expect(WxIcon.smartListAsset(list.symbol) != nil, "\(list)") }
    }
}
