import AppKit
import Foundation
import Testing
import WxCore
@testable import Wxnderlist

/// An open folder you can add lists to shows its +, in the counts' column, centred on their
/// digits, and the shared mark sits where it sits beside a count.
@MainActor
struct SidebarCellTests {
    let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)

    func folder(count: Int) throws -> SidebarNode {
        let json = #"{"id":"f1","revision":1,"user_id":"u1","title":"Wx","sidebar_position":"a0"}"#
        let record = try JSONDecoder().decode(PrivateFolderRecord.self, from: Data(json.utf8))
        return SidebarNode(.privateFolder(record), title: "Wx", count: count)
    }

    func cell(_ node: SidebarNode, canAdd: Bool) -> SidebarCell {
        let cell = SidebarCell()
        cell.frame = NSRect(x: 0, y: 0, width: 220, height: 32)
        cell.configure(node, palette: palette, current: false, hideCount: canAdd, canAdd: canAdd)
        // In a window, as in the sidebar: labels measure their text there.
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = cell
        window.layoutIfNeeded()
        return cell
    }

    /// The horizontal middle of what's drawn (ink) in `view`'s right 40 points, measured on
    /// pixels at 2x: the count's digit, or the +.
    func inkMidX(_ cell: SidebarCell, hiding: [NSView]) -> CGFloat {
        let shared = cell.sharedMark.isHidden
        hiding.forEach { $0.isHidden = true }
        defer { hiding.forEach { $0.isHidden = false }; cell.sharedMark.isHidden = shared }
        cell.sharedMark.isHidden = true
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell.bounds.width * 2), pixelsHigh: Int(cell.bounds.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = cell.bounds.size
        cell.cacheDisplay(in: cell.bounds, to: rep)
        var columns: [Int] = []
        for x in Int((cell.bounds.width - 40) * 2)..<rep.pixelsWide {
            if (0..<rep.pixelsHigh).contains(where: { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.05 }) { columns.append(x) }
        }
        guard let first = columns.first, let last = columns.last else { return -1 }
        return CGFloat(first + last + 1) / 4
    }

    @Test func thePlusStandsOnTheDigits() throws {
        let counted = cell(try folder(count: 6), canAdd: false)
        let hovered = cell(try folder(count: 6), canAdd: true)
        #expect(!hovered.addButton.isHidden && hovered.count.isHidden)
        #expect(counted.addButton.isHidden && !counted.count.isHidden)
        let digit = inkMidX(counted, hiding: [counted.textField!, counted.imageView!])
        let plus = inkMidX(hovered, hiding: [hovered.textField!, hovered.imageView!])
        #expect(digit > 0 && plus > 0)
        // Within a pixel of this screen: half a point at 2x, a point at 1x (a Mac with no monitor).
        let pixel = 1 / (counted.window?.backingScaleFactor ?? 2)
        #expect(abs(plus - digit) <= pixel, "+ at \(plus), digit at \(digit)")
    }

    @Test func aClosedFolderShowsItsCountNotThePlus() throws {
        let closed = SidebarCell()
        closed.configure(try folder(count: 6), palette: palette, current: false, hideCount: false, canAdd: true)
        #expect(closed.addButton.isHidden && !closed.count.isHidden && closed.count.stringValue == "6")
    }

    @Test func theMarkSitsWhereItSitsBesideACount() throws {
        let node = try folder(count: 6)
        // Within half a point: the hidden count is a 0, a digit as wide as the others or nearly.
        let counted = cell(node, canAdd: false).sharedMark.frame, added = cell(node, canAdd: true)
        #expect(abs(counted.minX - added.sharedMark.frame.minX) <= 0.5)
        #expect(!added.sharedMark.frame.intersects(added.addButton.frame), "the + covers the people icon")
    }

    /// A lone face stands where the last of two does, and more people make it no wider.
    @Test func theFacesEndInOneColumn() throws {
        func mark(_ names: [String]) throws -> NSButton {
            let node = try folder(count: 6)
            node.shared = ShareMark(people: names.map { .init(id: $0, name: $0) })
            return cell(node, canAdd: false).sharedMark
        }
        let one = try mark(["Bea"]), two = try mark(["Bea", "Cal"]), many = try mark(["Bea", "Cal", "Dee", "Eli"])
        #expect(two.frame.maxX == one.frame.maxX && two.frame.width == one.frame.width + 13)
        #expect(many.frame == two.frame)
        #expect(one.toolTip == "Shared with Bea" && two.toolTip == "Shared with Bea and Cal")
        #expect(try mark([]).isHidden)
    }

    /// A name too long for the row ends in an ellipsis inside its field, clear of the count.
    @Test func aLongNameEndsInAnEllipsis() throws {
        let json = #"{"id":"f1","revision":1,"user_id":"u1","title":"Welcome to Wxnderlist, a very long name","sidebar_position":"a0"}"#
        let record = try JSONDecoder().decode(PrivateFolderRecord.self, from: Data(json.utf8))
        let long = cell(SidebarNode(.privateFolder(record), title: record.title, count: 8), canAdd: false)
        let field = try #require(long.textField)
        let style = field.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.lineBreakMode == .byTruncatingTail)
        #expect(field.attributedStringValue.size().width > field.frame.width, "the name fits; the test needs a longer one")
        #expect(field.frame.maxX <= long.count.frame.minX, "the name runs under the count")
    }
}
