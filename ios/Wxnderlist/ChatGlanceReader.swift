import SwiftUI
import WxCore

/// Reads the list's glance now, and again when it changes by itself.
struct ChatGlanceReader<Content: View>: View {
    @CurrentSession var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let listID: String
    /// What's in it moves by itself when the glance changes.
    var moves = true
    @ViewBuilder let content: (ChatGlance?) -> Content
    /// When it was last read for the time alone.
    @State private var now = Date()

    var body: some View {
        let _ = session.version
        let glance = session.chat.glance(listID, store: session.store, now: max(now, Date()))
        content(glance)
            // One short, eased movement; a fade with Reduce Motion.
            .animation(!moves ? nil : reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.25), value: glance)
            .task(id: glance?.changesAt) {
                guard let at = glance?.changesAt else { return }
                try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow) + 0.02))
                if !Task.isCancelled { now = Date() }
            }
    }
}
