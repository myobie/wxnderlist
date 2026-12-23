import SwiftUI
import WxCore

/// What's being written in an iPad's to-do card. While something is, the card is wider, in the middle of
/// the window, with everything around it a little darker.
enum CardWriting {
    case no
    /// Its title or a comment: the card ends above the keyboard.
    case field
    /// Its page: the bar over the keyboard (PageTextView's blockBar) is the card's bottom.
    case page
}

extension EnvironmentValues {
    @Entry var cardWriting: Binding<CardWriting>?
}

/// Where the card is and its colours, for the bar over the keyboard, which UIKit puts in a window of its own.
@MainActor enum WritingCard {
    struct Place: Equatable {
        /// From the window's left and right edges to the card's.
        let left: CGFloat, right: CGFloat
        let ground: Color, area: Color
    }
    /// Nil without a card (an iPhone): the bar has the keyboard's width.
    static var place: Place? { didSet { if place != oldValue { PageTextView.writing?.placeBar() } } }
}

/// What's around the card while you write in it: a tap there stops the writing.
struct WritingScrim: View {
    var body: some View {
        Color.black.opacity(0.2)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            .accessibilityLabel("Stop writing")
            .accessibilityAddTraits(.isButton)
            .transition(.opacity)
    }
}

/// The bar over the keyboard takes only the touches on what's in it.
final class BlockBarView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
