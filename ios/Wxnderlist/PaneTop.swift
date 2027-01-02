import SwiftUI
import WxCore

/// The Home screen's top: on an iPhone the system's search field and bar, on an iPad its own (PaneTop),
/// with search in the command bar, as on the Mac.
struct HomeTop: ViewModifier {
    @CurrentSession var session
    let pane: Bool
    let title: String
    let hide: () -> Void

    func body(content: Content) -> some View {
        @Bindable var session = session
        if pane {
            content
                .safeAreaInset(edge: .top, spacing: 0) { PaneTop(title: title, hide: hide) }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HStack(spacing: 0) {
                        FolderActions(footer: true).environment(\.homePane, true)
                        Spacer(minLength: 0)
                        // Where the Mac's ⌘K is.
                        Button { session.showCommandBar = true } label: { Image(icon: "magnifyingglass").modifier(PaneButton()) }
                            .accessibilityLabel("Search and commands")
                    }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(session.swatch.fgSecondary)
                        .buttonStyle(.plain)
                        .padding(.leading, PadPanes.rowInset)
                        .padding(.trailing, PadPanes.rowTint)
                        .padding(.vertical, 4)
                        .background(session.swatch.bgBase)
                }
                .toolbar(.hidden, for: .navigationBar)
                // Searching when the phone was opened (or the window made wider): the command bar takes over what's typed.
                .onAppear {
                    guard !session.searchQuery.isEmpty else { return }
                    session.commandQuery.text = session.searchQuery
                    session.searchQuery = ""
                    session.searchingLists = false
                    Task { session.showCommandBar = true }
                }
        } else {
            content
                .searchable(text: $session.searchQuery, isPresented: $session.searchingLists, prompt: "Search or type a command")
                .safeAreaInset(edge: .bottom, spacing: 0) { HomeOffers() }
                .background(SearchFieldFont(design: session.swatch.appearance.font.design))
                .barTitleWhenScrolled(title)
        }
    }
}

/// What's typed in the lists' search field could mean a pill: taken, the search opens with it.
private struct HomeOffers: View {
    @CurrentSession var session
    @Environment(\.hasStrip) private var hasStrip

    var body: some View {
        let _ = session.version
        let text = session.searchQuery
        if text.contains(where: { !$0.isWhitespace }), !text.hasPrefix(">") {
            let offers = QueryWords(session.store).suggestions(text, in: ItemQuery())
            if !offers.isEmpty {
                QueryOffers(offers: offers) { offer in
                    var edit = QueryEdit(.search)
                    edit.change { $0.type(text); $0.take(offer) }
                    session.open(search: edit, typing: true)
                }
                // Level with the system's search field.
                .padding(.leading, 11)
                .padding(.vertical, 6)
                // Beside a folding phone's strip the field lies over the screen's end, and isn't counted in it.
                .padding(.bottom, hasStrip ? 52 : 0)
            }
        }
    }
}

/// Over an iPad's lists, as the Mac's: your picture and name and the buttons, level with the list's name
/// beside them. They stay put over the rows.
struct PaneTop: View {
    @CurrentSession var session
    let title: String
    let hide: () -> Void
    @State private var windowButtons = PadPanes.WindowButtons()
    /// Up to the middle of the window's buttons (less than 0), with the rows after it.
    private var raised: CGFloat { windowButtons.width > 0 ? windowButtons.centre - PadPanes.titleRow / 2 : 0 }

