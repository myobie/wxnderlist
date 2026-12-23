import Foundation
import Testing

/// Capture asks Mail (for the message and its link) and the browsers with AppleScript. A release
/// build runs under the hardened runtime, where macOS refuses that without the Apple Events
/// entitlement, quietly: the capture came in with no link to the message (design feedback, Dec 23).
struct CaptureEntitlementsTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Wxnderlist")

    @Test(arguments: ["Wxnderlist.entitlements", "Wxnderlist-DeveloperID.entitlements"])
    func bothBuildsMayAskOtherAppsWithAppleScript(_ file: String) throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent(file))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["com.apple.security.automation.apple-events"] as? Bool == true, "\(file)")
    }
}
