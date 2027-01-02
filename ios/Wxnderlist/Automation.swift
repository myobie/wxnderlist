import Foundation
import UIKit
import UniformTypeIdentifiers
import WxCore

/// Launch-time automation for checking the app from scripts (and agents),
/// since UI automation needs simulator frameworks a stock machine may lack.
/// Pass environment variables through `simctl launch` (prefix them with
/// `SIMCTL_CHILD_`):
///
///   WX_SIGN_IN_EMAIL=ann@example.com   development sign-in (dev servers only)
///   WX_SIGN_IN_EMAIL=code:ann@example.com WX_SIGN_IN_CODE=123456   with a code, on any server
///   WX_ROUTE=list:Trip | smart:today | task:Pack | activity | settings:Trip
///   WX_ACTIONS="add:buy milk tomorrow; complete:Pack; star:map; write:Pack=- [ ] socks; comment:Pack=hi;
///               search:#family; attach:Pack=notes.txt; delete:map; undo; move:Pack=Inbox; tap:Pack; new-list:Trip;
///               add-to:Trip=Pack; open-folder:Work; route:task:Pack; measured:card,title; wait:500"
///
/// Actions run in order after the first sync, through the same engine calls
/// the views use, then the route opens. See `make ios-snapshot`.
enum Automation {
    /// Development builds only: a release ignores all of it.
    #if DEBUG
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    #else
    static let env: [String: String] = [:]
    #endif

    /// WX_NO_ANIMATIONS: the checks and touch tests run with no animations (UIKit's and SwiftUI's).
    static let noAnimations = env["WX_NO_ANIMATIONS"] != nil

    /// What automation does: open a route after doing these steps. At launch, from the
    /// environment (WX_ROUTE, WX_ACTIONS); in a running app, from the check (Channel).
    struct Script: Decodable {
        var route: String?
        var actions: String
        static var launch: Script? {
            guard env["WX_ROUTE"] != nil || env["WX_ACTIONS"] != nil || env["WX_REPORT"] != nil else { return nil }
            return Script(route: env["WX_ROUTE"], actions: env["WX_ACTIONS"] ?? "")
        }
    }

    static var server: String { env["WX_SERVER_URL"] ?? Bundle.main.object(forInfoDictionaryKey: "WXServerURL") as? String ?? "http://localhost:4000" }

    static func signInIfRequested(_ app: AppState) async {
        #if DEBUG
        AnimationsLeft.watch()
        guard app.session == nil, let email = env["WX_SIGN_IN_EMAIL"] else { return }
        await signIn(app, email: email, name: env["WX_SIGN_IN_NAME"])
        #endif
    }

    /// A development sign-in ("guest": Try It Without an Account), as the sign-in screen does it.
    static func signIn(_ app: AppState, email: String, name: String?) async {
        do {
            if email == "guest" {
                let (s, address) = try await EmailAuth.tryWithoutAccount(baseURL: URL(string: server)!, device: ThisDevice.name, deviceID: ThisDevice.id)
                return try app.signedIn(Account(server: server, email: address, token: s.token, userID: s.userID))
            }
            if email.hasPrefix("code:") {
                // As the sign-in screen does it: the emailed code (a development server says it), and a
                // new account's name step.
                let address = String(email.dropFirst(5)), url = URL(string: server)!
                let started = try await EmailAuth.start(baseURL: url, email: address)
                // WX_SIGN_IN_CODE: a real server's code (Settings ▸ Account ▸ Add a Device).
                let code = env["WX_SIGN_IN_CODE"] ?? started.devCode ?? ""
                let signedIn = try await EmailAuth.verifyCode(baseURL: url, email: address, code: code, device: ThisDevice.name, deviceID: ThisDevice.id)
                return try app.signedIn(Account(server: server, email: address, token: signedIn.session.token, userID: signedIn.session.userID),
                                        askName: signedIn.newAccount ? signedIn.suggestedName : nil)
            }
            let s = try await DevAuth.signIn(baseURL: URL(string: server)!, email: email, name: name)
            try app.signedIn(Account(server: server, email: email, token: s.token, userID: s.userID))
        } catch {
            app.signInError = "automation sign-in failed: \(error)"
            print("WX automation sign-in failed: \(error)")
        }
    }

    /// Launch-time automation (the environment's script), unless the check drives a running
    /// app instead (WX_CHANNEL: then the Channel runs each script it's sent).
    static func runAtLaunch(_ session: Session) async {
        guard env["WX_CHANNEL"] == nil, let script = Script.launch else { return }
        await run(session, script)
    }

    /// Steps that write on the engine themselves, not through the app's own edits (which ask for a sync).
    static let engineSteps: Set = ["new-list", "new-folder", "add-to", "add-numbered", "complete", "add-link", "star", "write", "page",
                                   "subtask", "comment", "message", "attach", "remind", "invite", "unblock", "accept", "move", "widget-complete",
                                   "make-agent", "add-agent", "assign"]

