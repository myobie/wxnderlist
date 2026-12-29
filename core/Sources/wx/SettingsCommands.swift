import ArgumentParser
import Foundation
import WxCore

struct Settings: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show your settings (synced across your devices).")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let all = try s.store.settings()
            if common.json { return printJSON(.object(all.mapValues(JSONValue.string))) }
            for key in all.keys.sorted() { print("\(key) = \(all[key]!)") }
        }
    }
}

struct SetSetting: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Change a setting.",
        discussion: """
            theme  one of: \(Theme.all.map(\.name).joined(separator: ", "))
            appearance  system | light | dark  (the theme's light or dark colours; system follows the device)
            font  theme | \(Theme.Font.allCases.map(\.rawValue).joined(separator: " | "))
            sounds  true | false  (the theme's completion sound, or off)
            smart_dates  true | false  (read dates from new to-dos)
            start_week  monday | sunday | saturday
            new_todo_position  top | bottom
            badge  overdue_today | inbox | off
            email_notifications  true | false  (email me when I'm away)
            notify_reminders, notify_comments, notify_activity  true | false
            smart_list.<assigned|starred|today|tomorrow|agents|all|completed>  show | hide | auto
            activity_read_at  an ISO 8601 time (`wx activity` sets it)
            time_zone  an IANA zone, like America/New_York (the apps set it from the device;
              the server reckons "today" in it)
            Names with spaces need quotes: wx set theme "Rosé Pine".
            """)
    @OptionGroup var common: Common
    @Argument var key: String
    @Argument var value: String

    static let booleans: Set<String> = ["true", "false"]
    static let allowed: [String: Set<String>] = [
        "new_todo_position": ["top", "bottom"], "badge": ["overdue_today", "inbox", "off"],
        "start_week": ["monday", "sunday", "saturday"],
        "smart_dates": booleans, "sounds": booleans, "email_notifications": booleans,
        "notify_reminders": booleans, "notify_comments": booleans, "notify_activity": booleans,
        "appearance": Set(Appearance.Mode.allCases.map(\.rawValue)),
        "font": Set(["theme"] + Theme.Font.allCases.map(\.rawValue)),
    ]

    /// The value to store (theme names match case-insensitively), or an error.
    static func validate(_ key: String, _ value: String) throws -> String {
        if let search = SavedSearch(key: key, value: value), !search.query.isEmpty, !search.name.isEmpty { return value }
        guard Store.settingDefaults[key] != nil else { throw CLIError("Unknown setting \(key). See `wx set --help`.") }
        if key.hasPrefix("smart_list."), !["show", "hide", "auto"].contains(value) { throw CLIError("Use show, hide or auto") }
        if key == "theme" {
            guard let theme = Theme.all.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) else {
                throw CLIError("No theme \"\(value)\". Use one of: \(Theme.all.map(\.name).joined(separator: ", "))")
            }
            return theme.name
        }
        if key == "activity_read_at", !value.isEmpty, ISO8601DateFormatter().date(from: value) == nil {
            throw CLIError("Use an ISO 8601 time, like 2026-12-01T09:00:00Z")
        }
        if key == "time_zone", TimeZone(identifier: value) == nil {
            throw CLIError("Use an IANA time zone, like America/New_York")
        }
        if let ok = allowed[key], !ok.contains(value) { throw CLIError("Use one of: \(ok.sorted().joined(separator: ", "))") }
        return value
    }

    func run() async throws {
        let value = try Self.validate(key, value)
        try await withSession(common) { s in
            try await s.sync(common)
            try await s.engine.setSetting(key, value)
            try await s.sync(common)
        }
    }
}

/// One command per smart list: `wx today`, `wx starred`, …
struct SmartListCommand<Kind: SmartListKind>: AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: Kind.kind.rawValue, abstract: "Show \(Kind.kind.title): \(Kind.summary)")
    }
    @OptionGroup var common: Common

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let tasks = try s.store.smartList(Kind.kind)
            if common.json { return printJSON(.array(try tasks.map { .object(try $0.json()) })) }
            print(Kind.kind.title)
            var lastGroup: String?
            for t in tasks {
                let group = (try? s.store.fetch(ListRecord.self, id: t.listID))??.title ?? ""
                if group != lastGroup {
                    print("  \(group)")
                    lastGroup = group
                }
                var line = "    \(t.completed ? "[x]" : "[ ]") \(short(t.id))  \(t.title)"
                if t.starred { line += "  ★" }
                if let due = t.dueDate { line += "  due \(due)" }
                print(line)
            }
        }
    }
}

protocol SmartListKind { static var kind: Store.SmartList { get }; static var summary: String { get } }
enum AssignedKind: SmartListKind { static let kind = Store.SmartList.assigned; static let summary = "to-dos assigned to you." }
enum StarredKind: SmartListKind { static let kind = Store.SmartList.starred; static let summary = "starred to-dos." }
enum TodayKind: SmartListKind { static let kind = Store.SmartList.today; static let summary = "due today or overdue." }
enum TomorrowKind: SmartListKind { static let kind = Store.SmartList.tomorrow; static let summary = "due tomorrow (overdue ones stay in Today)." }
enum AgentsKind: SmartListKind { static let kind = Store.SmartList.agents; static let summary = "open to-dos assigned to your agents." }
enum AllKind: SmartListKind { static let kind = Store.SmartList.all; static let summary = "every open to-do." }
enum CompletedKind: SmartListKind { static let kind = Store.SmartList.completed; static let summary = "completed, newest first." }

struct Badge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the app badge count (see `wx set badge`).")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            print(try s.store.badgeCount())
        }
    }
}
