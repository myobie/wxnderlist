import AppIntents
import SwiftUI
import WidgetKit
import WxCore

/// Widgets for the iPhone and the Mac (this file is in both projects):
/// - Today: what's due today and overdue, with a box to complete each one;
///   on the Lock Screen as a count, a short list, or a line.
/// - List: the same, starting with the Inbox.
///   Editing either one picks what it shows (a smart list or a list) and how it's sorted.
/// - Add a To-Do: one tap opens the app ready to type (plus a Control Center
///   button on the iPhone).
/// They read the snapshot the app writes to the app group (WidgetSnapshot);
/// completing goes through WidgetActions.

struct ToDosEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    /// What's shown: a list's id, or a smart list's (WidgetSnapshot.id). Nil: the Inbox.
    let listID: String?
    /// The widget's Sort By.
    var sort: WidgetSnapshot.Sort = .list

    /// Now, and after midnight from the same snapshot (what's due is worked out again).
    static func timeline(_ listID: String?, _ sort: WidgetSortChoice) -> Timeline<ToDosEntry> {
        // The app reloads widgets when to-dos change.
        let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        let snapshot = WidgetSnapshot.load() ?? .empty
        return Timeline(entries: [ToDosEntry(date: Date(), snapshot: snapshot.on(Store.localDate()), listID: listID, sort: sort.sort),
                                  ToDosEntry(date: tomorrow, snapshot: snapshot.on(Store.localDate(tomorrow)), listID: listID, sort: sort.sort)], policy: .after(tomorrow))
    }
}

