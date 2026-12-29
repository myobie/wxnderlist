import SwiftUI
import WxCore
#if SKIP
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
#endif

/// Words with links, bold, italic and code in them (`Skip/WxRichText.kt`): a comment, or a row's
/// title with its tags to tap.
struct RichText: View {
    let session: Session
    let spans: [CommentText.Span]
    var look = "comment"

    /// A comment's words, read as on every client (WxCore CommentText).
    init(session: Session, comment: String) {
        self.session = session
        spans = CommentText.spans(comment)
    }

    /// A row's title: its tags in the links' colour; tapped, one shows every to-do with it.
    init(session: Session, title: String, struck: Bool) {
        self.session = session
        look = struck ? "struck" : "title"
        var parts: [CommentText.Span] = []
        let words = title as NSString
        var at = 0
        for found in struck ? [] : QuickAdd.hashtagRanges(in: title) {
            if found.range.location > at { parts.append(CommentText.Span(text: words.substring(with: NSRange(location: at, length: found.range.location - at)))) }
            parts.append(CommentText.Span(text: words.substring(with: found.range), link: "tag:" + found.tag))
            at = NSMaxRange(found.range)
        }
        if at < words.length { parts.append(CommentText.Span(text: words.substring(from: at))) }
        spans = parts
    }

    var body: some View {
        #if os(Android)
        let colors = session.colors
        ComposeView {
            RichTextComposer(spans: spans.map { ($0.bold ? "b" : "") + ($0.italic ? "i" : "") + ($0.code ? "c" : "") + "\u{1F}" + ($0.link ?? "") + "\u{1F}" + $0.text }.joined(separator: "\u{1E}"),
                             look: look, palette: [look == "struck" ? colors.fgTertiary : colors.fgPrimary, colors.link, colors.fillArea].joined(separator: "|"),
                             open: { session.openAddress($0) })
        }
        #else
        Text(spans.map(\.text).joined())
        #endif
    }
}

#if SKIP
struct RichTextComposer: ContentComposer {
    let spans: String
    let look: String
    let palette: String
    let open: (String) -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(spans: String, look: String, palette: String, open: @escaping (String) -> Void) {
        self.spans = spans
        self.look = look
        self.palette = palette
        self.open = open
    }

    @Composable func Compose(context: ComposeContext) {
        WxRichText(spans, look, palette, open, look == "comment" ? context.modifier.fillMaxWidth() : context.modifier)
    }
}
#endif
