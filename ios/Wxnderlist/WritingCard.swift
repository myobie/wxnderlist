import SwiftUI
import WxCore

extension EnvironmentValues {
    /// Set while something is written in an iPad's to-do card: it's wider then, in the middle of the window,
    /// with everything around it a little darker.
    @Entry var cardWriting: Binding<Bool>?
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
