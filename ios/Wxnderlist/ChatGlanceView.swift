import SwiftUI
import WxCore

/// What's new in a list's chat while it's closed (WxCore's `ChatGlance`): whose face, their words for a
/// few seconds, and how many you haven't read. Where the chat opens beside its list: on an iPad a pill beside
/// the list's people, on an open folding iPhone a glass bubble over the add field, which shrinks to its right
/// end. A tap opens the chat. (Elsewhere the chat's own button grows: FloatingChatLayer.)
struct ChatGlanceView: View {
    @CurrentSession var session
    let listID: String
    let glance: ChatGlance
    let swatch: Swatch
    /// Beside the people (an iPad), with this much room; nil: over the add field.
    var pill: CGFloat?

    var body: some View {
        let who = session.member(glance.userID)
        let says = glance.isStatus || glance.words == nil ? who.spoken + (glance.words.map { ": " + $0 } ?? "") : "\(who.spoken): \(glance.words!)"
        Button { session.openChat(listID) } label: {
            if let pill { small(room: pill) } else { bubble(who) }
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(glance.unread > 0 ? "\(says). \(glance.unread) unread. Open the chat" : "\(says). Open the chat")
        .accessibilityIdentifier("chat-glance")
        .measured("chat-glance", global: true)
    }

    private var count: String { glance.unread > 99 ? "99+" : "\(glance.unread)" }

    private func face(_ size: CGFloat) -> some View {
        AvatarView(userID: glance.userID, size: size, initialSize: size * 0.4, initialWeight: .semibold,
                   agentStatus: glance.liveUntil == nil ? nil : .working, agentTask: listID, agentLiveUntil: glance.liveUntil)
    }

    private func bubble(_ who: MemberName) -> some View {
        HStack(spacing: glance.words == nil ? 8 : 10) {
            face(D.bubbleAvatar)
            if let words = glance.words {
                VStack(alignment: .leading, spacing: 0) {
                    Text(words)
                        .font(DetailFont.font(D.bubbleText))
                        .foregroundStyle(glance.isStatus ? swatch.fgSecondary : swatch.fgPrimary)
                    who.text(ownerColor: swatch.fgTertiary)
                        .font(DetailFont.font(D.commentMeta, .regular, .caption1))
                        .foregroundStyle(swatch.fgSecondary)
                }
                .lineLimit(1)
                // One height whatever the text size.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .transition(.opacity)
                Spacer(minLength: 0)
            }
            if glance.unread > 0 {
                Text(count)
                    .font(.system(size: D.bubbleText, weight: .bold)).monospacedDigit()
                    .foregroundStyle(swatch.onSolid)
                    .padding(.horizontal, 12)
                    .frame(minWidth: D.bubbleBadge, minHeight: D.bubbleBadge)
                    .background(Capsule().fill(swatch.solidBase))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, glance.unread > 0 ? 7 : 9)
        .frame(height: D.bubbleHeight)
        .contentShape(Capsule())
        .navGlass(Capsule(), swatch: swatch)
    }

    /// The Mac's: 32 high, its words only with room for a few.
    private func small(room: CGFloat) -> some View {
        let font = UIFont.systemFont(ofSize: 15)
        let left = room - 12 - 20 - 8 - (glance.unread > 0 ? 40 : 0)
        return HStack(spacing: 8) {
            face(20)
            if let words = glance.words, room >= 150 {
                Text(words)
                    .font(Font(font))
                    .frame(width: min(ceil((words as NSString).size(withAttributes: [.font: font]).width) + 1, left), alignment: .leading)
                    .foregroundStyle(glance.isStatus ? swatch.fgSecondary : swatch.fgPrimary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            if glance.unread > 0 {
                Text(count)
                    .font(.system(size: 13, weight: .bold)).monospacedDigit()
                    .foregroundStyle(swatch.onSolid)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Capsule().fill(swatch.solidBase))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(Capsule().fill(swatch.bgRaised))
        .contentShape(Capsule())
    }
}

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
