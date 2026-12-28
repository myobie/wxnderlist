import AppKit
import WxCore

/// Report or Block (docs/features.md, Report and block): one dialog, opened from an
/// invitation, a person in the sharing sheet, or someone else's comment. What it says and
/// does is WxCore's `ReportPrompt` (the web's words); this draws it as alerts: the note,
/// "Also block NAME", Report, Block without reporting (asked first) and Cancel, then thanks.
/// It needs the server: offline, it says so instead.
@MainActor
enum ReportDialog {
    /// Runs the dialog for `prompt`. `blocked` runs after they're blocked (from an open
    /// invitation: leave it, it's declined).
    static func run(_ prompt: ReportPrompt, model: AppModel, blocked: (() -> Void)? = nil) {
        let engine = model.engine
        Task { @MainActor in
            // Offline (the toolbar's crossed-out cloud): it needs the server, so say so first.
            if case .offline = model.syncStatus { return tell(ReportPrompt.needsConnection) }
            if await engine.isOffline { return tell(ReportPrompt.needsConnection) }
            let alert = NSAlert()
            alert.messageText = prompt.intro
            alert.informativeText = prompt.privacy
            let note = NSTextField(string: "")
            note.placeholderString = ReportPrompt.notePlaceholder
            note.usesSingleLineMode = false
            note.cell?.wraps = true
            note.cell?.isScrollable = false
            note.setAccessibilityLabel(String(localized: "Note"))
            let block = NSButton(checkboxWithTitle: prompt.alsoBlockTitle, target: nil, action: nil)
            block.state = prompt.alsoBlockByDefault ? .on : .off
            let already = NSTextField(labelWithString: prompt.blockedAlready)
            already.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [note, prompt.blocked ? already : block])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            note.translatesAutoresizingMaskIntoConstraints = false
            note.widthAnchor.constraint(equalToConstant: 280).isActive = true
            note.heightAnchor.constraint(equalToConstant: 60).isActive = true
            stack.frame = NSRect(x: 0, y: 0, width: 280, height: 90)
            alert.accessoryView = stack
            alert.addButton(withTitle: ReportPrompt.reportButton)
            alert.addButton(withTitle: String(localized: "Cancel"))
            if !prompt.blocked { alert.addButton(withTitle: ReportPrompt.blockButton) }
            alert.window.initialFirstResponder = note
            switch await Dialog.run({ alert.runModal() }) {
            case .alertFirstButtonReturn:
                send(prompt, model: model, note: note.stringValue, alsoBlock: block.state == .on, blockOnly: false, blocked: blocked)
            case .alertThirdButtonReturn:
                let confirm = NSAlert()
                confirm.messageText = prompt.blockQuestion
                confirm.informativeText = ReportPrompt.blockExplanation
                confirm.addButton(withTitle: ReportPrompt.blockConfirm)
                confirm.addButton(withTitle: String(localized: "Cancel"))
                guard await Dialog.run({ confirm.runModal() }) == .alertFirstButtonReturn else { return }
                send(prompt, model: model, note: "", alsoBlock: false, blockOnly: true, blocked: blocked)
            default:
                return
            }
        }
    }

    static func send(_ prompt: ReportPrompt, model: AppModel, note: String, alsoBlock: Bool, blockOnly: Bool, blocked: (() -> Void)?) {
        let engine = model.engine, coordinator = model.coordinator
        Task { @MainActor in
            do {
                let isBlocked = try await prompt.send(engine, note: note, alsoBlock: alsoBlock, blockOnly: blockOnly)
                if isBlocked { blocked?() }
                // Their waiting invitations are declined: the walk brings that.
                await coordinator.nudge()
                if !blockOnly { tell(ReportPrompt.thanks, prompt.blockedNote(isBlocked)) }
            } catch {
                tell(ReportPrompt.failure(error))
            }
        }
    }

    static func tell(_ title: String, _ text: String? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        if let text { alert.informativeText = text }
        alert.addButton(withTitle: String(localized: "Done"))
        Dialog.show { alert.runModal() }
    }

    /// The menu item that opens it, or nil when there's nothing to report (yourself).
    static func item(_ prompt: ReportPrompt?, model: AppModel, blocked: (() -> Void)? = nil) -> NSMenuItem? {
        guard let prompt else { return nil }
        let item = ClosureMenuItem(title: prompt.menuTitle) { run(prompt, model: model, blocked: blocked) }
        item.image = NSImage.icon("exclamationmark.bubble", side: 16)
        return item
    }
}

/// A menu item that runs a closure.
nonisolated final class ClosureMenuItem: NSMenuItem {
    let run: @MainActor () -> Void
    init(title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func fire() { nonisolated(unsafe) let run = run; MainActor.assumeIsolated { run() } }
}

extension AppModel {
    /// After blocking from an open invitation: it's declined, so leave it for the Inbox.
    func leaveInvitation(_ membershipID: String) {
        for page in pages where page.shows(invitation: membershipID) { page.leaveOpenList() }
    }

    private func shows(invitation membershipID: String) -> Bool {
        switch selection {
        case .folderInvitation(let id)?: id == membershipID
        case .list(let id)?: ((try? store.myMemberships()) ?? []).contains { $0.id == membershipID && $0.listID == id }
        default: false
        }
    }
}