/// The box on a row: completes the to-do without opening the app.
struct CompleteTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete To-Do"
    static let isDiscoverable = false

    @Parameter(title: "To-Do") var taskID: String

    init() {}
    init(taskID: String) { self.taskID = taskID }

    func perform() async throws -> some IntentResult {
        await WidgetActions.complete(taskID)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// The account's theme, as the snapshot names it: its colours (light or dark,
/// as the app would draw them now) and font.
struct WidgetLook {
    let colors: ColorSet.Colors
    let design: Font.Design

    init(_ snapshot: WidgetSnapshot, systemDark: Bool) {
        let look = snapshot.look
        colors = look.colors(systemDark: systemDark)
        switch look.font {
        case .rounded: design = .rounded
        case .serif: design = .serif
        case .mono: design = .monospaced
        case .grotesk: design = .default
        }
    }

    /// A role's colour ("#rrggbb" or "rgba(r, g, b, a)").
    static func color(_ css: String) -> Color {
        if css.hasPrefix("#") {
            let c = ColorSystem.M.rgb(css)
            return Color(.sRGB, red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255)
        }
        let parts = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4 else { return .primary }
        return Color(.sRGB, red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, opacity: parts[3])
    }

    var bgBase: Color { Self.color(colors.bgBase) }
    var fgPrimary: Color { Self.color(colors.fgPrimary) }
    var fgSecondary: Color { Self.color(colors.fgSecondary) }
    var buttons: Color { Self.color(colors.buttons) }
    var ribbon: Color { Self.color(colors.ribbon) }
    var fillBase: Color { Self.color(colors.fillBase) }
    var fgDanger: Color { Self.color(colors.fgDanger) }
}

/// The app's checkbox (an open to-do's): a soft rounded square, filled.
struct WidgetCheckbox: View {
    let look: WidgetLook
    var side: CGFloat = 18

    var body: some View {
        RoundedRectangle(cornerRadius: side * 7 / 24, style: .continuous)
            .fill(look.fillBase)
            .frame(width: side, height: side)
    }
}

/// The app's star (a row's), in the ribbon's colour: filled and stroked, with round joins.
struct WidgetStar: View {
    nonisolated struct Star: Shape {
        func path(in r: CGRect) -> Path {
            let s = r.width / 24
            var path = Path()
            path.addLines(RibbonPath.starGrid.map { CGPoint(x: r.minX + $0.0 * s, y: r.minY + $0.1 * s) })
            path.closeSubpath()
            return path
        }
    }

    let look: WidgetLook
    var side: CGFloat = 15

    var body: some View {
        ZStack {
            Star().fill(look.ribbon)
            Star().stroke(look.ribbon, style: StrokeStyle(lineWidth: RibbonPath.rowPlainStroke * side / RibbonPath.rowPlainStar, lineCap: .round, lineJoin: .round))
        }
        .frame(width: side, height: side)
        .accessibilityLabel("Starred")
    }
}

/// A list's or smart list's first open to-dos and how many there are (both widgets).
struct ToDosWidgetView: View {
    @Environment(\.widgetFamily) var family
    @Environment(\.colorScheme) var colorScheme
    let entry: ToDosEntry

    var shown: WidgetSnapshot.ListItems? { entry.snapshot.list(entry.listID) }
    var items: [WidgetSnapshot.Item] { shown?.first(entry.sort) ?? [] }
    var smart: Store.SmartList? { shown.flatMap { WidgetSnapshot.smartList($0.id) } }
    var nothing: String { smart == .today ? "Nothing due today" : smart == .tomorrow ? "Nothing due tomorrow" : "Nothing to do" }

    var body: some View {
        let title = shown?.title ?? "Wxnderlist", count = shown?.count ?? 0
        Group {
            switch family {
            #if os(iOS)
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text("\(count)").font(.title2.bold())
                        Text(smart == .today ? "today" : title).font(.caption2).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 6)
                    }
                }
                .containerBackground(.clear, for: .widget)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(title) · \(count)").font(.headline).lineLimit(1)
                    ForEach(Array(items.prefix(2)), id: \.id) { Text($0.title).font(.caption).lineLimit(1) }
                    if items.isEmpty { Text(smart == .today ? "Nothing due" : nothing).font(.caption) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .containerBackground(.clear, for: .widget)
            case .accessoryInline:
                Text(count == 0 ? nothing : smart == .today ? "\(count) due today" : "\(title): \(count)")
                    .containerBackground(.clear, for: .widget)
            #endif
            default:
                list
            }
        }
        // The to-dos have their own links; the rest of the widget opens the list.
        .widgetURL(shown.flatMap { list in URL(string: smart.map { "wxnderlist://smart/\($0.rawValue)" } ?? "wxnderlist://list/\(list.id)") })
    }

    var list: some View {
        let look = WidgetLook(entry.snapshot, systemDark: colorScheme == .dark)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let emoji = shown?.emoji { Text(emoji).font(.subheadline) }
                // The design is named here: in a widget, a font with .weight() loses the .fontDesign below.
                Text(shown?.title ?? "No lists yet").font(.system(.subheadline, design: look.design).weight(.semibold)).foregroundStyle(look.fgPrimary).lineLimit(1)
                Spacer()
                if let shown { Text("\(shown.count)").font(.headline).foregroundStyle(look.fgSecondary) }
            }
            if items.isEmpty {
                Text(shown == nil ? "Open Wxnderlist to see your lists" : nothing).font(.subheadline).foregroundStyle(look.fgSecondary)
                    .frame(maxHeight: .infinity)
            } else {
                // Fewer where they don't all fit (a smaller iPhone, larger text).
                ViewThatFits(in: .vertical) {
                    ForEach(Array((1...(family == .systemLarge ? 8 : 4)).reversed()), id: \.self) { rows($0, look) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        // The title sits as high as in Apple's widgets (Reminders), 4 above the system's margin.
        .padding(.top, -4)
        .fontDesign(look.design)
        .containerBackground(look.bgBase, for: .widget)
    }

    /// The first `count` to-dos, from the top: 9 apart, closer (down to 4) where that's
    /// what it takes to fit them.
    func rows(_ count: Int, _ look: WidgetLook) -> some View {
        let items = items.prefix(count)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items), id: \.id) { item in
                if item.id != items.first?.id { Spacer(minLength: 4).frame(maxHeight: 9) }
                row(item, look)
            }
        }
    }

    func row(_ item: WidgetSnapshot.Item, _ look: WidgetLook) -> some View {
        HStack(spacing: 8) {
            Button(intent: CompleteTaskIntent(taskID: item.id)) {
                WidgetCheckbox(look: look)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(item.title)")
            Link(destination: URL(string: "wxnderlist://task/\(item.id)")!) {
                HStack(spacing: 4) {
                    Text(item.title).font(.footnote).lineLimit(1).foregroundStyle(item.overdue ? look.fgDanger : look.fgPrimary)
                    Spacer(minLength: 0)
                    if item.starred { WidgetStar(look: look) }
                }
            }
        }
    }
}

