import Foundation

/// This copy's device, as the server keeps it (`push_devices`; docs/push.md).
/// `SocketTransport` registers it over the user channel, and again on every
/// fresh connection.
public struct PushDevice: Equatable, Sendable {
    /// APNs' device token, in hex.
    public let token: String
    /// `ios` or `macos`.
    public let platform: String
    /// `sandbox` or `production`.
    public let environment: String
    public let bundleID: String

    public init(token: String, platform: String, environment: String, bundleID: String) {
        self.token = token
        self.platform = platform
        self.environment = environment
        self.bundleID = bundleID
    }

    public init(token: Data, platform: String, environment: String, bundleID: String) {
        self.init(token: Self.hex(token), platform: platform, environment: environment, bundleID: bundleID)
    }

    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    var payload: JSONValue {
        ["token": .string(token), "platform": .string(platform), "environment": .string(environment), "bundle_id": .string(bundleID)]
    }

    /// Which APNs a build's tokens belong to, from how it was signed: its
    /// embedded provisioning profile (`embedded.mobileprovision` on the iPhone,
    /// `Contents/embedded.provisionprofile` on the Mac). `aps-environment`
    /// `development` (an Xcode build, `make ios-device`) is the sandbox;
    /// anything else, or no profile at all (the App Store strips it), is
    /// production. Not `#if DEBUG`: a Release build installed from Xcode still
    /// gets sandbox tokens.
    public static func environment(profile: Data?) -> String {
        guard let profile, let plist = plist(inProfile: profile),
            let entitlements = plist["Entitlements"] as? [String: Any]
        else { return "production" }
        let aps = entitlements["aps-environment"] ?? entitlements["com.apple.developer.aps-environment"]
        return (aps as? String) == "development" ? "sandbox" : "production"
    }

    /// A profile is a signed envelope (CMS) around a plain XML plist.
    static func plist(inProfile data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
            let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data[start.lowerBound..<end.upperBound]
        return (try? PropertyListSerialization.propertyList(from: Data(xml), format: nil)) as? [String: Any]
    }

    /// The embedded profile of the running app, if it has one.
    public static func embeddedProfile(bundle: Bundle = .main) -> Data? {
        let urls = [
            bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
            bundle.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile"),
        ]
        for case let url? in urls { if let data = try? Data(contentsOf: url) { return data } }
        return nil
    }
}

/// Settings ▸ Push notifications: what to say about this device, and the one
/// thing to offer (docs/push.md). The same rules on the Mac and the iPhone;
/// each app says them in its own words.
public enum PushSetting {
    /// The system's permission to show this app's notifications.
    public enum Permission: Sendable, Equatable {
        case notAsked, denied
        /// The iPhone's provisional kind: to Notification Center, no banner or sound.
        case quiet
        case allowed
    }

    public enum Status: Sendable, Equatable {
        /// Not connected yet: whether the server sends pushes isn't known.
        case connecting
        /// The server has no APNs key (a self-hosted one, say): nothing to turn on.
        case serverOff
        case notAsked, denied, quiet
        /// Turned off on this device (here, not in the system's settings).
        case off
        case turningOn, on
        /// This build can't have pushes (not signed for them): nothing to turn on.
        case unavailable
        /// Apple gave no token: it can be tried again.
        case failed
    }

    /// Why this device has no token.
    public enum Failure: Sendable, Equatable {
        case notSigned, other

        /// What registering failed with. 3000: the app has no push entitlement.
        public init(_ error: any Error) {
            let error = error as NSError
            self = error.domain == NSCocoaErrorDomain && error.code == 3000 ? .notSigned : .other
        }
    }

    public enum Action: Sendable, Equatable {
        /// Ask for permission (the system shows its question, once).
        case ask
        /// On, or asked and refused: the system's settings change it.
        case openSystemSettings
        /// It was turned off on this device (Settings had a Turn Off button once), or turning it on failed.
        case turnOn
    }

    public static func state(permission: Permission, serverOn: Bool?, wanted: Bool, registered: Bool, failure: Failure? = nil) -> (status: Status, action: Action?) {
        guard let serverOn else { return (.connecting, nil) }
        guard serverOn else { return (.serverOff, nil) }
        if failure == .notSigned, !registered { return (.unavailable, nil) }
        switch permission {
        case .denied: return (.denied, .openSystemSettings)
        case .notAsked: return (.notAsked, .ask)
        case .quiet, .allowed:
            guard wanted else { return (.off, .turnOn) }
            if permission == .quiet { return (.quiet, .ask) }
            if failure != nil, !registered { return (.failed, .turnOn) }
            return (registered ? .on : .turningOn, .openSystemSettings)
        }
    }

    /// Whether this device shows a banner for each push while the app is in front.
    public static func shows(permission: Permission, serverOn: Bool?, wanted: Bool, registered: Bool) -> Bool {
        state(permission: permission, serverOn: serverOn, wanted: wanted, registered: registered).status == .on
    }

    /// This device's choice, on unless turned off here.
    public static var wanted: Bool {
        get { !UserDefaults.standard.bool(forKey: "pushOff") }
        set { UserDefaults.standard.set(!newValue, forKey: "pushOff") }
    }
}
