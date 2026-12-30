import SwiftUI
import UIKit
import WxCore

// Our own icons (WxIcon): SVGs drawn 20 by 20, in the text colour. The views still name SF Symbols; where we
// have no drawing for one they show Apple's symbol, as before.

/// The three sizes an icon is drawn at, the whole box (the shape in it is about 14 of 20). Only a picture that
/// stands for something missing (an empty list, a file with no preview) has a size of its own.
extension CGFloat {
    /// In rows, menus, bars and buttons, beside 17 point words.
    nonisolated static let icon: CGFloat = 24
    /// In pills, chips and small round buttons, beside 15 point words.
    nonisolated static let iconSmall: CGFloat = 20
    /// Beside counts, dates and footnotes.
    nonisolated static let iconMeta: CGFloat = 16
}

extension Image {
    /// The drawing for an SF Symbol name (24, `CGFloat.icon`), or Apple's symbol. An image and not a sized view, as
    /// menus and labels show an image at its own size.
    nonisolated init(icon symbol: String) {
        if WxIcon.asset(symbol) != nil, let image = UIImage.icon(symbol) { self.init(uiImage: image) } else { self.init(systemName: symbol) }
    }
}

extension UIImage {
    /// The drawing at 24, in the tint around it, or Apple's symbol.
    nonisolated static func icon(_ symbol: String) -> UIImage? {
        guard let drawn = WxIcon.asset(symbol).flatMap({ UIImage(named: $0) }) else { return UIImage(systemName: symbol) }
        let size = CGSize(width: CGFloat.icon, height: CGFloat.icon)
        let format = UIGraphicsImageRendererFormat.preferred()
        let key = "\(symbol) \(format.scale)" as NSString
        if let kept = keptIcons.object(forKey: key) { return kept }
        let icon = UIGraphicsImageRenderer(size: size, format: format).image { _ in drawn.draw(in: CGRect(origin: .zero, size: size)) }
            .withRenderingMode(.alwaysTemplate)
        keptIcons.setObject(icon, forKey: key)
        return icon
    }

    /// Those drawn already: a row's menu asks for its icons each time the row is drawn. They have one size and take
    /// the tint around them, so only the screen's scale makes another picture. (NSCache is safe from any thread.)
    nonisolated(unsafe) private static let keptIcons: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()
}

/// The drawing for an SF Symbol name at a size of its own, `size` points square. Apple's symbol, where we have
/// no drawing, is drawn at the text size that gives about the same size (24 square: 16 points), in the same box.
struct WxImage: View {
    let symbol: String
    var size: CGFloat = .icon
    var smartList = false

    init(_ symbol: String, size: CGFloat = .icon, smartList: Bool = false) {
        self.symbol = symbol
        self.size = size
        self.smartList = smartList
    }

    var body: some View {
        if let asset = smartList ? WxIcon.smartListAsset(symbol) : WxIcon.asset(symbol, side: size) {
            Image(asset).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: symbol).font(.system(size: size / 1.5)).frame(width: size, height: size)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    nonisolated init(_ title: LocalizedStringKey, icon: String) {
        self.init { Text(title) } icon: { Image(icon: icon) }
    }

    @_disfavoredOverload
    nonisolated init<S: StringProtocol>(_ title: S, icon: String) {
        self.init { Text(title) } icon: { Image(icon: icon) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ title: LocalizedStringKey, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, icon: icon) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, icon: icon) }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    init(_ title: LocalizedStringKey, icon: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(title, icon: icon) }
    }
}

extension ContentUnavailableView where Label == SwiftUI.Label<Text, WxImage>, Description == EmptyView, Actions == EmptyView {
    /// As Apple's, with the drawing at 32: larger, its lines get heavy.
    init(_ title: LocalizedStringKey, icon: String) {
        self.init { SwiftUI.Label { Text(title) } icon: { WxImage(icon, size: 32) } }
    }
}