// MARK: Picking what it shows

/// What a widget can show: the smart lists, then the lists, as the snapshot has them.
struct WidgetListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = WidgetListQuery()
    let id: String
    let title: String
    var emoji: String?

    var symbol: String {
        switch WidgetSnapshot.smartList(id) {
        case .today: "calendar"
        case .tomorrow: "sunrise"
        case .starred: "star"
        case .assigned: "person"
        case .agents: "hexagon"
        case .all: "tray.full"
        case .completed: "checkmark.circle"
        case nil: "list.bullet"
        }
    }

    var displayRepresentation: DisplayRepresentation {
        // A list's own emoji is its icon.
        if let emoji { return DisplayRepresentation(title: "\(emoji) \(title)") }
        return DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    static func all() -> [WidgetListEntity] {
        guard let snapshot = WidgetSnapshot.load()?.on(Store.localDate()) else { return [] }
        return ((snapshot.smart ?? []) + (snapshot.lists ?? [])).map { WidgetListEntity(id: $0.id, title: $0.title, emoji: $0.emoji) }
    }
}

struct WidgetListQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetListEntity] { WidgetListEntity.all().filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [WidgetListEntity] { WidgetListEntity.all() }
}

/// A widget's Sort By (WxCore's WidgetSnapshot.Sort): as the app shows the list until you pick.
enum WidgetSortChoice: String, AppEnum {
    case list, due, alpha, recent

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sort By"
    static let caseDisplayRepresentations: [WidgetSortChoice: DisplayRepresentation] = [
        .list: "Same as the List", .due: "Due Date", .alpha: "Alphabetically", .recent: "Newest First",
    ]

    var sort: WidgetSnapshot.Sort { WidgetSnapshot.Sort(rawValue: rawValue) ?? .list }
}

/// The List widget's choice: the Inbox until you pick.
struct PickListIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Pick a List"
    static let description = IntentDescription("The list or smart list the widget shows.")
    @Parameter(title: "List", optionsProvider: Options()) var list: WidgetListEntity?
    @Parameter(title: "Sort By", default: .list) var sort: WidgetSortChoice
    init() {}

    struct Options: DynamicOptionsProvider {
        func results() async throws -> [WidgetListEntity] { WidgetListEntity.all() }
        func defaultResult() async -> WidgetListEntity? { WidgetListEntity.all().first { WidgetSnapshot.smartList($0.id) == nil } }
    }
}

/// The Today widget's: Today until you pick.
struct PickTodayIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Pick What's Shown"
    static let description = IntentDescription("The smart list or list the widget shows.")
    @Parameter(title: "List", optionsProvider: Options()) var list: WidgetListEntity?
    @Parameter(title: "Sort By", default: .list) var sort: WidgetSortChoice
    init() {}

    struct Options: DynamicOptionsProvider {
        func results() async throws -> [WidgetListEntity] { WidgetListEntity.all() }
        func defaultResult() async -> WidgetListEntity? { WidgetListEntity.all().first }
    }
}

struct TodayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ToDosEntry {
        ToDosEntry(date: Date(), snapshot: WidgetSnapshot(date: "", items: [
            .init(id: "1", title: "Call mom", list: "Inbox", overdue: false, starred: true),
            .init(id: "2", title: "Pay rent", list: "Home", overdue: true, starred: false),
        ], count: 2).on(""), listID: WidgetSnapshot.id(.today))
    }

    func snapshot(for configuration: PickTodayIntent, in context: Context) async -> ToDosEntry {
        ToDosEntry(date: Date(), snapshot: (WidgetSnapshot.load() ?? .empty).on(Store.localDate()), listID: configuration.list?.id ?? WidgetSnapshot.id(.today), sort: configuration.sort.sort)
    }

    func timeline(for configuration: PickTodayIntent, in context: Context) async -> Timeline<ToDosEntry> {
        ToDosEntry.timeline(configuration.list?.id ?? WidgetSnapshot.id(.today), configuration.sort)
    }
}

