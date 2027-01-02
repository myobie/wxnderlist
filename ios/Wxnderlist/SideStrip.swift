import SwiftUI
import WxCore

/// A folding iPhone's strip, beside the screen: the clock is in it, and under that the system puts a bar's buttons. There's one
/// when it's folded, and open when it's wider than tall.
extension EnvironmentValues {
    var hasStrip: Bool {
        if #available(iOS 27.1, *) { toolbarVerticalEdge != nil } else { false }
    }
}

extension View {
    /// Back and ⋯ in the strip, where there is one; else no bar (they're at the bottom then). `back` nil: nothing to go back to.
    /// `empty`: the bar stays, with nothing in it, so what's under it doesn't move.
    func stripBar<More: View>(_ strip: Bool, empty: Bool = false, back: (label: String, run: () -> Void)?, @ViewBuilder more: @escaping () -> More) -> some View {
        toolbar {
            if strip, !empty, let back {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: back.run) { Label("Back", icon: "chevron.backward") }.tint(.primary).accessibilityLabel(back.label)
                }
            }
            if strip, !empty, #available(iOS 27.0, *) { ToolbarOverflowMenu(content: more) }
        }
        .toolbar(strip ? .visible : .hidden, for: .navigationBar)
    }
}

extension ToolbarContent {
    /// In the strip where there is one, also when what it draws isn't a plain symbol.
    @ToolbarContentBuilder func inStrip() -> some ToolbarContent {
        if #available(iOS 27.1, *) { axisBehavior(.verticalPreferred) } else { self }
    }
}
