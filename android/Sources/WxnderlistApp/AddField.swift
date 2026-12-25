import SwiftUI
#if SKIP
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
#endif

/// A one-line field that adds what's typed (`Skip/WxAddField.kt`): the keyboard's ✓ adds it and
/// keeps the keyboard up for the next one, as on the iPhone.
struct AddField: View {
    let placeholder: String
    /// Text, placeholder and caret colours, as the theme writes them.
    let colors: [String]
    let add: (String) -> Void

    var body: some View {
        #if os(Android)
        ComposeView {
            AddFieldComposer(placeholder: placeholder, palette: colors.joined(separator: "|"), add: add)
        }
        #else
        TextField(placeholder, text: .constant(""))
        #endif
    }
}

#if SKIP
struct AddFieldComposer: ContentComposer {
    let placeholder: String
    let palette: String
    let add: (String) -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(placeholder: String, palette: String, add: @escaping (String) -> Void) {
        self.placeholder = placeholder
        self.palette = palette
        self.add = add
    }

    @Composable func Compose(context: ComposeContext) {
        WxAddField(placeholder, palette, add, context.modifier.fillMaxWidth())
    }
}
#endif

extension View {
    /// The keyboard's ✓ does `action`. Android's keyboards run `onSubmit` only for a field with a
    /// label: without one, ✓ just hides the keyboard.
    func submits(_ action: @escaping () -> Void) -> some View {
        submitLabel(.done).onSubmit(action)
    }
}
