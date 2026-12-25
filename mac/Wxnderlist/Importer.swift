import AppKit
import EventKit
import UniformTypeIdentifiers
import WxCore

/// File ▸ Import…: Todoist, TickTick, Things or Wunderlist exports, and
/// File ▸ Import from Reminders: Apple Reminders lists, read with EventKit
/// on this Mac and sent to the server in the common import shape.
@MainActor
enum Importer {
    /// The choices: WxCore's `ImportSource`, the same on the iPhone and the web.
    static var sources: [ImportSource] { ImportSource.all }

    /// Asks which app the file is from (unless `preset` says), then for the file(s).
    static func importFiles(model: AppModel, source preset: String? = nil) {
        var picked = sources.first { $0.id == preset }
        if picked == nil {
            let alert = NSAlert()
            alert.messageText = String(localized: "Import from another app")
            alert.informativeText = ImportSource.explanation
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
            popup.addItems(withTitles: sources.map(\.title))
            // Another app's export is the usual reason; a backup is there too.
            popup.selectItem(at: sources.firstIndex { $0.id == "todoist" } ?? 0)
            alert.accessoryView = popup
            let microsoft = MicrosoftOffer(popup) { await model.engine.microsoftImport(server: model.account.server) }
            defer { microsoft.asking?.cancel() }
            alert.addButton(withTitle: String(localized: "Continue"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if popup.indexOfSelectedItem >= sources.count {
                if let page = microsoft.page { NSWorkspace.shared.open(page) }
                return
            }
            picked = sources[popup.indexOfSelectedItem]
        }
        guard let source = picked, let server = URL(string: model.account.server) else { return }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = source.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = source.multiple
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        let engine = model.engine
        let token = model.account.token
        // A backup can take a while: say it started.
        if source.id == "wxnderlist" {
            NotificationCenter.default.post(name: .showToast, object: model, userInfo: ["message": String(localized: "Restoring the backup…")])
        }
        Task {
            do {
                done(model, try await engine.importFiles(source, urls, server: server, token: token))
            } catch {
                model.present(error)
            }
        }
    }

    /// Settings ▸ Download a Backup…: everything you can see, files included,
    /// as a .wxbackup file (restore it on any server with Import).
    static func downloadBackup(model: AppModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Backup.fileName()
        if let type = UTType(filenameExtension: Backup.fileExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url, let server = URL(string: model.account.server) else { return }
        let token = model.account.token
        NotificationCenter.default.post(name: .showToast, object: model, userInfo: ["message": String(localized: "Downloading the backup…")])
        Task {
            do {
                let saved = try await Backup.download(server: server, token: token, to: url)
                if let warning = saved.warning { model.present(AppError(warning)) }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                model.present(error)
            }
        }
    }

    static func importReminders(model: AppModel) {
        Task {
            do {
                let lists = try await readReminders()
                let result = try await model.engine.importFrom("generic", lists: lists)
                done(model, .imported(lists: result.lists, tasks: result.tasks))
            } catch {
                model.present(error)
            }
        }
    }

    /// Asks for access (once), then reads every Reminders list on this Mac.
    nonisolated static func readReminders() async throws -> JSONValue {
        let store = EKEventStore()
        guard try await store.requestFullAccessToReminders() else {
            throw AppError("Wxnderlist needs access to Reminders (System Settings ▸ Privacy & Security ▸ Reminders).")
        }
        return await withCheckedContinuation { continuation in
            let calendars = store.calendars(for: .reminder)
            store.fetchReminders(matching: store.predicateForReminders(in: calendars)) { reminders in
                continuation.resume(returning: remindersPayload(calendars: calendars, reminders: reminders ?? []))
            }
        }
    }

    /// Reminders as the common import shape: one list per Reminders list;
    /// title, notes, URL, due date, flag (star), completion, a future alarm,
    /// and repeats.
    nonisolated static func remindersPayload(calendars: [EKCalendar], reminders: [EKReminder]) -> JSONValue {
        let iso = ISO8601DateFormatter()
        let byCalendar = Dictionary(grouping: reminders, by: { $0.calendar?.calendarIdentifier ?? "" })
        let lists: [JSONValue] = calendars.map { calendar in
            let tasks: [JSONValue] = (byCalendar[calendar.calendarIdentifier] ?? []).map { r in
                var task: [String: JSONValue] = [
                    "title": .string(r.title ?? ""),
                    "completed": .bool(r.isCompleted),
                    "starred": .bool(r.priority == 1),
                ]
                let note = [r.notes, r.url?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                if !note.isEmpty { task["note"] = .string(note) }
                if let due = r.dueDateComponents, let y = due.year, let m = due.month, let d = due.day {
                    task["due_date"] = .string(String(format: "%04d-%02d-%02d", y, m, d))
                }
                if let alarm = r.alarms?.compactMap(\.absoluteDate).first(where: { $0 > Date() }) {
                    task["remind_at"] = .string(iso.string(from: alarm))
                }
                if let rule = r.recurrenceRules?.first {
                    let type: String? = switch rule.frequency {
                    case .daily: "day"
                    case .weekly: "week"
                    case .monthly: "month"
                    case .yearly: "year"
                    @unknown default: nil
                    }
                    if let type {
                        task["recurrence_type"] = .string(type)
                        task["recurrence_interval"] = .number(Double(rule.interval))
                    }
                }
                return .object(task)
            }
            return ["title": .string(calendar.title), "tasks": .array(tasks)]
        }
        return .array(lists)
    }

    static func done(_ model: AppModel, _ result: ImportResult) {
        NotificationCenter.default.post(name: .showToast, object: model, userInfo: ["message": result.summary])
    }
}

/// Microsoft To Do comes in on the web, when the server offers it: the last choice in the Import
/// dialog, added once the server has said so (the dialog is open by then).
@MainActor final class MicrosoftOffer {
    private(set) var page: URL?
    private(set) var asking: Task<Void, Never>?

    init(_ popup: NSPopUpButton, ask: @escaping @MainActor () async -> URL?) {
        asking = Task { [weak self] in
            guard let page = await ask(), !Task.isCancelled else { return }
            self?.page = page
            popup.addItem(withTitle: MicrosoftImport.title)
        }
    }
}
