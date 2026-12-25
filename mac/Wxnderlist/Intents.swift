import AppIntents
import AppKit
import WxCore

/// "Add a to-do in Wxnderlist" for Shortcuts and Spotlight on the Mac. Quick
/// add text works ("call mom tomorrow at 5pm", "@Helper plan the snacks").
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
        guard let model = (NSApp.delegate as? AppDelegate)?.model else { return .result(dialog: "Sign in to Wxnderlist first.") }
        let lists = (try? model.store.lists()) ?? []
        let target = list.flatMap { name in lists.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame } } ?? lists.first(where: \.isInbox)
        if let target { model.selection = .list(target.id) }
        // Spoken: nothing to tap, so dates are read from the words.
        model.addTask(text, dates: .read)
        return .result(dialog: "Added “\(QuickAdd.parse(text, languages: model.store.dateLanguages()).title)”.")
    }
}

struct WxnderlistShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddToDoIntent(),
            phrases: ["Add a to-do in \(.applicationName)", "Add to \(.applicationName)"],
            shortTitle: "Add a To-Do",
            systemImageName: "plus.circle")
    }
}
