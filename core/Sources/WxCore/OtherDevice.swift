import Foundation

/// Where to get Wxnderlist for your other devices, in Settings ▸ Support Us (Other Devices where there are
/// no tips). The same on every client (fixtures/other_devices.json).
public struct OtherDevice: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let note: String
    public let url: URL

    /// Its address as people read it.
    public var address: String { Self.address(url.absoluteString) }

    public static let heading = "On your other devices"
    public static let iPhone = OtherDevice(id: "iphone", name: "iPhone and iPad", note: "On the App Store", url: URL(string: "https://apps.apple.com/app/wxnderlist/id6844573358")!)
    public static let mac = OtherDevice(id: "mac", name: "Mac", note: "In beta, macOS 26 or later", url: URL(string: "https://wxnderlist.app/mac")!)
    /// Never in an app from the App Store: Apple's guideline 2.3.10.
    public static let android = OtherDevice(id: "android", name: "Android", note: "In beta, Android 9 or later", url: URL(string: "https://wxnderlist.app/android")!)
    public static let all = [iPhone, mac, android]

    /// The web app of the server you're signed in to; the hosted one under the name people know.
    public static func web(server: String) -> OtherDevice {
        let shown = isHosted(server) ? "https://app.wxnderlist.app" : server
        return OtherDevice(id: "web", name: "Web", note: address(shown), url: URL(string: shown) ?? URL(string: "https://app.wxnderlist.app")!)
    }

    /// The line under the devices: how to get to your lists there.
    public static func signIn(server: String, guest: Bool) -> String {
        if guest { return "Add your email in Account first, to sign in there and see your lists." }
        return isHosted(server) ? "Sign in with the same email and your lists are there."
            : "Sign in to \(address(server)) with the same email and your lists are there."
    }

    private static func isHosted(_ server: String) -> Bool { ServerChoice.named(server) == .production }

    private static func address(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }
}