    var body: some View {
        let _ = session.version
        let swatch = session.swatch
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if windowButtons.width == 0 { person }
                Spacer(minLength: 0)
                ActivityButton().modifier(PaneButton())
                Button(action: hide) { Image(icon: "sidebar.left") }
                    .accessibilityLabel("Hide Lists")
                    .modifier(PaneButton())
            }
            .foregroundStyle(swatch.buttons)
            .buttonStyle(.plain)
            .frame(height: PadPanes.titleRow)
            .padding(.leading, PadPanes.avatarInset)
            .padding(.trailing, PadPanes.rowTint)
            // In a window of its own, beside its close and resize buttons and level with them; you're on the next line.
            .padding(.leading, windowButtons.width)
            .offset(y: raised)
            .onGeometryChange(for: PadPanes.WindowButtons.self) { .init(corner: $0.containerCornerInsets.topLeading) } action: { windowButtons = $0 }
            .padding(.bottom, raised)
            .padding(.top, PadPanes.titleTop)
            if windowButtons.width > 0 {
                person
                    .foregroundStyle(swatch.buttons)
                    .buttonStyle(.plain)
                    .frame(height: 40)
                    .padding(.leading, PadPanes.avatarInset)
                    .padding(.trailing, PadPanes.rowTint)
            }
            Color.clear.frame(height: 8)
        }
        .background(swatch.bgBase)
    }

    /// Your picture and name (they open Settings), and beside them Syncing, Offline, or the server limiting, as the Mac's.
    @ViewBuilder private var person: some View {
        let swatch = session.swatch
        HStack(spacing: PadPanes.avatarGap) {
            Button { session.showSettings = true } label: {
                HStack(spacing: PadPanes.avatarGap) {
                    AvatarView(userID: session.me, size: PadPanes.avatar)
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(swatch.fgPrimary).lineLimit(1)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Settings")
            .accessibilityValue(title)
            if let sync = session.syncIndicator { SyncIndicatorView(indicator: sync, color: swatch.fgSecondary) }
        }
    }
}

/// A 40 point place to tap around a button's icon.
struct PaneButton: ViewModifier {
    func body(content: Content) -> some View { content.frame(width: Self.size, height: Self.size).contentShape(Rectangle()) }
    static let size: CGFloat = 40
}

/// The bell, filled while there's activity you haven't seen.
struct ActivityButton: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        let unread = (try? session.store.unreadActivityCount()) ?? 0
        Button { session.showActivity = true } label: {
            Image(icon: unread > 0 ? "bell.badge.fill" : "bell")
                .foregroundStyle(unread > 0 ? session.swatch.solidBase : session.swatch.buttons)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unread > 0 ? "Activity, \(unread) new" : "Activity")
    }
}

/// A row's icon and words in an iPad's pane: every icon (or emoji) in one column.
struct PaneRowLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: PadPanes.rowIconGap) {
            configuration.icon.frame(width: PadPanes.rowIcon)
            configuration.title
        }
    }
}

/// A group's heading in an iPad's pane starts where the rows' icons do.
struct PaneHeading: ViewModifier {
    let pane: Bool
    func body(content: Content) -> some View {
        // A sidebar's header keeps the system's 16 whatever insets it's given.
        content.padding(.leading, pane ? PadPanes.rowInset - 16 : 0)
    }
}

extension EnvironmentValues {
    /// The room a narrow iPad window's close and resize buttons take at its top (0: it has none there).
    @Entry var windowButtons: CGFloat = 0
}

/// A narrow iPad window looks like an iPhone, whose titles would start under the window's own buttons.
struct WindowButtons: ViewModifier {
    @State private var room: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.windowButtons, room)
            .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.topLeading.height } action: {
                if UIDevice.current.userInterfaceIdiom == .pad { room = min($0, PadPanes.WindowButtons.room) }
            }
    }
}

/// The title starts below the window's buttons, as in a Mac's window: a list's under all their room,
/// a to-do's right at their bottom edge (its own room above the title is enough).
struct BelowWindowButtons: ViewModifier {
    @Environment(\.windowButtons) private var room
    let todo: Bool

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: max(0, room - (todo ? PadPanes.WindowButtons.under : 0))) }
    }
}

extension PadPanes.WindowButtons {
    init(corner: CGSize) {
        // Only an iPad's window has them: an iPhone's corner is rounder than they are wide.
        guard UIDevice.current.userInterfaceIdiom == .pad else { self.init(); return }
        self.init(width: corner.width, height: corner.height)
    }
}