struct ListProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ToDosEntry {
        ToDosEntry(date: Date(), snapshot: WidgetSnapshot(date: "", items: [], count: 0, lists: [
            .init(id: "1", title: "Chores", emoji: "🧹", items: [
                .init(id: "1", title: "Dishes", list: "Chores", overdue: false, starred: false),
                .init(id: "2", title: "Laundry", list: "Chores", overdue: false, starred: true),
            ], count: 2),
        ]), listID: "1")
    }

    func snapshot(for configuration: PickListIntent, in context: Context) async -> ToDosEntry {
        guard let snapshot = WidgetSnapshot.load(), snapshot.lists?.isEmpty == false else { return placeholder(in: context) }
        return ToDosEntry(date: Date(), snapshot: snapshot.on(Store.localDate()), listID: configuration.list?.id, sort: configuration.sort.sort)
    }

    func timeline(for configuration: PickListIntent, in context: Context) async -> Timeline<ToDosEntry> { ToDosEntry.timeline(configuration.list?.id, configuration.sort) }
}

// The kinds stay as they are: they're how widgets already on someone's screen find their code.
struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "com.myobie.wxnderlist.today", intent: PickTodayIntent.self, provider: TodayProvider()) { ToDosWidgetView(entry: $0) }
            .configurationDisplayName("Today")
            .description("What's due today and overdue. Edit the widget to show another list.")
            .supportedFamilies(Self.families)
    }

    static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct ListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "com.myobie.wxnderlist.list", intent: PickListIntent.self, provider: ListProvider()) { ToDosWidgetView(entry: $0) }
            .configurationDisplayName("List")
            .description("Any list. Edit the widget to pick it.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// One tap to a new to-do: opens the app with the add field ready.
struct QuickAddWidget: Widget {
    struct Provider: TimelineProvider {
        // The snapshot only for the theme (this widget shows no to-dos).
        func placeholder(in context: Context) -> ToDosEntry { ToDosEntry(date: Date(), snapshot: WidgetSnapshot.load() ?? .empty, listID: nil) }
        func getSnapshot(in context: Context, completion: @escaping (ToDosEntry) -> Void) { completion(placeholder(in: context)) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<ToDosEntry>) -> Void) {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never))
        }
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.myobie.wxnderlist.add", provider: Provider()) { entry in
            QuickAddWidgetView(entry: entry)
        }
        .configurationDisplayName("Add a To-Do")
        .description("Opens Wxnderlist ready to type a new to-do.")
        .supportedFamilies([.systemSmall])
    }
}

struct QuickAddWidgetView: View {
    let entry: ToDosEntry
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        let look = WidgetLook(entry.snapshot, systemDark: colorScheme == .dark)
        VStack(spacing: 8) {
            Image(systemName: "plus.circle.fill").font(.largeTitle).foregroundStyle(look.buttons)
            Text("Add a To-Do").font(.headline).foregroundStyle(look.fgPrimary)
        }
        .fontDesign(look.design)
        .widgetURL(URL(string: "wxnderlist://add"))
        .containerBackground(look.bgBase, for: .widget)
    }
}

#if os(iOS)
/// Control Center (and the Action button): Add a To-Do.
struct AddToDoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.myobie.wxnderlist.add-control") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "wxnderlist://add")!)) {
                Label("Add a To-Do", systemImage: "plus.circle")
            }
        }
        .displayName("Add a To-Do")
    }
}
#endif

@main
struct WxnderlistWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        ListWidget()
        QuickAddWidget()
        #if os(iOS)
        AddToDoControl()
        #endif
    }
}
