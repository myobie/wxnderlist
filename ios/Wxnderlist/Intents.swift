import AppIntents
import WxCore

/// "Add a to-do in Wxnderlist" for Shortcuts, Siri and Spotlight. Runs in
/// the app (in the background); quick-add text works ("call mom tomorrow
/// at 5pm", "@Helper plan the snacks"). If you're not signed in, it waits in
/// the shared inbox until you are.
struct AddToDoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a To-Do"
    static let description = IntentDescription("Adds a to-do to Wxnderlist. Dates, times, repeats, * and @mentions are understood.")
    static let openAppWhenRun = false

    @Parameter(title: "To-Do") var text: String
    @Parameter(title: "List", description: "A list's name; leave empty for the Inbox.") var list: String?

    init() {}

    init(text: String, list: String? = nil) {
        self.text = text
        self.list = list
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .result(dialog: "Nothing to add.") }
        if let session = AppState.shared?.session {
            let listID = list.flatMap { name in (try? session.store.lists())?.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id }
            // Spoken: nothing to tap, so dates are read from the words.
            session.addTask(text, to: listID, dates: .read)
            return .result(dialog: "Added “\(QuickAdd.parse(text, languages: session.store.dateLanguages()).title)”.")
        }
        if let item = SharedInbox.Item.from(text: text, url: nil) { try? SharedInbox.add(item) }
        return .result(dialog: "Saved; it'll be added when you open Wxnderlist.")
    }
}

struct WxnderlistShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddToDoIntent(),
            phrases: ["Add a to-do in \(.applicationName)", "Add to \(.applicationName)", "New \(.applicationName) to-do"],
            shortTitle: "Add a To-Do",
            systemImageName: "plus.circle")
    }
}
