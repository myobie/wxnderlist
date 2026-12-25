import SwiftUI
#if os(Android)
import SkipSwiftUI
import SkipUI

extension SkipSwiftUI.View {
    /// Screens slide in and out, as on the iPhone. Skip's own also fades both screens, so they show
    /// through each other halfway.
    func slidingScreens() -> some SkipSwiftUI.View {
        navigationStackTransitions { _ in
            SkipUI.NavDisplayTransitionOptions(transition: .slideIn, popTransition: .slideOut, predictivePopTransition: .slideOut)
        }
    }
}
#else
extension View {
    func slidingScreens() -> some View { self }
}
#endif