    static func run(_ session: Session, _ script: Script) async {
        // Touch tests of rows that both drag and have a long-press menu: with the menu open,
        // UIKit's lift keeps animating, so XCUITest waits out its idle timeout (a minute) at each step.
        if noAnimations { UIView.setAnimationsEnabled(false) }
        session.automationStep = "first sync"
        await session.syncNow()
        var currentList: String? = nil
        // Steps that couldn't do what they say (a route to a to-do the store doesn't have): in the report.
        var problems: [String] = []
        if let route = script.route, route.hasPrefix("list:") { currentList = list(named: String(route.dropFirst(5)), session)?.id }
        // A smart list's add field (Today dates it today, Tomorrow tomorrow, Starred stars it…).
        let currentSmart = script.route.flatMap { $0.hasPrefix("smart:") ? Store.SmartList(rawValue: String($0.dropFirst(6))) : nil }

        for step in script.actions.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let (verb, arg) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
            let (target, value) = arg.firstIndex(of: "=").map { (String(arg[..<$0]), String(arg[arg.index(after: $0)...])) } ?? (arg, "")
            let engine = session.engine
            session.automationStep = step
            switch verb {
            case "new-list":
                // A list with this name, unless there is one.
                if list(named: arg, session) == nil { _ = try? await engine.createList(title: arg) }
            case "new-folder":
                // A private folder with this name, unless there is one.
                if ((try? session.store.fetchAll(PrivateFolderRecord.self)) ?? []).contains(where: { $0.title == arg }) == false {
                    _ = try? await engine.createPrivateFolder(title: arg)
                }
            case "file-list":
                // "file-list:Home=Garden": the list goes in the private folder.
                if let folder = ((try? session.store.fetchAll(PrivateFolderRecord.self)) ?? []).first(where: { $0.title == target }),
                   let l = list(named: value, session) { try? await engine.dropList(l.id, in: .privateFolder(folder.id), .bottom) }
            case "add-to":
                if let l = list(named: target, session) { _ = try? await engine.createTask(listID: l.id, title: value) }
            case "add-numbered":
                // "add-numbered:Long=thing|40": thing 1 … thing 40 in Long, then one sync for all of them.
                let parts = value.split(separator: "|").map(String.init)
                if let l = list(named: target, session), parts.count == 2, let count = Int(parts[1]) {
                    for n in 1...max(1, count) { _ = try? await engine.createTask(listID: l.id, title: "\(parts[0]) \(n)") }
                }
            case "ask-to-leave": session.askToLeave = true
            // What a server put back from a backup says when the app connects ("restored-server:a1").
            case "restored-server": session.askAboutRestore(arg)
            case "keep-email":
                session.keepEmail = arg
                await session.requestEmailCode()
            case "keep-code": await session.addEmail()
            case "diagnostic-report":
                // Settings ▸ Send Diagnostic Report (open Settings with the route app-settings).
                await session.openDiagnosticReport()
            case "send-diagnostic":
                // The report's Send button.
                await session.sendDiagnosticReport()
            case "ask-delete-account":
                // Settings ▸ Delete Account… (open Settings with the route app-settings).
                session.askToDeleteAccount = true
            case "request-deletion":
                // The question's "Email Me a Code" button.
                await session.requestAccountDeletion()
            case "delete-account":
                // The code prompt's Delete Account button; no code means the one a dev server sent back.
                await session.deleteAccount(code: arg.isEmpty ? (session.deletionCodeSent?.devCode ?? "") : arg)
            case "add", "add-dated":
                // "add": the words as they are; "add-dated": as Return in the add field adds them,
                // taking the date in the words (AddChoices.submit).
                let submit: (text: String, dates: QuickAdd?) = verb == "add-dated" ? AddChoices().submit(arg, smartDates: true) : (arg, nil)
                let text = submit.text, dates = QuickAdd.Dates.tapped(submit.dates)
                if currentList == nil, let kind = currentSmart { session.addTask(text, to: nil, smart: kind, dates: dates) } else { session.addTask(text, to: currentList, dates: dates) }
            case "complete":
                if let t = task(named: target, session) { try? await engine.completeTask(t.id, true) }
            case "pick-due":
                // A day in the due plan's month for the open to-do ("+N" days from today).
                if case .task(let id)? = session.path.last {
                    let day = arg.hasPrefix("+") ? Store.localDate(addingDays: Int(arg.dropFirst()) ?? 0) : arg
                    session.pickDueDay(id, day)
                }
            case "add-link":
                // + ▸ Add Link on the open to-do ("address" or "address|title").
                if case .task(let id)? = session.path.last {
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    if parts.count > 1 { _ = try? await engine.addLink(to: id, url: parts[0], title: parts[1]) }
                    else { AddLink.add(session, taskID: id, parts[0]) }
                }
            case "open-due":
                // Taps the open to-do's Due date.
                session.showDuePlan = true
            case "setting":
                // "setting:theme=No Such Theme": written as the Settings screen writes it (perform).
                let key = target, value = value
                session.perform { try await $0.setSetting(key, value) }
            case "star":
                if let t = task(named: target, session) { try? await engine.updateTask(t.id) { $0.starred = true } }
            case "write":
                // Writes at the end of a to-do's page ("write:Title=text", \n as typed), as `wx page write` does.
                if let t = task(named: target, session) {
                    let text = value.replacingOccurrences(of: "\\n", with: "\n")
                    _ = try? await engine.writeAtEndOfPage(taskID: t.id, text: text)
                }
            case "page":
                // A to-do's page from lines ("page:Title=Hello\n[ ] Buy\nAfter", \n as typed): "[ ] title" lines are subtasks, "---" a divider.
                // The newest to-do of that name (the one an add-to just made).
                if let t = ((try? session.store.fetchAll(TaskRecord.self)) ?? []).filter({ $0.title == target }).max(by: { $0.id < $1.id }) {
                    var blocks: [PageBlock] = []
                    var writing: [String] = []
                    func flush() { if !writing.isEmpty { blocks.append(.text(writing.joined(separator: "\n"))); writing = [] } }
                    for line in value.components(separatedBy: "\\n") {
                        if let (title, done) = PageText.subtaskLine(line), let s = try? await engine.addSubtask(to: t.id, title: title, completed: done) {
                            flush()
                            blocks.append(.child(.subtask, ref: s.id))
                        } else if line == "---" {
                            flush()
                            blocks.append(.divider())
                        } else {
                            writing.append(line)
                        }
                    }
                    flush()
                    do { _ = try await engine.editPage(taskID: t.id, [.append(blocks)]) } catch { print("WX automation page: \(error)") }
                }
            case "subtask":
                // A subtask on a to-do with no block on its page ("subtask:Title=Buy milk"), as other apps, agents and `wx` add them.
                if let t = task(named: target, session) { _ = try? await engine.addSubtask(to: t.id, title: value, completed: false) }
            case "comment":
                if let t = task(named: target, session) { _ = try? await engine.addComment(to: t.id, text: value) }
            case "message":
                // In a list's chat ("message:Trip=Bring socks").
                if let l = list(named: target, session) { _ = try? await engine.addMessage(toList: l.id, text: value) } else { problems.append("\(step): no such list") }
            case "send-message":
                // Typed in the chat's box and sent with Send; one that can't be sent goes back there.
                if let l = list(named: target, session) { session.chat.setDraft(LinkedText(markdown: value), l.id); session.sendDraft(l.id) }
            case "write-in":
                // The keyboard in the open chat's box, or a list's add field, with this typed ("write-in:chat=Hi", "write-in:add=@Ben").
                #if DEBUG
                session.chat.typing = ChatSession.Typing(inChat: target == "chat", words: value)
                #endif
            case "chat-tall":
                // The chat of the list with this name pulled down by its handle ("chat-tall:Trip"), or back ("chat-tall:Trip=off").
                if let l = list(named: target, session) { session.chat.setTall(value != "off", l.id) }
            case "tap-message":
                // A tap on the chat's message with this text: who wrote it, and when.
                if let l = list(named: target, session), let m = ((try? session.store.messages(inList: l.id)) ?? []).first(where: { $0.text == value }) { session.chat.pointed = m.id }
                else { problems.append("\(step): no such message") }
            case "edit-message":
                // Edit on a message of mine with this text, as from its menu; "save-message:Trip" is the box's Save.
                if let l = list(named: target, session), let pane = (try? session.store.chatPane(list: l.id)) ?? nil,
                   let m = pane.messages.first(where: { $0.text == value && $0.isMine }) { session.chat.changeWriting(l.id) { $0.start(m) } }
                else { problems.append("\(step): no such message of mine") }
            case "hide-keyboard":
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            case "save-message":
                if let l = list(named: target, session), session.chat.writing(l.id).edit != nil { session.sendDraft(l.id) } else { problems.append("\(step): nothing is being changed") }
            case "attach":
                // A small text file attached to a to-do ("attach:Pack=notes.txt"): its bytes go to storage
                // through the signed upload URL, as a picked file's do.
                if let t = task(named: target, session) {
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent(value.isEmpty ? "attached.txt" : value)
                    // (A name ending in .png: a picture, taller than its tile.)
                    let picture = file.pathExtension == "png"
                    let bytes = picture
                        ? UIGraphicsImageRenderer(size: CGSize(width: 200, height: 500)).pngData { UIColor.systemTeal.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 500)) }
                        : Data("attached from the iPhone app\n".utf8)
                    try? bytes.write(to: file)
                    _ = try? await engine.attachFile(to: t.id, path: file.path, contentType: picture ? "image/png" : "text/plain")
                }
            case "remind":
                if let t = task(named: target, session) {
                    // In so many seconds ("Milk=20"), else an hour.
                    let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(value) ?? 3600))
                    try? await engine.setReminder(task: t.id, at: at)
                }
            case "allow-notifications":
                Notifications.requestPermission()
            case "snooze":
                // As its notification's button ("Milk=snooze-1-hour").
                if let t = task(named: target, session), let r = (try? session.store.reminder(forTask: t.id)) ?? nil, let snooze = Snooze(rawValue: value) {
                    await Notifications.shared.snooze(r.id, snooze)
                }
            case "invite":
                // Invite People's Invite with this address in To: (what it would say goes in the report).
                if let l = list(named: target, session) {
                    let (failed, emailed) = await InvitePeopleForm.invite([.email(value)], to: .list(l.id), role: "editor", engine: engine)
                    Self.invited = (failed.map(\.message), InviteTokens.emailedNote(emailed))
                }
            case "make-link":
                // The share sheet's Make Invite Link (viewer, as it makes it): its address goes in the report.
                if let l = list(named: arg, session), let link = try? await engine.makeInviteLink(.list(l.id), role: "viewer") { Self.madeLink = link.url }
            case "report-invitation":
                // Report or Block… on the invitation to this list or folder (by title), as its button does.
                let lists = (try? session.store.myMemberships()) ?? []
                if let m = lists.first(where: { !$0.isAccepted && session.list($0.listID)?.title == arg }) {
                    session.report(session.invitationPrompt(listMembership: m))
                } else if let m = ((try? session.store.myFolderMemberships()) ?? []).first(where: { m in
                    !m.isAccepted && ((try? session.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title == arg }) {
                    session.report(session.invitationPrompt(folderMembership: m))
                } else { problems.append("report-invitation:\(arg): no such invitation") }
            case "report-comment":
                // Report Comment… on the first comment on this to-do that isn't mine (its long-press item).
                let comments = task(named: arg, session).map { t in ((try? session.store.comments(forTask: t.id)) ?? []) } ?? []
                if let prompt = comments.lazy.compactMap({ ReportPrompt.comment($0, store: session.store, me: session.me) }).first {
                    session.report(prompt)
                } else { problems.append("report-comment:\(arg): no comment to report") }
            case "report-person":
                // Report or Block… on a person's page in the sharing sheet, by name (never yourself).
                if let user = ((try? session.store.fetchAll(UserRecord.self)) ?? []).first(where: { $0.name == arg }),
                   let prompt = ReportPrompt.person(user.id, store: session.store, me: session.me) {
                    session.report(prompt)
                } else { problems.append("report-person:\(arg): no one to report") }
            case "report-send", "report-block":
                // The open sheet's Report (with this note; "Also block" as it starts), or Block without reporting.
                if let prompt = session.reporting {
                    _ = await session.sendReport(prompt, note: arg, alsoBlock: prompt.alsoBlockByDefault, blockOnly: verb == "report-block")
                    session.reporting = nil
                } else { problems.append("\(verb): no Report or Block sheet open") }
            case "unblock":
                // Settings ▸ Blocked People: Unblock beside this name.
                if let row = BlockedPeople.rows(session.store).first(where: { $0.name == arg }),
                   let block = ((try? session.store.blocks()) ?? []).first(where: { $0.id == row.id }) {
                    try? await engine.unblock(block)
                }
            case "name-continue":
                // The name step's Continue with this typed.
                NameStepView.finish(session, typed: arg)
            case "accept":
                for m in (try? session.store.myMemberships()) ?? [] where !m.isAccepted { try? await engine.acceptInvite(membershipID: m.id) }
            case "scroll":
                session.scrollTarget = arg
            case "send-comment":
                // Typed into the open to-do's comment field and sent with Send ("\n" as typed).
                session.sendCommentRequest = arg.replacingOccurrences(of: "\\n", with: "\n")
            case "search":
                session.searchQuery = arg
            case "delete":
                if let t = task(named: target, session) { session.deleteWithUndo(t) }
            case "undo":
                // The message, as tapped: its Undo, or the way to a moved to-do.
                session.tapToast()
            case "move":
                if let t = task(named: target, session), let l = list(named: value, session) { session.move(t.id, toList: l.id) }
            case "share":
                // What the share extension writes: "share:List=Title".
                var item = SharedInbox.Item(title: value.isEmpty ? target : value)
                if !value.isEmpty { item.listID = list(named: target, session)?.id }
                try? SharedInbox.add(item)
                await session.importShared()
            case "intent":
                // What Shortcuts and Siri run.
                _ = try? await AddToDoIntent(text: arg).perform()
            case "open-url":
                // What onOpenURL does with it. "{Pack}" is replaced by the id of the to-do titled Pack, "{list:Trip}" by a list's.
                var text = arg
                for t in (try? session.store.fetchAll(TaskRecord.self)) ?? [] { text = text.replacingOccurrences(of: "{\(t.title)}", with: t.id) }
                for l in (try? session.store.lists()) ?? [] { text = text.replacingOccurrences(of: "{list:\(l.title)}", with: l.id) }
                if let url = URL(string: text) { AppState.shared?.open(url: url) }
            case "copy-link":
                // A row's long-press ▸ Copy Link; "list:<name>" is a list's.
                if arg.hasPrefix("list:") { if let l = list(named: String(arg.dropFirst(5)), session) { session.copyLink(l) } } else if let t = task(named: arg, session) { session.copyLink(t) }
            case "widget-complete":
                // What the box on a widget row does (no app involved), then the app catching up.
                if let t = task(named: arg, session) {
                    await WidgetActions.complete(t.id)
                    _ = try? await engine.applyWidgetActions()
                }
            case "make-agent":
                _ = try? await engine.createAgent(name: arg, assistant: nil)
            case "add-agent":
                if let l = list(named: target, session), let a = try? await engine.agents().first(where: { $0.name == value }) {
                    try? await engine.inviteAgent(a.id, toList: l.id)
                }
            case "agents-pane":
                // Settings ▸ Agents through the pane's own model (what its buttons call):
                // add=Claude (Add Agent), new-token, copy-watch, place=Trip, confirm-place, delete, confirm-delete, cancel.
                let pane = session.agentsPane
                let current = { (try? await engine.agents(server: session.account.server))?.first { $0.id == pane.lastAgentID } }
                switch target {
                case "add": await pane.make(["claude": "Claude", "chatgpt": "ChatGPT"][value] ?? value, session)
                case "new-token": if let a = await current() { await pane.newToken(a, session) }
                case "copy-watch": if let a = await current() { pane.copyPrompt(a.codePrompt ?? "", "Copied the prompt.", a.id) }
                case "place":
                    // Asks about a list or folder, by its title (its ×, or one from +); confirm-place answers.
                    if let id = pane.lastAgentID {
                        if let p = ((try? session.store.places(ofAgent: id, me: session.me)) ?? []).first(where: { $0.title == value }) { pane.session.ask(.takeOff(p), id) }
                        else if let p = ((try? session.store.placesToAdd(agent: id, me: session.me)) ?? []).first(where: { $0.title == value }) { pane.session.ask(.addTo(p), id) }
                    }
                case "confirm-place": if let a = await current() { await pane.changePlace(a, session) }
                case "delete": if let id = pane.lastAgentID { pane.session.ask(.delete, id) }
                case "confirm-delete": if let a = await current() { _ = await pane.delete(a, session) }
                case "cancel": if let id = pane.lastAgentID { pane.session.cancel(id) }
                default: break
                }
            case "close-settings":
                session.showSettings = false
            case "assign":
                if let t = task(named: target, session), let u = ((try? session.store.fetchAll(UserRecord.self)) ?? []).first(where: { $0.name == value }) {
                    try? await engine.updateTask(t.id) { $0.assigneeID = u.id }
                }
            case "filter":
                // A list's filter chip (filter:Inbox=pages), as a tap on it chooses it.
                // In Today: filter:smart:today=tag:shop.
                let key = target.hasPrefix("smart:") ? target : list(named: target, session)?.id
                if let key { session.itemFilters[key] = ItemFilter(id: value); session.version += 1 }
            case "trash-open", "trash-fold", "trash-put-back", "trash-delete":
                // The Trash's rows, as TrashView's buttons do them.
                if let row = (try? TrashContent.make(session.store))?.rows.first(where: { $0.title == arg }) {
                    switch verb {
                    case "trash-open": session.toggleTrashed(row.id)
                    case "trash-fold": session.foldTrashed(row.id)
                    case "trash-put-back": session.perform { try await $0.putBack(row.id) }
                    default: session.trashAsk = .init(id: row.id, question: row.deleting)
                    }
                } else { problems.append("\(step): not in the Trash") }
            case "trash-empty": session.trashAsk = (try? TrashContent.make(session.store))?.emptying.map { .init(id: nil, question: $0) }
            case "trash-yes": if let ask = session.trashAsk { session.answerTrash(ask) } else { problems.append("\(step): nothing asked") }
            case "query":
                // Typed in the open search's field ("query:due:today ga"), as fingers do; "query-edit" is ⋯ ▸ Edit What It Shows…
                if let selection = selection(session) { session.changeQuery(selection) { $0.change { $0.type(arg + " ") } } } else { problems.append("\(step): no search is open") }
            case "query-edit":
                if let selection = selection(session) { session.editQuery(selection) }
            case "query-save":
                // Save; a new search is named as given ("query-save:⭐️ Best").
                guard let selection = selection(session), let edit = session.openQuery(selection) else { problems.append("\(step): no search is open"); break }
                if edit.place == .search { session.nameSearch(.new(edit.query), arg) } else { session.saveQuery(edit) }
            case "query-default":
                if let kind = selection(session)?.smartKind { session.useDefaultQuery(kind) }
            case "rename-search":
                if let s = saved(named: target, session) { session.nameSearch(.rename(s.id), value) } else { problems.append("\(step): no such search") }
            case "delete-search":
                if let s = saved(named: arg, session) { session.deletingSearch = s.id } else { problems.append("\(step): no such search") }
            case "agents-scope":
                // The Agents smart list's switcher (mine, everyone).
                session.agentsScope = AgentsList.Scope(rawValue: arg) ?? .mine; session.version += 1
            case "fold":
                // A tap on a group's heading (fold:Chores=#home): its rows hide, or show again.
                if let l = list(named: target, session), let groups = session.groupedRows(((try? session.store.tasks(inList: l.id)) ?? []).filter { !$0.completed },
                                                                                          by: session.grouping(.list(l.id)), isList: true, smart: nil),
                   let g = groups.first(where: { $0.title == value }) {
                    session.foldSection(.list(l.id), session.grouping(.list(l.id)), section: g.id)
                } else { problems.append("\(step): no such list or group") }
            case "group":
                // Group by picked in the pill's menu ("group:Trip=date", "group:smart:starred=none").
                let view: GroupedView? = target.hasPrefix("smart:") ? Store.SmartList(rawValue: String(target.dropFirst(6))).map(GroupedView.smart)
                    : list(named: target, session).map { .list($0.id) }
                if let view, let choice = Grouping(rawValue: value), Grouping.choices(smart: view.smart).contains(choice) { session.pickGrouping(view, choice) }
                else { problems.append("\(step): no such view or grouping") }
            case "tap":
                // A tap on the row's checkbox: the same path as a finger (Session.tapComplete).
                if let t = task(named: target, session) { session.tapComplete(t, pause: 0.5) }
            case "command":
                // ⌘K, type the query, Return: the top match on the open to-do.
                if let first = session.commands(matching: arg).first { session.runCommand(first.id) }
            case "open-commands":
                // ⌘K itself, left open.
                session.showCommandBar = true
            case "background-refresh":
                // bin/ios-check background_refresh: once the script has sent the app to the
                // background, a background refresh as iOS runs one (BackgroundSync.handle).
                await backgroundRefresh(session)
            case "signal":
                // Tells a waiting script the screen is open (Documents/automation-signal).
                ScriptSignal.tell("automation-signal")
            case "remote":
                // Another device (the script, as the same person) changes things while this screen
                // is open: tell it to go, wait until it says it's done, then for what it did to arrive
                // here by itself (pushed, not asked for); then one more walk, so all of it is in.
                // "remote:presence" waits for who's here instead (presence isn't in the store).
                let changes = session.changeCount, present = session.present
                if await ScriptSignal.wait(for: "remote-done", atMost: 60, after: { ScriptSignal.tell("automation-signal") }) {
                    let end = Date().addingTimeInterval(15)
                    func arrived() -> Bool { arg == "presence" ? session.present != present : session.changeCount != changes }
                    while !arrived(), Date() < end { await Settle.change(session, within: end.timeIntervalSinceNow) }
                    if !arrived() { problems.append("\(step): nothing arrived from the other device") }
                    await session.syncNow()
                } else {
                    problems.append("\(step): the script never said it was done")
                }
            case "route":
                // Open a screen now (changes can then arrive while it's showing); a list's add field is then its.
                await open(route: arg, session)
                if arg.hasPrefix("list:") { currentList = list(named: String(arg.dropFirst(5)), session)?.id }
                if arg.hasPrefix("task:"), task(named: String(arg.dropFirst(5)), session) == nil { problems.append("route:\(arg): no such to-do") }
            case "measured":
                // Waits until the open detail has drawn these parts ("measured:card,bubble"), up to 15 seconds.
                let names = arg.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                var drawn = false
                for _ in 0..<150 {
                    drawn = names.allSatisfy { DetailMeasure.frames[$0] != nil }
                    if drawn { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if !drawn { problems.append("measured:\(arg): not drawn (\(DetailMeasure.frames.keys.sorted().joined(separator: ",")))") }
            case "open-folder":
                // A folder on the home screen open (as a tap on it does), by its title.
                if let item = ((try? session.store.sidebar()) ?? []).first(where: {
                    switch $0 {
                    case .privateFolder(let f, _): f.title == arg
                    case .sharedFolder(let f, _, _): f.title == arg
                    case .list: false
                    }
                }) {
                    session.openFolders.insert(item.id)
                } else {
                    problems.append("\(step): no folder called \(arg)")
                }
            case "paste-image":
                // A picture on the pasteboard (the run's own, Session.pasteboard), as one copied from
                // Messages carries it: the image and its file's address as text; then Paste in the open
                // page's first field (the edit menu's Paste calls the same paste(_:)), the caret at `arg`.
                let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { c in
                    UIColor.systemOrange.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
                }
                Session.pasteboard.items = [[UTType.png.identifier: image.pngData() ?? Data(),
                                             UTType.utf8PlainText.identifier: "file:///var/mobile/Library/SMS/Attachments/PNG%20image.png"]]
                var field: PageTextView?
                func find(_ view: UIView) { if field == nil, let p = view as? PageTextView { field = p } else { view.subviews.forEach(find) } }
                for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) { scene.windows.forEach(find) }
                if let field {
                    field.becomeFirstResponder()
                    if let at = Int(arg) { field.selectedRange = NSRange(location: min(at, field.text.utf16.count), length: 0) }
                    if !field.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil) { problems.append("\(step): Paste isn't offered") }
                    field.paste(nil)
                } else {
                    problems.append("\(step): no page field on screen")
                }
            case "wait":
                // Settled and quiet, at most this long (not a pause: it ends as soon as that's so).
                await Settle.calm(session, atMost: Double(Int(arg) ?? 300) / 1000)
            default:
                break
            }
            // A write made on the engine directly is sent soon, as Session.perform's is, not left for the
            // next interval. (Only those: an edit in the app that doesn't ask for a sync should show.)
            if engineSteps.contains(verb) { await session.coordinator.nudge() }
            // What the step started is done: no fixed pause.
            if !(await Settle.step(session)) { problems.append("\(step): never settled (\(session.status))") }
        }
        session.automationStep = "last sync"
        await session.syncNow()
        await Settle.step(session)
        session.automationStep = "publish"
        session.publishNow()
        session.automationStep = "report"
        await writeReport(session, problems: problems, countNotifications: script.actions.contains("remind:"))
        endHold()
        // The account is gone and the app signing out: no route to open, nothing more to draw.
        if session.accountDeleted { return ScriptSignal.tell("automation-drawn") }

        session.automationStep = "route"
        await open(route: script.route, session)
        await Settle.step(session)
        session.automationDone = true
        await Settle.drain()
        // What UIKit draws that the store doesn't say (the search field's font): for a check that differs.
        writeDrawn()
        // The screen is drawn: the script takes its screenshot now.
        ScriptSignal.tell("automation-drawn")
    }

    /// Background time automation holds while it works in the background.
    static var hold = UIBackgroundTaskIdentifier.invalid
    /// The last "invite" (what Invite People would say) and "make-link", for the report.
    static var invited: (problems: [String], emailed: String?) = ([], nil)
    static var madeLink: String?

    static func endHold() {
        guard hold != .invalid else { return }
        UIApplication.shared.endBackgroundTask(hold)
        hold = .invalid
    }

    /// A BGTask stand-in: the simulator has no background refresh, so the check
    /// hands `BackgroundSync.handle` this and watches what it's told.
    final class FakeRefreshTask: RefreshTask {
        var expirationHandler: (() -> Void)?
        var success: Bool?
        var completions = 0
        var waiting: CheckedContinuation<Void, Never>?
        func setTaskCompleted(success: Bool) {
            self.success = success
            completions += 1
            waiting?.resume()
            waiting = nil
        }
        /// Until `setTaskCompleted`.
        func completed() async {
            if success != nil { return }
            await withCheckedContinuation { waiting = $0 }
        }
    }

    /// Resumes a continuation once, however often it's asked.
    final class Once {
        var continuation: CheckedContinuation<Void, Never>?
        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    /// Another device: a store of its own (in memory) and a socket of its own,
    /// signed in as the same account. The app's own store learns of what it
    /// adds only by syncing. It signs in and syncs while the app is in front
    /// (`start`), so in the background it only adds and sends (`add`): under
    /// load a first sync in a cold process can take most of the app's 30 seconds.
    final class OtherDevice {
        let store: Store
        let engine: SyncEngine
        let transport: SocketTransport

        init(_ session: Session) throws {
            let account = session.account
            transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
            store = try Store()
            engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        }

        func start() async throws { try await engine.sync() }

        /// A to-do due today (so the widget shows it) in the Inbox, sent to the server; then it signs off.
        func add(_ title: String) async throws {
            defer { Task { [transport] in await transport.disconnect() } }
            guard let inbox = try store.fetchAll(ListRecord.self).first(where: { $0.title == "Inbox" }) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "no Inbox on the other device"])
            }
            _ = try await engine.createTask(listID: inbox.id, title: title, dueDate: Store.localDate())
            // Sent, and no walk after: one request, not twenty, in the app's background time.
            try await engine.pushPending()
            if try store.hasPending() {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "the other device's to-do wasn't sent"])
            }
        }
    }

    /// Waits (in the background, holding background time of its own, as a real
    /// refresh task has) until the script has sent the app to the background and
    /// its sync on the way out is done. Then another device adds a to-do (in this
    /// process, `OtherDevice`: a script doing it takes seconds of the app's 30
    /// under load), and a background refresh runs the way iOS would. What the
    /// store held before and after goes to Documents/automation-refresh-report.json.
    /// Every wait is woken by an event (the way to the background, the sync, the
    /// task's completion), never a timer.
    static func backgroundRefresh(_ session: Session) async {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        func titles() -> [JSONValue] { ((try? session.store.fetchAll(TaskRecord.self)) ?? []).map { .string($0.title) } }
        // Each step, for a check that fails (Documents/automation-refresh-steps). Not the background
        // time left: asking for it waits on RunningBoard, which under load can hold the main thread.
        var steps = ""
        func step(_ what: String) {
            steps += "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(what)\n"
            try? Data(steps.utf8).write(to: documents.appendingPathComponent("automation-refresh-steps"))
        }
        // Another device, signed in and synced while the app is in front.
        var other: OtherDevice?
        do {
            other = try OtherDevice(session)
            try await other?.start()
        } catch {
            step("the other device couldn't sign in: \(error)")
        }
        // On the way to the background: background time of its own until the report is
        // written (iOS gives about 30 seconds), and on with the waiting.
        let left = Once()
        step("waiting for the background")
        await withCheckedContinuation { continuation in
            left.continuation = continuation
            session.willLeave = {
                hold = UIApplication.shared.beginBackgroundTask(withName: "automation") { step("background time ran out"); endHold() }
                left.resume()
            }
            // Ready: the script sends the app to the background now.
            try? Data().write(to: documents.appendingPathComponent("automation-signal"))
        }
        session.willLeave = nil
        step("in the background; waiting for the sync on the way out")
        await session.leavingSync?.value
        try? Data().write(to: documents.appendingPathComponent("automation-backgrounded"))
        step("synced on the way out; another device adds a to-do")
        do {
            try await other?.add("Added while away")
            step("added on another device")
        } catch {
            step("another device couldn't add: \(error)")
        }
        let connectedBefore = await session.coordinator.transport.client.isConnected
        let before = titles()
        let task = FakeRefreshTask()
        BackgroundSync.handle(task)
        await task.completed()
        var report: [String: JSONValue] = [
            "app_state": .string(UIApplication.shared.applicationState == .background ? "background" : "front"),
            "connected_before": .bool(connectedBefore),
            "connected_after": .bool(await session.coordinator.transport.client.isConnected),
            "titles_before": .array(before),
            "titles_after": .array(titles()),
            "success": task.success.map(JSONValue.bool) ?? .null,
            "completions": .number(Double(task.completions)),
            "widget": .array((WidgetSnapshot.load()?.items ?? []).map { .string($0.title) }),
        ]
        step("refreshed (success: \(task.success.map(String.init) ?? "none"))")
        report["steps"] = .string(steps)
        try? JSONEncoder().encode(JSONValue.object(report)).write(to: documents.appendingPathComponent("automation-refresh-report.json"), options: .atomic)
        // The report is written: the app may be suspended now, as after a real refresh.
        endHold()
    }

    /// The open chat's messages and what its agents are doing, as they're drawn.
    static func chatLines(_ session: Session) -> [String] {
        guard let id = session.path.lazy.compactMap({ if case .chat(let id) = $0 { id } else { nil } }).first,
              let pane = (try? session.store.chatPane(list: id)) ?? nil else { return [] }
        return pane.messages.map { "\($0.author): \(CommentText.plain($0.text))" } + pane.statuses.map { "\($0.agent.name) – \($0.text)" }
    }

    /// Opens a screen by name (WX_ROUTE at the end, or a `route:` action mid-script).
    static func open(route: String?, _ session: Session) async {
        // Setting what's already showing is no change (re-setting would re-present it).
        func go(_ path: [Destination]) { if session.path != path { session.path = path } }
        switch route {
        case let r? where r.hasPrefix("list:"):
            if let l = list(named: String(r.dropFirst(5)), session) { go([.list(l.id)]) }
        case let r? where r.hasPrefix("smart:"):
            if let kind = Store.SmartList(rawValue: String(r.dropFirst(6))) { go([.smart(kind)]) }
        case let r? where r.hasPrefix("saved:"):
            if let s = saved(named: String(r.dropFirst(6)), session) { go([.saved(s.id)]) }
        case let r? where r.hasPrefix("query:"):
            // A search that isn't kept ("query:due:today milk").
            session.search(String(r.dropFirst(6)))
        case let r? where r.hasPrefix("overview:") || r.hasPrefix("all-lists:") || r.hasPrefix("search-lists:"):
            // An iPhone's list pulled down ("overview:Trip"), at its last card ("all-lists:Trip"), or twice ("search-lists:Trip").
            let parts = r.split(separator: ":", maxSplits: 1).map(String.init)
            guard let l = list(named: parts[1], session) else { break }
            go([.list(l.id)])
            await Settle.drain()
            session.pullDeck(to: parts[0] == "search-lists" ? .search : .overview)
            if parts[0] == "all-lists", !session.deck.onAll { session.moveDeck(to: openListsMost) }
        case let r? where r.hasPrefix("task:"):
            if let t = task(named: String(r.dropFirst(5)), session) { go([.list(t.listID), .task(t.id)]) }
        case let r? where r.hasPrefix("in:"):
            // A to-do opened from a smart list ("in:agents:Buy milk").
            let parts = r.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let kind = Store.SmartList(rawValue: parts[1]), let t = task(named: parts[2], session) { go([.smart(kind), .task(t.id)]) }
        case let r? where r.hasPrefix("chat:"):
            // A list's chat, by the list's title.
            guard let l = list(named: String(r.dropFirst(5)), session) else { break }
            // (In a first sync a list comes before its people, and without them it has no chat yet.)
            for _ in 0..<100 where !session.hasChat(l.id) { try? await Task.sleep(for: .milliseconds(100)) }
            go([.list(l.id), .chat(l.id)])
        case let r? where r.hasPrefix("chat-beside:"):
            // A to-do with its list's chat open ("chat-beside:Buy milk").
            guard let t = task(named: String(r.dropFirst(12)), session) else { break }
            for _ in 0..<100 where !session.hasChat(t.listID) { try? await Task.sleep(for: .milliseconds(100)) }
            go([.list(t.listID), .chat(t.listID), .task(t.id)])
        case let r? where r.hasPrefix("history:"):
            // A to-do's History (its ⋯ menu's History…), by title.
            if let t = task(named: String(r.dropFirst(8)), session) {
                go([.list(t.listID), .task(t.id)])
                await Settle.drain()
                if session.showHistoryFor != t.id { session.showHistoryFor = t.id }
            }
        case "trash"?: go([.trash])
        case let r? where r.hasPrefix("folder-invitation:"):
            // A shared folder you're invited to, by its title.
            let title = String(r.dropFirst(18))
            if let m = ((try? session.store.myFolderMemberships()) ?? []).first(where: { m in
                !m.isAccepted && ((try? session.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title == title
            }) { go([.folderInvitation(m.id)]) }
        case "home"?:
            go([])
        case "activity"?:
            if !session.showActivity { session.showActivity = true }
        case "app-settings"?:
            if !session.showSettings { session.showSettings = true }
        case let r? where r.hasPrefix("settings:"):
            // A page of Settings ("settings:appearance"), as its row opens it.
            // "settings:agents/connect-app", "settings:agents/app=Claude" and "settings:agents/agent=Claude" are pages under Agents.
            var path: [SettingsPage] = []
            for part in r.dropFirst(9).split(separator: "/") {
                let value = part.split(separator: "=", maxSplits: 1).map(String.init)
                if let page = SettingsPage.named.first(where: { $0.name == value[0] }) { path.append(page) }
                else if value.count == 2, value[0] == "agent", let a = (try? await session.engine.agents(server: session.account.server))?.first(where: { $0.name == value[1] }) { path.append(.agent(a.id)) }
                else if value.count == 2, value[0] == "app", let a = (try? await session.engine.mcpConnections())?.apps.first(where: { $0.mode == .self && $0.name == value[1] }) { path.append(.app(a.id)) }
            }
            if !session.showSettings { session.showSettings = true }
            if session.settingsPath != path { session.settingsPath = path }
        case let r? where r.hasPrefix("sharing:"):
            // A list's sharing sheet (as a tap on its people does), by the list's title; "List|To-do"
            // over that to-do, open beside the list (the iPad's screenshot: not an empty detail behind it).
            let names = r.dropFirst(8).split(separator: "|", maxSplits: 1).map(String.init)
            if let l = list(named: names.first ?? "", session), session.sharing != .list(l.id) {
                let open = names.count > 1 ? task(named: names[1], session).map { [Destination.task($0.id)] } ?? [] : []
                go([.list(l.id)] + open)
                await Settle.drain()
                session.sharing = .list(l.id)
            }
        case let r? where r.hasPrefix("leave:"):
            // A list's ⋯ ▸ Delete List… (Leave List…, Leave Folder…), as a tap there does: the alert asking first.
            if let l = list(named: String(r.dropFirst(6)), session), !(session.path == [.list(l.id)] && session.askingToLeave == l.id) {
                go([.list(l.id)])
                await Settle.drain()
                session.askingToLeave = l.id
            }
        case let r? where r.hasPrefix("listHistory:"):
            // A list's ⋯ ▸ Show History.
            if let l = list(named: String(r.dropFirst(12)), session), !(session.path == [.list(l.id)] && session.showListHistory == l.id) {
                go([.list(l.id)])
                await Settle.drain()
                session.showListHistory = l.id
            }
        default:
            break
        }
    }

    /// Documents/automation-drawn.json: the search fields on screen as UIKit has them (font,
    /// size, transform, frame), which the store can't say. For a state oracle that differs there.
    @MainActor static func writeDrawn() {
        var fields: [JSONValue] = []
        // The page's writing as drawn: each line's font (the theme's design, or the system's).
        var pageFonts: [JSONValue] = []
        func walk(_ view: UIView) {
            if let page = view as? PageTextView, page.attributedText.length > 0,
               let font = page.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont {
                pageFonts.append(.string(font.fontName))
            }
            if let field = view as? UISearchTextField {
                let font = field.attributedPlaceholder?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                fields.append(.object([
                    "font": .string(field.font.map { "\($0.fontName) \($0.pointSize)" } ?? ""),
                    "placeholder_font": .string(font.map { "\($0.fontName) \($0.pointSize)" } ?? ""),
                    "transform": .string("\(field.transform) \(field.superview?.transform ?? .identity)"),
                    "frame": .string("\(field.convert(field.bounds, to: nil))"),
                    "traits": .string("\(field.traitCollection.preferredContentSizeCategory.rawValue) \(field.traitCollection.legibilityWeight.rawValue)"),
                ]))
            }
            if let label = view as? UILabel, label.text?.hasPrefix("Search") == true || label.attributedText?.string.hasPrefix("Search") == true {                let font = label.attributedText.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil } ?? label.font
                let kern = label.attributedText.flatMap { $0.length > 0 ? $0.attribute(.kern, at: 0, effectiveRange: nil) : nil }
                fields.append(.object([
                    "label": .string("\(type(of: label)) in \(label.superview.map { "\(type(of: $0))" } ?? "")"),
                    "font": .string(font.map { "\($0.fontName) \($0.pointSize)" } ?? ""),
                    "kern": .string("\(kern ?? "none")"),
                    "frame": .string("\(label.convert(label.bounds, to: nil))"),
                    "transform": .string("\(label.transform) \(label.layer.contentsScale)"),
                ]))
            }
            view.subviews.forEach(walk)
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) { scene.windows.forEach(walk) }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("automation-drawn.json")
        let scale = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first ?? 3
        try? JSONEncoder().encode(JSONValue.object(["search_fields": .array(fields), "page_fonts": .array(pageFonts), "layout": DetailMeasure.report, "scale": .number(Double(scale))])).write(to: url, options: .atomic)
    }

    /// Writes what the app knows to Documents/automation-report.json, for checks
    /// that read it back with `simctl get_app_container`.
    static func writeReport(_ session: Session, problems: [String] = [], countNotifications: Bool) async {
        let store = session.store
        let tasks = (try? store.fetchAll(TaskRecord.self)) ?? []
        let report: [String: JSONValue] = [
            "user_id": .string(session.me),
            "lists": .array(((try? store.lists()) ?? []).map { .string($0.displayName) }),
            // The home screen's smart lists, in order, as it draws them.
            "smart_lists": .array(((try? store.visibleSmartLists()) ?? []).map { .string($0.0.title) }),
            // The Trash as TrashView draws it; nil when it isn't on the home screen.
            "trash": (try? store.showsTrash()) == true ? .array(trash(session).map(JSONValue.string)) : .null,
            "trash_ask": session.trashAsk.map { .string($0.question.ask + " " + $0.question.message) } ?? .null,
            "guest": .bool(session.isGuest),
            // The Report or Block sheet's question (null when closed), how the last one ended, and who's blocked.
            "reporting": session.reporting.map { .string($0.intro) } ?? .null,
            "report_outcome": session.reportOutcome.map { .string($0) } ?? .null,
            "blocks": .array(BlockedPeople.rows(session.store).map { .object(["name": .string($0.name), "email": .string($0.email ?? "")]) }),
            "path_depth": .number(Double(session.path.count)),
            // The name step's sheet: the guess it shows, or null when it isn't asking.
            "ask_name": session.askName.map { .string($0) } ?? .null,
            "my_email": .string(session.email),
            "keep_problem": session.keepProblem.map(JSONValue.string) ?? .null,
            "deletion_code_sent_to": session.deletionCodeSent.map { .string($0.email) } ?? .null,
            "deletion_problem": session.deletionProblem.map(JSONValue.string) ?? .null,
            "account_deleted": .bool(session.accountDeleted),
            // Settings ▸ Send Diagnostic Report: the text shown (null when closed), the code it got, or why not.
            "diagnostic_text": session.diagnosticText.map(JSONValue.string) ?? .null,
            "diagnostic_code": session.diagnosticCode.map(JSONValue.string) ?? .null,
            "diagnostic_problem": session.diagnosticProblem.map(JSONValue.string) ?? .null,
            "diagnostic_support": session.diagnosticSupport.map(JSONValue.string) ?? .null,
            "diagnostic_sheet_shown": .bool(session.diagnosticSheetShown),
            "open_tasks": .number(Double(tasks.filter { !$0.completed }.count)),
            "task_titles": .array(tasks.map { .string($0.title) }),
            // Today: what's in it, and what it looks for.
            "smart_titles": .array(((try? session.store.smartList(.today)) ?? []).map { .string($0.title) }),
            "smart_query": .string(((try? session.store.query(.today)) ?? ItemQuery()).text),
            // The saved searches as the home screen draws them, and the open search's field: its pills, "|", what's typed.
            "saved_searches": .array(((try? store.countedSearches()) ?? []).map { .string("\($0.search.emoji ?? "") \($0.search.name) \($0.count)") }),
            "query": selection(session).flatMap(session.openQuery).map { edit in
                let words = QueryWords(store)
                return .string(edit.query.pills.map(words.label).joined(separator: ", ") + "|" + edit.typing.text.trimmingCharacters(in: .whitespaces))
            } ?? .null,
            // The last "invite": what didn't go out, and who was emailed a link; the last "make-link".
            "invite_problems": .array(Self.invited.problems.map { .string($0) }),
            "invite_emailed": Self.invited.emailed.map { .string($0) } ?? .null,
            "made_link": Self.madeLink.map { .string($0) } ?? .null,
            // Only when the script set a reminder: after a boot iOS's notification service can take
            // 10 minutes or more to answer, and every report waited for it.
            "pending_notifications": countNotifications ? .number(Double(await Notifications.shared.pendingCount())) : .null,
            "badge": .number(Double((try? store.badgeCount()) ?? 0)),
            "search": .array(session.searchQuery.isEmpty ? [] : (session.searchQuery.hasPrefix("#") ? ((try? store.tagged(session.searchQuery)) ?? []) : ((try? store.search(session.searchQuery)) ?? []).map(\.task)).map { .string($0.title) }),
            "pending_changes": .bool((try? store.hasPending()) ?? false),
            "comments": .array(((try? store.fetchAll(CommentRecord.self)) ?? []).map { .string($0.text) }),
            "pages": .array(((try? store.fetchAll(PageRecord.self)) ?? []).map { .string($0.plainText) }),
            "files": .array(((try? store.fetchAll(FileRecord.self)) ?? []).map { .string("\($0.name) \($0.contentType)") }),
            "subtasks": .array(((try? store.fetchAll(SubtaskRecord.self)) ?? []).map { .string($0.title) }),
            "reminders": .number(Double(((try? store.fetchAll(ReminderRecord.self)) ?? []).count)),
            "due_dates": .array(tasks.compactMap(\.dueDate).map { .string($0) }),
            "links": .array(((try? store.fetchAll(LinkRecord.self)) ?? []).map { .string($0.label) }),
            "link_urls": .array(((try? store.fetchAll(LinkRecord.self)) ?? []).map { .string($0.url) }),
            "version": .number(Double(session.version)),
            // Settings ▸ Agents (the model its views draw from), secrets reduced to their shape.
            "settings_open": .bool(session.showSettings),
            "settings_page": .string(session.settingsPath.last?.name ?? ""),
            "agents_pane": {
                let pane = session.agentsPane
                let id = pane.lastAgentID ?? ""
                let shown = pane.session.shown(id)
                return .object([
                    "places": .array(((try? session.store.places(ofAgent: id, me: session.me)) ?? []).map { .string($0.title) }),
                    "token_shown": .bool(shown.token?.isEmpty == false),
                    "copied": .string(shown.copied ?? ""),
                    "confirm": .string({
                        switch pane.session.confirming(id) {
                        case .delete?: "delete"
                        case .addTo(let p)?: "add " + p.title
                        case .takeOff(let p)?: "remove " + p.title
                        default: ""
                        }
                    }()),
                    "errors": .array(AgentsPaneSession.Control.allCases.compactMap { pane.session.error($0, $0 == .add ? "" : id) }.map(JSONValue.string)),
                    "clipboard": .string((UIPasteboard.general.string ?? "")
                        .replacing(/--token [^\s`]+/, with: "--token <token>").replacing(/\/mcp\/[A-Za-z0-9_-]+/, with: "/mcp/<secret>")),
                ])
            }(),
            "open_list": .string({
                switch session.path.first {
                case .list(let id)?: return session.list(id).map { $0.displayName } ?? ""
                case .smart(let kind)?: return kind.title
                case .trash?: return TrashWords.title
                case .saved(let id)?: return session.name(of: .saved(id))
                case .search?: return "Search"
                default: return ""
                }
            }()),
            // An iPhone's lists at hand, in order, and the overview's stage (DeckModel).
            "at_hand": .array((session.atHand?.open ?? []).map { .string(session.name(of: $0)) }),
            "deck_stage": .number(session.deck.stage.depth),
            // The shared folder whose invitation is open, by title ("" when none is).
            "open_folder_invitation": .string({
                guard case .folderInvitation(let id)? = session.path.first,
                      let m = ((try? session.store.myFolderMemberships()) ?? []).first(where: { $0.id == id }) else { return "" }
                return ((try? session.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title ?? ""
            }()),
            "focus_add": .bool(session.focusAdd),
            "open_task": .string({ if case .task(let id)? = session.path.last { return session.task(id)?.title ?? "" }; return "" }()),
            // The chat that's open: its list, its lines as drawn, and what's in the box ("" and none when it's closed);
            // and what the open list shows of its closed one.
            "open_chat": .string(session.path.lazy.compactMap { if case .chat(let id) = $0 { session.list(id)?.displayName } else { nil } }.first ?? ""),
            "chat_lines": .array(chatLines(session).map(JSONValue.string)),
            "chat_box": .string(session.path.lazy.compactMap { if case .chat(let id) = $0 { session.chat.draft(id).markdown } else { nil } }.first ?? ""),
            "chat_glance": .string({
                guard case .list(let id)? = session.path.first, session.path.count == 1, let glance = session.chat.glance(id, store: store, now: Date()) else { return "" }
                return "\(session.userName(glance.userID)): \(glance.words ?? "") \(glance.unread)"
            }()),
            "share_lists": .array(SharedInbox.lists().map { .string($0.title) }),
            "spotlight": .number(Double(SpotlightIndex.shared.update(store))),
            "widget": .array((WidgetSnapshot.load()?.items ?? []).map { .string($0.title) }),
            // How each to-do's row looks, from the same function the view draws with.
            "rows": .object(Dictionary(tasks.map { t in
                let state = TaskRowState(task: t, pending: session.pendingCompletions)
                return (t.title, JSONValue.object(["checked": .bool(state.checked), "struck": .bool(state.struck), "completing": .bool(state.completing), "completed": .bool(t.completed)]))
            }, uniquingKeysWith: { a, _ in a })),
            // Where the open item's detail draws its parts (DetailMeasure), in the card's points.
            "detail_layout": DetailMeasure.report,
            "comment_field": DetailMeasure.commentField.map { .string($0) } ?? .null,
            "agents": .array(((try? store.fetchAll(UserRecord.self)) ?? []).filter(\.isAgent).map { .string($0.name) }),
            // What Copy Link left on the run's own pasteboard, and the toast showing.
            "pasteboard": .string(Session.pasteboard.string ?? ""),
            "pasteboard_url": .string(Session.pasteboard.url?.absoluteString ?? ""),
            "toast": .string(session.toast?.message ?? ""),
            "ids": .object(Dictionary(tasks.map { ($0.title, JSONValue.string($0.id)) }, uniquingKeysWith: { a, _ in a })),
            "automation_problems": .array(problems.map(JSONValue.string)),
            // The open list or smart list's open rows as Group By sections them ("# Today", then titles).
            "row_lines": .array(rowLines(session).map(JSONValue.string)),
            "row_accessories": .object(rowAccessories(session)),
            // Its ⋯ menu as the view draws it (WxCore ListMenu): titles, "-" between sections, a submenu's
            // choices as "Group By>Tag ✓"; whether the pill row shows (PillRow); the Delete or Leave asked.
            "list_menu": .array(listMenu(session).map(JSONValue.string)),
            "pill_row": .bool(selection(session).map { PillRow.shows(session, selection: $0) } ?? false),
            // The filter pills (PillRow.bar, as TasksView draws them): each pill's words, "*" on a picked one, "×" first while there is one; and the filter that applies.
            "filter_pills": .array((selection(session).flatMap { PillRow.bar(session, selection: $0) }).map { bar in
                (bar.clears ? ["×"] : []) + bar.pills.map { $0.label + ($0.on ? "*" : "") }
            }.map { $0.map(JSONValue.string) } ?? []),
            "filter_on": .string(selection(session).flatMap { PillRow.bar(session, selection: $0) }?.selected.id ?? ""),
            // The Group by button at the row's end (WxCore GroupPill, as TasksView draws it): its label, on, and its menu's choices.
            "group_pill": groupPill(session),
            "restored_ask": .string(session.restoredServer ?? ""),
            "leave_ask": .string(session.askingToLeave.flatMap { ListLeaveAsk.make(session, listID: $0) }.map { $0.title + " | " + $0.message + " | " + $0.button } ?? ""),
        ]
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("automation-report.json")
        try? JSONEncoder().encode(JSONValue.object(report)).write(to: url, options: .atomic)
    }

    static func saved(named name: String, _ session: Session) -> SavedSearch? {
        ((try? session.store.savedSearches()) ?? []).first { $0.title == name || $0.name == name }
    }

    /// An unanswered invitation is open (TasksView.invitation): no pills, no ⋯.
    static func isInvitation(_ selection: TaskSelection, _ session: Session) -> Bool {
        guard case .list(let id) = selection else { return false }
        return ((try? session.store.myMemberships()) ?? []).contains { $0.listID == id && !$0.isAccepted }
    }

    /// The Group by pill as TasksView draws it: none ({}) without the pill row.
    static func groupPill(_ session: Session) -> JSONValue {
        guard let selection = selection(session), !isInvitation(selection, session),
              let pill = GroupPill.make(pillRow: PillRow.shows(session, selection: selection), smart: selection.smartKind, chosen: session.chosenGrouping(selection.groupedView), overdue: session.groupingOverdue(selection.smartKind))
        else { return .object([:]) }
        return .object(["label": .string(pill.accessibilityLabel), "on": .bool(pill.on),
                        "choices": .array(pill.choices.map { .string($0.label + ($0 == pill.applied ? " ✓" : "")) })])
    }

    /// The open view (Group by's) and the to-dos it groups (its open ones; Completed's, completed), from the path.
    static func groupingView(_ session: Session) -> (view: GroupedView, smart: Store.SmartList?, open: [TaskRecord])? {
        switch session.path.first {
        case .list(let id)?: return (.list(id), nil, ((try? session.store.sortedTasks(inList: id)) ?? []).filter { !$0.completed })
        case .smart(.agents)?: return (.smart(.agents), .agents, (try? session.store.agentsList(session.agentsScope, query: session.openQuery(.smart(.agents))?.query)) ?? [])
        case .smart(let kind)?: return (.smart(kind), kind, ((try? session.store.smartList(kind, query: session.openQuery(.smart(kind))?.query)) ?? []).filter { $0.completed == (kind == .completed) })
        case .saved?, .search?:
            guard let selection = session.path.first?.selection, let query = session.openQuery(selection)?.query else { return nil }
            let done = query.pills.contains(.completed)
            return (selection.groupedView, nil, ((try? session.store.items(query)) ?? []).filter { $0.completed == done })
        default: return nil
        }
    }

    static func rowLines(_ session: Session) -> [String] {
        guard var view = groupingView(session) else { return [] }
        // The filter pill picked, as TasksView applies it (a list, or Today).
        if let selection = selection(session), ItemFilter.filters(smart: selection.smartKind), let chosen = session.itemFilters[selection.filterKey] {
            let filter = ItemFilter.applied(chosen, for: view.open, smart: selection.smartKind, store: session.store)
            if filter != .all { view.open = view.open.filter { filter.matches($0, store: session.store) } }
        }
        let by = session.grouping(view.view)
        guard let groups = session.groupedRows(view.open, by: by, isList: { if case .list = view.view { true } else { false } }(), smart: view.smart) else { return view.open.map(\.title) }
        // As the list draws them: a folded group (SectionFolds) only as its heading, marked.
        return groups.flatMap { g in
            let folded: Bool = session.sectionFolds.folded(view.view, by, section: g.id)
            let owner: String = g.owner.map { " " + $0 } ?? ""
            let heading: String = "# " + g.title + owner + (folded ? " (folded)" : "")
            let titles: [String] = folded ? [] : g.rows.map(\.task.title)
            return [heading] + titles
        }
    }

    /// What each row shows after its title, as the list draws it ("list: Trip", "assignee", "date: Today"):
    /// grouped, from Session.groupedRows ("heading › title"); not, as the list makes an ungrouped row.
    static func rowAccessories(_ session: Session) -> [String: JSONValue] {
        guard let view = groupingView(session) else { return [:] }
        func words(_ c: TaskRowContent) -> JSONValue {
            .array(([c.listName.map { "list: " + $0 }, c.task.assigneeID.map { _ in "assignee" }, c.dateDescription.map { "date: " + $0 }].compactMap { $0 }).map(JSONValue.string))
        }
        let by = session.grouping(view.view)
        if let groups = session.groupedRows(view.open, by: by, isList: { if case .list = view.view { true } else { false } }(), smart: view.smart) {
            return Dictionary(groups.flatMap { g in g.rows.map { (g.title + " › " + $0.task.title, words($0)) } }, uniquingKeysWith: { a, _ in a })
        }
        return Dictionary(view.open.map { ($0.title, words(session.rowContent($0, showList: view.smart != nil, smart: view.smart))) }, uniquingKeysWith: { a, _ in a })
    }

    static func trash(_ session: Session) -> [String] {
        guard let content = try? TrashContent.make(session.store) else { return [] }
        let open = session.trashed
        return content.lines(open: open, unfolded: session.unfoldedInTrash) + (content.rows.first { $0.id == open }.map { $0.lines((try? TrashReading.lines($0, session.store)) ?? []) } ?? [])
    }

    /// The open view, as the list view has it.
    static func selection(_ session: Session) -> TaskSelection? {
        session.path.first?.selection
    }

    /// The open view's ⋯ menu as ListOptionsMenu draws it.
    static func listMenu(_ session: Session) -> [String] {
        guard let selection = selection(session), selection.menuSubject(session) != nil else { return [] }
        let invited: Bool = { if case .list(let id) = selection { ((try? session.store.myMemberships()) ?? []).contains { $0.listID == id && !$0.isAccepted } } else { false } }()
        if invited { return [] }
        var out: [String] = []
        for (i, section) in ListOptionsMenu.sections(selection, session).enumerated() {
            if i > 0 { out.append("-") }
            for item in section {
                out.append(item.title)
                switch item {
                case .groupBy:
                    let on = session.grouping(selection.groupedView)
                    out += Grouping.choices(smart: selection.smartKind).map { "Group By>" + $0.label + ($0 == on ? " ✓" : "") }
                case .sortBy:
                    guard case .list(let id) = selection else { break }
                    let inbox = session.list(id)?.isInbox == true
                    let on = ListMenu.checkedSort(((try? session.store.preference(forList: id)) ?? nil)?.sort, inbox: inbox)
                    out += ListMenu.sortChoices(inbox: inbox).map { "Sort By>" + ListOptionsMenu.sentence($0.title) + ($0.value == on ? " ✓" : "") }
                default:
                    break
                }
            }
        }
        return out
    }

    static func list(named name: String, _ session: Session) -> ListRecord? {
        (try? session.store.lists())?.first { $0.title == name || ($0.isInbox && name == "Inbox") }
    }

    static func task(named title: String, _ session: Session) -> TaskRecord? {
        (try? session.store.fetchAll(TaskRecord.self))?.first { $0.title == title || $0.id == title }
    }
}
