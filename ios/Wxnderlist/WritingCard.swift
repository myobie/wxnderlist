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

/// Done, at the end of the row an iPad's keyboard has over its keys: puts the keyboard away.
@MainActor enum KeyboardDone {
    static func button() -> UIBarButtonItem {
        let done = UIBarButtonItem(primaryAction: UIAction(title: String(localized: "Done")) { _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
        done.accessibilityIdentifier = "keyboard-done"
        return done
    }

    /// Gives it to the field being written in, which SwiftUI made (a title's, a comment's).
    static func addToField() {
        // After this pass: the field has the keyboard by then.
        DispatchQueue.main.async {
            UIResponder.found = nil
            UIApplication.shared.sendAction(#selector(UIResponder.wxFound), to: nil, from: nil, for: nil)
            guard let field = UIResponder.found, field is UITextInput, !(field is PageTextView) else { return }
            field.inputAssistantItem.trailingBarButtonGroups = [UIBarButtonItemGroup(barButtonItems: [button()], representativeItem: nil)]
            field.reloadInputViews()
        }
    }
}

private extension UIResponder {
    /// Who answers `wxFound`: the first responder.
    static weak var found: UIResponder?
    @objc func wxFound() { Self.found = self }
}
