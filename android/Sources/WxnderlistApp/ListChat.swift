import SkipFuse
import SwiftUI
import WxCore
#if SKIP
import androidx.compose.runtime.Composable
#endif

/// The other people on a list, with its chat's bubble or how many messages you haven't read, in the list's bar. Tapped or pulled down
/// it grows into the chat, which floats over the list (`Skip/WxFloatingChat.kt` draws both; WxCore's `FloatingChat` says where
/// everything is). With nobody else on the list it's empty: the chat is in the add field's + menu.
struct ListChatButton: View {
    let session: Session
    let listID: String

    var body: some View {
        let _ = session.version
        let chat = session.chat
        let colors = session.colors
        let last = session.chatPane(listID)?.messages.last?.id ?? ""
        // What's seen: the chat is open, in front, and has something you hadn't read.
        let reads = chat.open == listID && session.isInFront(listID) && session.unreadMessages(listID) > 0
        let changes = ListChatSpec.changesAt(session, listID)
        Group {
            #if os(Android)
            ComposeView {
                ListChatComposer(list: listID, card: ListChatSpec.card(session, listID), messages: session.chatMessages(listID), box: ListChatSpec.box(session, listID),
                                 palette: ListChatSpec.palette(session), sizes: ListChatSpec.sizes(wide: session.beside, dark: colors.dark), shapes: TaskRowSpec.shapes,
                                 ask: { ListChatSpec.ask(session, listID, $0) })
            }
            #else
            Text(listID)
            #endif
        }
        .task(id: reads ? last : "") {
            if reads { let id = listID; session.perform { try await $0.markChatRead(list: id) } }
        }
        .task(id: changes) {
            guard let changes else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0, changes.timeIntervalSinceNow) * 1_000_000_000) + 20_000_000)
            if !Task.isCancelled { chat.later += 1 }
        }
        // Your agents: what "@" offers, and when one that hasn't picked something up was last seen.
        .task(id: chat.open) { if chat.open == listID { await session.loadOwnAgents() } }
    }
}

extension Session {
    /// The messages as the Kotlin reads them: written again when something in the store changes, not for every key.
    func chatMessages(_ listID: String) -> String {
        _ = (version, ownAgents)
        return once("chat messages \(listID) \(ownAgents?.count ?? -1) \(colors.dark)") { ListChatSpec.messages(self, listID) }
    }
}

extension View {
    /// Where a list's page is on the screen ("pane"), or the bar at its bottom ("bar"), for its chat over it.
    func chatPlace(_ listID: String?, _ what: String) -> some View {
        #if os(Android)
        return composeModifier { ChatPlaceModifier(list: listID ?? "", what: what) }
        #else
        return self
        #endif
    }

    /// What the chat's box asks for over the lists: adding an agent, making one, or starting one.
    func chatAsks(_ session: Session) -> some View { modifier(ChatAsks(session: session)) }
}

struct ChatAsks: ViewModifier {
    let session: Session

    func body(content: Content) -> some View {
        let chat = session.chat
        content
            .asksToAddAgent(Binding(get: { chat.asking }, set: { chat.asking = $0 })) { ask in
                guard let listID = chat.open else { return }
                Task {
                    do {
                        try await session.engine.addAgent(ask)
                        if case .mention(let typing) = ask.then { ListChatSpec.mention(session, listID, ask.name, typing) }
                    } catch { session.showToast(.problem(UserFacingError.words(for: error))) }
                    await session.coordinator.nudge()
                }
            }
            .sheet(isPresented: Binding(get: { chat.making != nil }, set: { if !$0 { chat.making = nil; Task { await session.loadOwnAgents() } } })) {
                if let making = chat.making { NavigationStack { AddAgentScreen(session: session, addingTo: making) } }
            }
            .sheet(isPresented: Binding(get: { chat.starting != nil }, set: { if !$0 { chat.starting = nil; Task { await session.loadOwnAgents() } } })) {
                if let id = chat.starting { NavigationStack { AgentScreen(session: session, agentID: id) } }
            }
    }
}

#if SKIP
struct ListChatComposer: ContentComposer {
    let list: String
    let card: String
    let messages: String
    let box: String
    let palette: String
    let sizes: String
    let shapes: String
    let ask: (String) -> String

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(list: String, card: String, messages: String, box: String, palette: String, sizes: String, shapes: String, ask: @escaping (String) -> String) {
        self.list = list
        self.card = card
        self.messages = messages
        self.box = box
        self.palette = palette
        self.sizes = sizes
        self.shapes = shapes
        self.ask = ask
    }

    @Composable func Compose(context: ComposeContext) {
        WxChatButton(list, card, messages, box, palette, sizes, shapes, ask, context.modifier)
    }
}

struct ChatPlaceModifier: ContentModifier {
    let list: String
    let what: String

    func modify(view: any View) -> any View {
        view.composeModifier { m in m.wxChatPlace(list, what) }
    }
}
#endif
