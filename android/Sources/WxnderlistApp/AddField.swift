import SwiftUI
import WxCore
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
    /// Each new `puts`: the field shows `put` (a date's words taken out, a "/" command chosen).
    let put: String
    let puts: Int
    let changed: (String) -> Void
    /// Answers what the field shows after.
    let add: (String) -> String

    var body: some View {
        #if os(Android)
        ComposeView {
            AddFieldComposer(placeholder: placeholder, palette: colors.joined(separator: "|"), put: put, puts: puts, changed: changed, add: add)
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
    let put: String
    let puts: Int
    let changed: (String) -> Void
    let add: (String) -> String

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(placeholder: String, palette: String, put: String, puts: Int, changed: @escaping (String) -> Void, add: @escaping (String) -> String) {
        self.placeholder = placeholder
        self.palette = palette
        self.put = put
        self.puts = puts
        self.changed = changed
        self.add = add
    }

    @Composable func Compose(context: ComposeContext) {
        WxAddField(placeholder, palette, put, puts, changed, add, context.modifier.fillMaxWidth())
    }
}
#endif

/// Where a comment is written (`Skip/WxAddField.kt`).
struct CommentTextField: View {
    let placeholder: String
    /// Text, placeholder and caret colours, as the theme writes them.
    let colors: [String]
    /// Each new `puts`: the field shows `put`, the caret at `at` (in UTF-16).
    let put: String
    let at: Int
    let puts: Int
    /// The words, and where the caret is (in UTF-16).
    let changed: (String, Int) -> Void

    var body: some View {
        #if os(Android)
        ComposeView { CommentFieldComposer(placeholder: placeholder, palette: colors.joined(separator: "|"), put: put, at: at, puts: puts, changed: changed) }
        #else
        TextField(placeholder, text: .constant(""))
        #endif
    }
}

#if SKIP
struct CommentFieldComposer: ContentComposer {
    let placeholder: String
    let palette: String
    let put: String
    let at: Int
    let puts: Int
    let changed: (String, Int) -> Void

    init(placeholder: String, palette: String, put: String, at: Int, puts: Int, changed: @escaping (String, Int) -> Void) {
        self.placeholder = placeholder
        self.palette = palette
        self.put = put
        self.at = at
        self.puts = puts
        self.changed = changed
    }

    @Composable func Compose(context: ComposeContext) {
        WxCommentField(placeholder, palette, put, at, puts, changed, context.modifier.fillMaxWidth())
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

/// "Add a to-do…" at the bottom of a list, a capsule as on the iPhone. Over it, once something's typed,
/// the date read from the words, the star and who it's for, and a … with every choice (WxCore AddChoices);
/// or the "/" choices (AddSlash). What's typed is its own, so a key redraws only it, not the list.
struct AddTaskField: View {
    let session: Session
    let place: Place
    @State var typed = ""
    @State var choices = AddChoices()
    @State var put = ""
    @State var puts = 0
    /// What ✓ does with what's typed: a to-do, or a message in the list's chat.
    @State var mode = ListChat.AddMode.auto

    var listID: String? { if case .list(let id) = place { id } else { nil } }
    var smartDates: Bool { (try? session.store.setting("smart_dates")) != "false" }

    /// Who a message typed here can name; nil: it's a to-do.
    var messageNames: [String]? {
        guard mode != .auto || typed.contains("@"), let listID, session.hasChat(listID) else { return nil }
        let names = (try? session.store.mentionNames(inList: listID, me: session.me)) ?? []
        return ListChat.isMessage(typed, mode: mode, names: names) ? names : nil
    }

    var body: some View {
        let _ = session.version
        let colors = session.colors
        let isMessage = messageNames != nil
        // A page or a link has no date, star or person to choose.
        let isTodo = !isMessage && MixedAdd.parse(typed, dates: .tapped(nil)).kind == .todo
        let languages = session.store.dateLanguages()
        let slash = listID == nil || isMessage ? nil : AddSlash.matching(typed)
        let chips = isTodo && slash == nil ? choices.chips(for: typed, smartDates: smartDates, canAssign: listID != nil, languages: languages) : []
        let more = isTodo && slash == nil ? choices.menu(for: typed, smartDates: smartDates, canAssign: listID != nil, languages: languages) : []
        VStack(alignment: .leading, spacing: 0) {
            // A stack that's always here: Skip knows a stack's views by their place, so if the chips came
            // and went beside the field, the field would be made again and lose the keyboard.
            VStack(alignment: .leading, spacing: 0) {
                if let slash { slashList(slash).padding(.bottom, 8) }
                names.padding(.bottom, 8)
                if !more.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(chips, id: \.id) { chip($0) }
                            moreMenu(more)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
            HStack(spacing: 10) {
                if let listID {
                    Menu {
                        if isMessage {
                            Button("To-Do") { mode = mode == .message ? .auto : .toDo }
                        } else if session.hasChat(listID) {
                            Button("Chat") { writeToChat(listID) }
                        }
                        Button("Page") { show("/page " + (typed.hasPrefix("/page ") ? String(typed.dropFirst(6)) : typed)) }
                        FilePickButtons(target: "list:" + listID)
                    } label: {
                        WxImage(isMessage ? "bubble.left" : "plus", size: 24).foregroundStyle(Color(css: isMessage ? colors.buttons : colors.fgSecondary)).frame(width: 28, height: 44)
                    }
                    .accessibilityLabel(Text(isMessage ? "This is a message" : "Add a photo, scan or file"))
                } else {
                    WxImage("plus", size: 24).foregroundStyle(Color(css: colors.fgSecondary)).frame(width: 28, height: 44)
                }
                AddField(placeholder: isMessage ? "Message \(session.title(place))…" : listID != nil ? "Add a to-do, page, link, or file" : "Add a to-do…",
                         colors: [colors.fgPrimary, colors.fgTertiary, colors.solidBase], put: put, puts: puts,
                         changed: { typed = $0; mode = ListChat.mode(mode, typed: $0) }, add: { add($0) })
                    // The list's open chat makes room meanwhile.
                    .onKeyboardFocus { session.chat.isAdding = $0 }
            }
            .padding(.leading, 12).padding(.trailing, 14)
            .frame(height: 50)
            .background(Capsule().fill(Color(css: colors.bgRaised)))
            .overlay(Capsule().stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.08), radius: 8, y: 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .onAppear { takeKeyboard() }
        .onChange(of: session.wantsAdd) { _, _ in takeKeyboard() }
    }

    /// The keyboard, when Add a To-Do (a widget, Quick Settings) opened this list. Once.
    func takeKeyboard() {
        guard let listID, session.wantsAdd == listID else { return }
        session.wantsAdd = nil
        show(typed)
    }

    /// Puts `text` in the field, the caret after it.
    func show(_ text: String) {
        typed = text
        put = text
        puts += 1
    }

    /// ✓: the first "/" choice while they show, else adds what's typed. Answers what the field shows after.
    func add(_ text: String) -> String {
        if let listID, messageNames != nil { return send(text, to: listID) }
        if listID != nil, let slash = AddSlash.matching(text) {
            guard let first = slash.first else { return text }
            typed = first.typed
            choose(first)
            return first.typed
        }
        let done = choices.submit(text, smartDates: smartDates, languages: session.store.dateLanguages())
        session.add(done.text, to: place, dates: .tapped(done.dates), starred: choices.starred, assigneeID: choices.assigneeID)
        choices = AddChoices()
        typed = ""
        return ""
    }

    /// + ▸ Chat: what's typed next is a message. With nobody else on the list, the chat itself: there you can add someone.
    func writeToChat(_ listID: String) {
        guard session.people(inList: listID).contains(where: { $0 != session.me }) else { return session.openChat(listID) }
        mode = .message
        show(typed)
    }

    /// Sends what's typed to the list's chat. You stay in the list, and see it on its way there.
    func send(_ text: String, to listID: String) -> String {
        guard let words = CommentDraft.toSend(text) else { return text }
        session.chat.sent = ChatGlance.Line(userID: session.me, words: session.store.chatLine(words), at: Date())
        session.sendMessage(words, to: listID)
        mode = .auto
        choices = AddChoices()
        typed = ""
        return ""
    }

    /// Who an "@…" at the start could be: with a name there, it's a message.
    @ViewBuilder var names: some View {
        if let listID, mode != .toDo, let typing = Mention.typing(typed, caret: typed.count), typing.start == 0 || messageNames != nil, session.hasChat(listID) {
            let all = (try? session.store.mentionNames(inList: listID, me: session.me)) ?? []
            let offers = Mention.offers(typing.query, names: all).map { all[$0] }
            if !offers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(offers, id: \.self) { name in
                            Button { show(Mention.write(name, in: typed, at: typing).text) } label: {
                                Text("@" + name).font(.subheadline).fontWeight(.medium).foregroundStyle(Color(css: session.colors.onButtons))
                                    .padding(.horizontal, 16).frame(height: 32)
                                    .background(Capsule().fill(Color(css: session.colors.buttons)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Mention \(name)"))
                        }
                    }
                }
            }
        }
    }

    func choose(_ choice: AddSlash) {
        guard let listID else { return }
        switch choice {
        case .todo, .page: break
        case .photo: FilePick.open(.photos, for: "list:" + listID)
        case .camera: FilePick.open(.camera, for: "list:" + listID)
        case .scan: FilePick.open(.scan, for: "list:" + listID)
        case .file: FilePick.open(.files, for: "list:" + listID)
        }
    }

    func slashList(_ items: [AddSlash]) -> some View {
        let colors = session.colors
        return VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty { Text("No matches").foregroundStyle(Color(css: colors.fgSecondary)).padding(12) }
            ForEach(items, id: \.rawValue) { item in
                Button { show(item.typed); choose(item) } label: {
                    HStack(spacing: 10) {
                        WxImage(symbol(item), size: 24).foregroundStyle(Color(css: colors.fgSecondary))
                        Text(item.title).foregroundStyle(Color(css: colors.fgPrimary))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                }
                .buttonStyle(.plain)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(css: colors.bgRaised)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
    }

    func symbol(_ choice: AddSlash) -> String {
        switch choice {
        case .todo: "checkmark.circle"
        case .page: "doc.text"
        case .photo: "photo.on.rectangle"
        case .camera: "camera"
        case .scan: "doc.viewfinder"
        case .file: "folder"
        }
    }

    // MARK: Chips

    func person(_ id: String) -> String { id == session.me ? "Me" : session.name(id) }

    func tap(_ chip: AddChoices.Chip) {
        let text = choices.tap(chip, text: typed)
        if text != typed { show(text) }
    }

    /// A chosen one is filled; tapping it takes it off.
    @ViewBuilder func chip(_ chip: AddChoices.Chip) -> some View {
        switch chip {
        case .date(let s, _):
            Button { tap(chip) } label: { look("checkmark", s.label) }.buttonStyle(.plain)
                .accessibilityLabel(Text("Don't use the date \(s.label)"))
        case .star:
            Button { tap(chip) } label: { look("star.fill", "Starred") }.buttonStyle(.plain)
                .accessibilityLabel(Text("Don't star it"))
        case .assign(let who):
            Menu { people(who) } label: { look("person.crop.circle.fill", who.map(person) ?? "Assign") }
        }
    }

    func look(_ symbol: String, _ words: String) -> some View {
        let ink = Color(css: session.colors.onButtons)
        return HStack(spacing: 6) {
            WxImage(symbol, size: 16).foregroundStyle(ink)
            Text(words).font(.subheadline).fontWeight(.medium).foregroundStyle(ink).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Capsule().fill(Color(css: session.colors.buttons)))
    }

    func moreMenu(_ all: [AddChoices.Chip]) -> some View {
        Menu {
            ForEach(all, id: \.id) { chip in
                switch chip {
                case .date(let s, let set): Button(set ? "Remove Date (\(s.label))" : s.label) { tap(chip) }
                case .star(let on): Button(on ? "Unstar" : "Star") { tap(chip) }
                case .assign(let who): Menu("Assign To") { people(who) }
                }
            }
        } label: {
            WxImage("ellipsis", size: 20).foregroundStyle(Color(css: session.colors.fgPrimary))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(css: session.colors.bgRaised)))
                .overlay(Circle().stroke(Color(css: session.colors.borderSubtle), lineWidth: 0.5))
        }
        .accessibilityLabel(Text("More choices"))
    }

    @ViewBuilder func people(_ who: String?) -> some View {
        let all = listID.map { [session.me] + session.people(inList: $0).filter { $0 != session.me } } ?? []
        ForEach(all, id: \.self) { id in
            Button((who == id ? "✓ " : "") + person(id)) { choices.assigneeID = id }
        }
        if who != nil { Button("No One") { choices.assigneeID = nil } }
    }
}
