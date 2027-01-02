import ArgumentParser
import Foundation
import WxCore

/// `wx`: a profile given before the command (`wx -p claude lists`) counts as
/// if it came after it, for every command (it becomes $WX_PROFILE).
@main
enum Main {
    static func main() async {
        useSystemCertificates()
        let (profile, rest) = GlobalProfile.split(Array(CommandLine.arguments.dropFirst()))
        if let profile { setenv("WX_PROFILE", profile, 1) }
        do {
            var command = try WX.parseAsRoot(rest)
            if var async = command as? AsyncParsableCommand { try await async.run() } else { try command.run() }
        } catch {
            // The system's own network errors are long, and not for people.
            WX.exit(withError: unreachable(error).map { CLIError($0) } ?? error)
        }
    }
}

/// What to say when the server can't be reached, or nil when that isn't what went wrong.
func unreachable(_ error: Error) -> String? {
    if case SyncEngine.EngineError.offline = error { return nil }
    guard UserFacingError.isUnreachable(error) else { return nil }
    return "Couldn't reach the server. Check the connection, and that the server is running."
}

/// `-p NAME`, `--profile NAME` or `--profile=NAME` before the first command
/// word: taken out, so `wx -p claude lists` works like `wx lists -p claude`.
enum GlobalProfile {
    /// Takes `-p X` (or `--profile X`, `--profile=X`) from before the command or between its
    /// words: `wx -p X page write …` and `wx page -p X write …` both mean `wx page write …` as
    /// X. (ArgumentParser gives an option between the words to the group, and `page`'s default
    /// subcommand then took `write` as its argument: "Unexpected argument".) After the last
    /// command word it's the command's own option, as before.
    static func split(_ args: [String], root: ParsableCommand.Type = WX.self) -> (profile: String?, rest: [String]) {
        var profile: String?
        var rest: [String] = []
        var command: ParsableCommand.Type? = root
        var i = 0
        while i < args.count {
            let a = args[i]
            if (a == "-p" || a == "--profile"), i + 1 < args.count {
                profile = args[i + 1]
                i += 2
            } else if a.hasPrefix("--profile=") {
                profile = String(a.dropFirst("--profile=".count))
                i += 1
            } else if let sub = command?.configuration.subcommands.first(where: { $0._commandName == a }) {
                rest.append(a)
                command = sub.configuration.subcommands.isEmpty ? nil : sub
                i += 1
            } else {
                break
            }
            if command == nil { break }
        }
        return (profile, rest + args[i...])
    }
}

struct WX: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wx",
        abstract: "Wxnderlist from the terminal. Each --profile is a separate device with its own local store.",
        version: WxVersion.described(),
        subcommands: [
            Login.self, Logout.self, Profiles.self,
            Lists.self, ListCommand.self, Folders.self, FolderCommand.self, Tasks.self,
            Add.self, Edit.self, Complete.self, Move.self, Remove.self, Reorder.self, Sort.self, Order.self,
            Share.self, Invites.self, Accept.self, Leave.self, Members.self, Role.self, RemoveMember.self, Me.self,
            ShowTask.self, SubtaskCommand.self, ItemCommand.self, PresenceCommand.self, InviteLinkCommand.self, JoinCommand.self, PageCommand.self, CommentCommand.self, ChatCommand.self, Activity.self, Conversations.self,
            Attach.self, Files.self, Download.self, Remind.self, Reminders.self, Search.self, Tag.self, Undo.self, TrashCommand.self, Copy.self, Export.self, BackupCommand.self, UrlCommand.self, AccountCommand.self, MCP.self, DevicesCommand.self, SecurityCommand.self, HistoryCommand.self, RestoreCommand.self, Picture.self, AgentCommand.self, CalendarCommand.self, MailURLCommand.self, ImportWunderlist.self, ImportCommand.self,
            Settings.self, SetSetting.self, Badge.self,
            SmartListCommand<TodayKind>.self, SmartListCommand<TomorrowKind>.self, SmartListCommand<StarredKind>.self,
            SmartListCommand<AssignedKind>.self, SmartListCommand<AgentsKind>.self, SmartListCommand<AllKind>.self, SmartListCommand<CompletedKind>.self,
            Sync.self, Walk.self, Show.self, Pending.self, Offline.self, Watch.self, SkillCommand.self,
        ]
    )
}

// MARK: - Shared options and helpers

struct Common: ParsableArguments {
    @Option(name: .shortAndLong, help: "Profile (device) to use. Defaults to $WX_PROFILE or \"default\".")
    var profile: String = ProcessInfo.processInfo.environment["WX_PROFILE"].flatMap { $0.isEmpty ? nil : $0 } ?? "default"

    @Flag(help: "Print JSON instead of text.")
    var json = false

    @Flag(name: .customLong("no-sync"), help: "Don't sync before and after the command.")
    var noSync = false
}

/// An opened profile: store, transport and engine.
struct Session {
    let name: String
    let profile: Profile
    let engine: SyncEngine
    let transport: SocketTransport
    var store: Store { engine.store }

    static func open(_ common: Common) async throws -> Session {
        let profile = try Profile.load(common.profile)
        let transport = SocketTransport(baseURL: try address(profile.server), token: profile.token, userID: profile.userID)
        let engine = try SyncEngine(store: try Store(path: Profile.storePath(common.profile)), transport: transport, userID: profile.userID)
        await engine.setOffline(profile.offline)
        return Session(name: common.profile, profile: profile, engine: engine, transport: transport)
    }

    func sync(_ common: Common) async throws {
        guard !common.noSync, !profile.offline else { return }
        try await engine.sync()
    }

    /// The sync after adding something. It's saved on this device either way, with its own id:
    /// if sending fails it goes with the next sync, so adding it again would make two. Says so
    /// (on stderr) rather than failing; true when it was sent.
    @discardableResult
    func syncSaved(_ common: Common) async -> Bool {
        do {
            try await sync(common)
            return true
        } catch {
            FileHandle.standardError.write(Data("Saved on this device, not sent yet (\(error)). It's sent with the next sync: don't add it again.\n".utf8))
            return false
        }
    }

    /// A to-do as `--json` prints it: its row, its short id (the 8 characters text output
    /// shows: the end of the id) and its subtasks' counts.
    func taskJSON(_ t: TaskRecord) throws -> [String: JSONValue] {
        var object = try t.json()
        let progress = try store.subtaskProgress(forTask: t.id)
        object["short_id"] = .string(short(t.id))
        object["subtasks_done"] = .number(Double(progress.done))
        object["subtasks_total"] = .number(Double(progress.total))
        return object
    }

    func close() async { await transport.disconnect() }

    /// Whom `--assign` names: an email (unambiguous, the safest) or a name, of the list's people
    /// (on the list or through its shared folder; an agent is added to the list first, as anyone).
    /// "me" is whoever this profile signed in as (a person, or an agent signed in as itself).
    /// Nil for "none".
    func assignee(_ query: String, inList listID: String) async throws -> String? {
        if query == "none" { return nil }
        let agents = (try? await engine.agents()) ?? []
        let members = try store.people(inList: listID).compactMap { id in
            try agents.first { $0.user.id == id }?.user ?? store.fetch(UserRecord.self, id: id)
        }
        return try Self.pickAssignee(query, me: profile.userID, members: members)
    }

    /// Which of `members` `query` names: "me" (or "@me"), an email or a name, case ignored.
    static func pickAssignee(_ query: String, me: String, members: [UserRecord]) throws -> String {
        let q = query.hasPrefix("@") ? String(query.dropFirst()) : query
        if q.caseInsensitiveCompare("me") == .orderedSame {
            guard members.contains(where: { $0.id == me }) else { throw CLIError("You aren't a member of this to-do's list") }
            return me
        }
        let matches = members.filter {
            $0.email.caseInsensitiveCompare(q) == .orderedSame || $0.name.caseInsensitiveCompare(q) == .orderedSame
        }
        guard let user = matches.first else { throw CLIError("No member of this to-do's list matching \(query)") }
        guard matches.count == 1 else { throw CLIError("\(query) matches several members; use an email") }
        return user.id
    }

    /// Finds a list by id (or its start or end), title, or name without its emoji (WxCore `ListLookup`).
    func list(_ query: String) throws -> ListRecord {
        let found = ListLookup.find(query, in: try store.fetchAll(ListRecord.self)) { matchesID($0, $1) }
        let matches = found.matches
        guard let first = matches.first else {
            let close = found.suggestions.map { "\"\($0.displayName)\" (\(short($0.id)))" }
            throw CLIError("No list matching \"\(query)\"" + (close.isEmpty ? "" : ". Did you mean \(close.joined(separator: " or "))?"))
        }
        guard matches.count == 1 else { throw CLIError("\"\(query)\" matches \(matches.count) lists; use an id") }
        return first
    }

    /// Finds a to-do by its link (wx://task/…, the web's address), id, id prefix/suffix, or title.
    func task(_ query: String) throws -> TaskRecord {
        let matches = TaskLink.matching(query, in: try store.fetchAll(TaskRecord.self))
        guard let first = matches.first else { throw CLIError("No to-do matching \"\(query)\"") }
        guard matches.count == 1 else { throw CLIError("\"\(query)\" matches \(matches.count) to-dos; use an id") }
        return first
    }

    enum Folder {
        case privateFolder(PrivateFolderRecord)
        case sharedFolder(SharedFolderRecord)
    }

    /// Finds a private or shared folder by title (case-insensitive) or id prefix/suffix.
    func folder(_ query: String) throws -> Folder {
        let q = query.lowercased()
        let privates = try store.fetchAll(PrivateFolderRecord.self).filter { $0.title.lowercased() == q || matchesID($0.id, query) }
        let shareds = try store.fetchAll(SharedFolderRecord.self).filter { $0.title.lowercased() == q || matchesID($0.id, query) }
        switch (privates.count, shareds.count) {
        case (1, 0): return .privateFolder(privates[0])
        case (0, 1): return .sharedFolder(shareds[0])
        case (0, 0): throw CLIError("No folder matching \"\(query)\"")
        default: throw CLIError("\"\(query)\" matches several folders; use an id")
        }
    }

    func membership(_ query: String) throws -> MembershipRecord {
        let all = try store.fetchAll(MembershipRecord.self)
        if let m = all.first(where: { matchesID($0.id, query) }) { return m }
        // An invitation by the list's name.
        let mine = all.filter { $0.userID == profile.userID && !$0.isAccepted }
        if let m = mine.first(where: { ((try? store.fetch(ListRecord.self, id: $0.listID)) ?? nil)?.title.caseInsensitiveCompare(query) == .orderedSame }) { return m }
        throw CLIError("No membership matching \"\(query)\"")
    }

    func userName(_ id: String?) -> String {
        guard let id, let user = try? store.fetch(UserRecord.self, id: id) else { return id.map(short) ?? "" }
        return user.name
    }
}

/// UUIDv7s start with a timestamp, so the random tail tells them apart.
func short(_ id: String) -> String { String(id.suffix(8)) }

func matchesID(_ id: String, _ query: String) -> Bool {
    query.count >= 4 && (id.hasPrefix(query) || id.hasSuffix(query))
}

func printJSON(_ value: JSONValue) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self))
}

/// Runs a command body with a session, closing the socket afterwards.
func withSession(_ common: Common, _ body: (Session) async throws -> Void) async throws {
    let session = try await Session.open(common)
    defer { _Concurrency.Task { await session.close() } }
    do {
        try await body(session)
    } catch let error as ApiError {
        throw CLIError("Server said \(error.status): \(error.body)")
    }
    await session.close()
}

// MARK: - Account

struct Login: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Sign in with a code sent to your email, or as one of your agents, and save a profile.",
        discussion: "With --link, a sign-in link signs you in: the one in the email, from whoever runs the server, or from Settings ▸ Account ▸ Add a Device. With --email, a code is sent to you (new emails get an account). With --agent, wx signs in as one of your agents: you allow it in your browser, on this computer or (the link and code it prints) any other.")
    @OptionGroup var common: Common
    @Option(help: "A sign-in link, whole and in quotes. It says which server and account; you're asked before anything happens.") var link: String?
    @Flag(name: .shortAndLong, help: "With --link: don't ask, for scripts.") var yes = false
    @Option var email: String?
    @Option(help: "Your name, for a new account (left out, it's your email's first part; change it any time with `wx me --name`).") var name: String?
    @Option(help: "The code from the email (asked for if left out).") var code: String?
    @Option(help: "Sign in as one of your agents (its name or id; or a new name), allowed by you in a browser. Nothing to type here.") var agent: String?
    @Flag(help: "With --agent: only print the link and code, to open on another device. Over SSH that's what happens anyway.") var noBrowser = false
    @Option(help: "A device token instead, for scripts (an agent's, from an app's settings).") var token: String?
    @Flag(help: "The development server on this Mac (\(LoginServer.developmentURL)) when no --server is given, with its sign-in without a code.") var dev = false
    @Option(help: "The server's address, or \"default\" for ours (\(ServerChoice.productionURL)). Required (or $WX_SERVER_URL) unless --dev.") var server: String?

    func run() async throws {
        if let link { return try await signIn(withLink: link) }
        let base: URL
        do { base = try LoginServer.resolve(server: server, environment: ProcessInfo.processInfo.environment["WX_SERVER_URL"], dev: dev) }
        catch { throw CLIError(error.description) }
        let server = base.absoluteString
        do {
            try await signIn(base, server)
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError(LoginServer.describe(error, server: server, withToken: token != nil))
        }
    }

    func validate() throws {
        if [email, agent, token].compactMap({ $0 }).count > 1 { throw ValidationError("Give one of --email, --agent and --token.") }
        if link != nil, dev || [email, agent, token, code, name, server].contains(where: { $0 != nil }) {
            throw ValidationError("--link says the server and the account: leave out --server, --email and the rest.")
        }
        if yes && link == nil { throw ValidationError("--yes goes with --link.") }
        if noBrowser && agent == nil { throw ValidationError("--no-browser goes with --agent.") }
    }

    /// `--link`: says whose link it is and asks, then signs in. The link isn't used up by asking.
    func signIn(withLink text: String) async throws {
        guard let link = SignInLink(text) else { throw CLIError("That isn't a sign-in link. Give it whole and in quotes: --link \"https://wx.example.com/sign_in/…\"") }
        let signedIn: SignedIn
        let email: String
        do {
            email = try await EmailAuth.email(of: link)
            // Never over another account's profile: it has its own copy of the lists, perhaps with changes not sent yet.
            if let existing = try? Profile.load(common.profile), existing.server != link.server || existing.email.lowercased() != email.lowercased() {
                throw CLIError("The profile \"\(common.profile)\" is signed in to \(existing.server) as \(existing.email), so nothing changed. Give this one its own with -p <name>, or `wx logout -p \(common.profile)` first.")
            }
            if !yes {
                print("Sign in to \(link.serverName) as \(email), on profile \"\(common.profile)\"? [y/N] ", terminator: "")
                fflush(nil)  // every stream: Linux has no `stdout` Swift can name
                guard ["y", "yes"].contains(readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? "") else {
                    throw CLIError("Nothing changed; the link still works. For scripts, add --yes.")
                }
            }
            signedIn = try await EmailAuth.signIn(with: link, device: "wx (\(common.profile))")
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError(link.describe(error))
        }
        try Profile(server: link.server, email: signedIn.email ?? email, token: signedIn.session.token, userID: signedIn.session.userID).save(common.profile)
        try await signedInAs(signedIn.email ?? email, named: signedIn.newAccount ? signedIn.name : nil)
    }

    func signInAsAgent(_ agent: String, _ base: URL, _ server: String) async throws {
        // Never over your own profile: `-p` left out, or mistyped, would sign you out of it.
        let existing = try? Profile.load(common.profile)
        if let existing, !existing.isAgent {
            throw CLIError("The profile \"\(common.profile)\" is signed in as \(existing.email), a person. Give the agent its own with -p <name>.")
        }
        let request: AgentSignIn.Request
        do { request = try await AgentSignIn.start(baseURL: base, agent: agent, device: Self.computer) }
        catch let error as ApiError where error.status == 404 {
            throw CLIError("\(server) can't do this yet (404): it's older than this wx, or isn't a Wxnderlist server. For an older one, make a token in Settings ▸ Agents and use --token.")
        }
        #if os(Linux)
        let linux = true
        #else
        let linux = false
        #endif
        let open = AgentSignIn.opensBrowser(noBrowser: noBrowser, environment: ProcessInfo.processInfo.environment, linux: linux)
        // A coding agent reads this from a file or pipe while wx waits: write it now, not when a buffer fills.
        FileHandle.standardOutput.write(Data((AgentSignIn.instructions(request, opened: open) + "\n").utf8))
        if open { Self.openInBrowser(request.url, linux: linux) }

        switch try await AgentSignIn.wait(for: request) {
        case .allowed: break
        case .denied: throw CLIError("You didn't allow it, so nothing changed.")
        case .expired, .waiting: throw CLIError("Nobody allowed it in time, so nothing changed. Run it again for a new code.")
        }
        let me = try await HTTPTransport(baseURL: base, token: request.token).request("GET", "/user", [:])["object"]
        guard let id = me?["id"]?.stringValue, let address = me?["email"]?.stringValue else { throw CLIError("That didn't work on \(server). Run it again for a new code.") }
        // The profile is another agent's, with its own copy of the lists (and perhaps changes not sent yet).
        if let existing, existing.userID != id || existing.server != server {
            try? await EmailAuth.signOut(baseURL: base, token: request.token)
            throw CLIError("The profile \"\(common.profile)\" is already another agent's, so nothing changed. Use another -p <name>, or `wx logout -p \(common.profile)` first.")
        }
        try Profile(server: server, email: address, token: request.token, userID: id).save(common.profile)
        try await withSession(common) { s in
            try await s.engine.sync()
            let lists = try s.store.lists().filter { !$0.isInbox }.count
            print("Signed in as \(me?["name"]?.stringValue ?? agent) on profile \"\(common.profile)\". \(lists == 0 ? "It isn't in any list yet: share one with it." : "\(lists) list\(lists == 1 ? "" : "s").")")
        }
    }

    /// What the page and the agent's sign-ins call this computer.
    static var computer: String {
        #if os(macOS)
        if let name = Host.current().localizedName, !name.isEmpty { return name }
        #endif
        let host = ProcessInfo.processInfo.hostName
        return host.hasSuffix(".local") ? String(host.dropLast(6)) : host
    }

    static func openInBrowser(_ url: URL, linux: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [linux ? "xdg-open" : "/usr/bin/open", url.absoluteString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // It didn't open: the link is printed.
        try? process.run()
    }

    func signIn(_ base: URL, _ server: String) async throws {
        if let agent { return try await signInAsAgent(agent, base, server) }
        if let token {
            let me = try await HTTPTransport(baseURL: base, token: token).request("GET", "/user", [:])["object"]
            guard let id = me?["id"]?.stringValue, let address = me?["email"]?.stringValue else { throw CLIError("That token doesn't work on \(server).") }
            try Profile(server: server, email: address, token: token, userID: id).save(common.profile)
            print("Saved profile \"\(common.profile)\" for \(me?["name"]?.stringValue ?? address) on \(server).")
            return
        }
        guard let email else { throw CLIError("Give --link or --email, or --agent to sign in as one of your agents.") }
        let session: DevAuth.Session
        var named: String? = nil
        if dev {
            session = try await DevAuth.signIn(baseURL: base, email: email, name: name)
        } else {
            var code = self.code
            if code == nil {
                let started = try await EmailAuth.start(baseURL: base, email: email)
                if let devCode = started.devCode {
                    print("Development server: using code \(devCode) from the reply.")
                    code = devCode
                } else {
                    print(started.message.map { $0 + " Code: " } ?? "We emailed a code to \(email). Code: ", terminator: "")
                    code = readLine()?.trimmingCharacters(in: .whitespaces)
                }
            }
            guard let code, !code.isEmpty else { throw CLIError("No code; nothing changed.") }
            do {
                // --name still names a new account at the code step (the server honours it); without it,
                // a new account gets the email's local part, said below with how to change it.
                let signedIn = name != nil
                    ? SignedIn(session: try await EmailAuth.verify(baseURL: base, email: email, code: code, name: name, device: "wx (\(common.profile))"))
                    : try await EmailAuth.verifyCode(baseURL: base, email: email, code: code, device: "wx (\(common.profile))")
                session = signedIn.session
                if signedIn.newAccount { named = signedIn.name }
            } catch let error as ApiError where error.status == 401 {
                throw CLIError(error.body["error"]?.stringValue == "wrong_code" ? "That code isn't right." : "That code has expired; run login again for a new one.")
            }
        }
        try Profile(server: server, email: email, token: session.token, userID: session.userID).save(common.profile)
        try await signedInAs(email, named: named)
    }

    func signedInAs(_ email: String, named: String?) async throws {
        try await withSession(common) { s in
            try await s.engine.sync()
            print("Signed in as \(email) on profile \"\(common.profile)\". \(try s.store.lists().count) lists.")
            if let named { print("A new account, called \(named). To change it: wx me -p \(common.profile) --name \"Your Name\"") }
        }
    }
}

struct Profiles: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List or rename saved profiles.",
        subcommands: [ListProfiles.self, RenameProfile.self], defaultSubcommand: ListProfiles.self)

    struct ListProfiles: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List saved profiles.")
        func run() async throws {
            for name in Profile.all() {
                guard let p = try? Profile.load(name) else { continue }
                print("\(name)\t\(p.email)\t\(p.offline ? "offline" : "online")\t\(p.server)")
            }
        }
    }

    struct RenameProfile: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rename",
            abstract: "Rename a profile (its sign-in and store move with it). Stop any `wx watch` on it first.")
        @Argument(help: "The profile's name now.") var old: String
        @Argument(help: "Its new name.") var new: String

        func run() async throws {
            try Profile.rename(old, to: new)
            print("Renamed profile \"\(old)\" to \"\(new)\". Use -p \(new) from now on.")
        }
    }
}

// MARK: - Lists

struct Lists: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show your sidebar: folders and lists.")
    @OptionGroup var common: Common

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            if common.json { return printJSON(.array(try s.store.lists().map { .object(try $0.json()) })) }

            func line(_ list: ListRecord, indent: String) throws -> String {
                let open = try s.store.tasks(inList: list.id).filter { !$0.completed }.count
                let members = try s.store.memberships(ofList: list.id).filter(\.isAccepted).count
                let shared = members > 1 ? "  (shared, \(members))" : ""
                return "\(indent)\(short(list.id))  \(list.title)  [\(open)]\(shared)"
            }

            for (kind, count) in try s.store.visibleSmartLists() {
                print("·         \(kind.title)  [\(count)]   (wx \(kind.rawValue))")
            }
            for item in try s.store.sidebar() {
                switch item {
                case .list(let list, _):
                    print(try line(list, indent: ""))
                case .privateFolder(let folder, let lists):
                    print("\(short(folder.id))  \(folder.title)/")
                    for list in lists { print(try line(list, indent: "    ")) }
                case .sharedFolder(let folder, _, let lists):
                    let members = try s.store.memberships(ofFolder: folder.id).filter(\.isAccepted).count
                    print("\(short(folder.id))  \(folder.title)/  (shared folder, \(members))")
                    for list in lists { print(try line(list, indent: "    ")) }
                }
            }
        }
    }
}

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list", abstract: "Create, rename, move or delete a list.",
        subcommands: [AddList.self, RenameList.self, DuplicateList.self, RestoreList.self, MoveList.self, RemoveList.self])

    struct AddList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Make a list.", discussion: "--json prints the new list: one object (id, title, position, …). --print-id prints only its id.")
        @OptionGroup var common: Common
        @Argument var title: String
        @Flag(name: .customLong("print-id"), help: "Print only the new list's id.") var printID = false
        @Option(help: "Create it inside this folder (private or shared).") var folder: String?
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let list: ListRecord
                switch try folder.map(s.folder) {
                case nil: list = try await s.engine.createList(title: title)
                case .privateFolder(let f)?: list = try await s.engine.createList(title: title, inPrivateFolder: f.id)
                case .sharedFolder(let f)?: list = try await s.engine.createList(title: title, inSharedFolder: f.id)
                }
                try await s.sync(common)
                if printID { return print(list.id) }
                if common.json, let saved = try s.store.fetch(ListRecord.self, id: list.id) { return printJSON(.object(try saved.json())) }
                print("Created \(short(list.id))  \(title)")
            }
        }
    }

    struct DuplicateList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "duplicate", abstract: "Copy a list's open to-dos (with their pages, subtasks and links) into a new list of your own.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Option var title: String?
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let id = try await s.engine.duplicateList(try s.list(list).id, title: title)
                let copy = try s.store.fetch(ListRecord.self, id: id)
                print("Created \(short(id))  \(copy?.title ?? "")  (\(try s.store.tasks(inList: id).count) to-dos)")
            }
        }
    }

    struct RestoreList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "restore", abstract: "Put a list back the way it was after a history entry (wx history --list).")
        @OptionGroup var common: Common
        @Argument var list: String
        @Option(help: "A history entry id: the list goes back to that moment.") var to: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let id = try s.list(list).id
                guard let entry = try await s.engine.history(list: id).first(where: { $0.id == to || $0.id.hasSuffix(to) }) else {
                    throw CLIError("No history entry \(to) in that list (wx history --list \(list)).")
                }
                try await s.engine.restoreList(id, to: entry.at)
                print("Restored \(try s.list(list).title) to \(entry.at.shortTimestamp).")
            }
        }
    }

    struct MoveList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "mv",
            abstract: "Move a list into a folder or back to the top. Moving into or out of a shared folder changes who can see it.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Option var folder: String?
        @Flag(help: "Move it out of any folder.") var top = false
        @Flag(help: "Go ahead when people would gain or lose access.") var yes = false

        func run() async throws {
            guard (folder == nil) != !top else { throw CLIError("Give --folder <folder> or --top") }
            try await withSession(common) { s in
                try await s.sync(common)
                let list = try s.list(self.list)
                let target = try folder.map(s.folder)

                // Into or out of a shared folder: the server moves it, after showing who's affected.
                let destShared: String? = if case .sharedFolder(let f)? = target { f.id } else { nil }
                if list.sharedFolderID != destShared, list.sharedFolderID != nil || destShared != nil {
                    let change = try await s.engine.accessChange(list: list.id, toSharedFolder: destShared)
                    if !change.gains.isEmpty { print("Will gain access: " + change.gains.map(\.email).joined(separator: ", ")) }
                    if !change.loses.isEmpty { print("Will lose access: " + change.loses.map(\.email).joined(separator: ", ")) }
                    if !(change.gains.isEmpty && change.loses.isEmpty) && !yes {
                        throw CLIError("Not moved. Run again with --yes to go ahead.")
                    }
                    try await s.engine.moveList(list.id, toSharedFolder: destShared)
                }

                // Private folders are personal placement.
                if case .privateFolder(let f)? = target {
                    try await s.engine.placeList(list.id, inPrivateFolder: f.id)
                } else if top, try s.store.myMemberships().first(where: { $0.listID == list.id })?.privateFolderID != nil {
                    try await s.engine.placeList(list.id, inPrivateFolder: nil)
                }
                try await s.sync(common)
                print("Moved \(list.title).")
            }
        }
    }

    struct RenameList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rename", abstract: "Rename a list.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Argument var title: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.renameList(try s.list(list).id, title: title)
                try await s.sync(common)
            }
        }
    }

    struct RemoveList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rm", abstract: "Delete a list and its to-dos, for everyone on it.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Flag(help: "Confirm deleting a list others are on.") var yes = false
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let l = try s.list(list)
                let others = try s.store.memberships(ofList: l.id).filter { $0.userID != s.profile.userID }.count
                guard yes || (others == 0 && l.sharedFolderID == nil) else {
                    throw CLIError("This deletes \(l.title) and its to-dos for everyone on it. Run again with --yes.")
                }
                try await s.engine.deleteList(l.id)
                try await s.sync(common)
            }
        }
    }
}

// MARK: - To-dos

struct Tasks: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the to-dos in a list.")
    @OptionGroup var common: Common
    @Argument var list: String = "Inbox"
    @Flag(help: "Include completed to-dos.") var all = false

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let list = try s.list(self.list)
            let tasks = try s.store.sortedTasks(inList: list.id).filter { all || !$0.completed }
            if common.json { return printJSON(.array(try tasks.map { .object(try s.taskJSON($0)) })) }
            print(list.title)
            for t in tasks {
                var line = "  \(t.completed ? "[x]" : "[ ]") \(short(t.id))  \(t.title)"
                if t.starred { line += "  ★" }
                if let due = t.dueDate { line += "  due \(due)" }
                if t.assigneeID != nil { line += "  → \(s.userName(t.assigneeID))" }
                if let status = try s.store.agentStatus(for: t) { line += " (\(status.label.lowercased()))" }
                let progress = try s.store.subtaskProgress(forTask: t.id)
                if progress.total > 0 { line += "  ☑ \(progress.done)/\(progress.total)" }
                let unread = try s.store.unreadCount(forTask: t.id)
                if unread > 0 { line += "  💬 \(unread)" }
                let files = try s.store.files(forTask: t.id).count
                if files > 0 { line += "  📎 \(files)" }
                if t.revision <= 0 { line += "  (unsynced)" }
                print(line)
            }
        }
    }
}

struct Add: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Add a to-do. Dates, times, repeats and * are understood: \"call mom tomorrow at 5pm #family\".",
        discussion: "--json prints the new to-do: one object, as `wx tasks --json` prints each (id, short_id, list_id, title, position, starred, completed, due_date, …). --print-id prints only its id.")
    @OptionGroup var common: Common
    @Argument var list: String
    @Argument var title: String
    @Flag var star = false
    @Flag(name: .customLong("print-id"), help: "Print only the new to-do's id.") var printID = false
    @Option(help: "Due date: YYYY-MM-DD, or a day like \"tomorrow\", \"fri\" or \"dec 3\".") var due: String?
    @Flag(help: "Take the title exactly as typed (also when the smart_dates setting is off).") var literal = false
    @Option(help: "Assign it: \"me\", an email (unambiguous, best for scripts and agents) or a name, of someone in the list (an agent too, once added: wx agent add).") var assign: String?

    func run() async throws {
        let due = try due.map { try parseDue($0) }
        try await withSession(common) { s in
            try await s.sync(common)
            // Like the apps: with smart_dates off, titles are taken as typed.
            let smartDatesOff = try s.store.setting("smart_dates") == "false"
            let literal = literal || smartDatesOff
            let parsed = literal ? QuickAdd(title: title) : QuickAdd.parse(title)
            let listID = try s.list(list).id
            // "@Helper plan the snacks" assigns it to that member (an agent works it).
            let (title, atMention) = literal ? (parsed.title, nil) : try s.store.mention(parsed.title, inList: listID)
            // Checked before adding: a typo in --assign adds nothing.
            let assigned = try await assign.asyncMap { try await s.assignee($0, inList: listID) } ?? nil
            let mentioned = assigned ?? atMention
            let task = try await s.engine.createTask(
                listID: listID, title: title, starred: star || parsed.starred, dueDate: due ?? parsed.dueDate)
            if parsed.recurrenceType != nil || mentioned != nil {
                try await s.engine.updateTask(task.id) { r in
                    if let type = parsed.recurrenceType {
                        r.recurrenceType = type
                        r.recurrenceInterval = parsed.recurrenceInterval
                        r.recurrenceDays = type == "week" ? parsed.recurrenceDays : nil
                    }
                    if let mentioned { r.assigneeID = mentioned }
                }
            }
            if let at = parsed.remindAt { try await s.engine.setReminder(task: task.id, at: at) }
            await s.syncSaved(common)
            if printID { return print(task.id) }
            if common.json, let saved = try s.store.fetch(TaskRecord.self, id: task.id) { return printJSON(.object(try s.taskJSON(saved))) }
            let understood = parsed.summary + (mentioned.map { ", for \(s.userName($0))" } ?? "")
            print("Added \(short(task.id))  \(title)\(understood.isEmpty ? "" : "  (\(understood.hasPrefix(", ") ? String(understood.dropFirst(2)) : understood))")")
        }
    }
}

struct Edit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Change a to-do.")
    @OptionGroup var common: Common
    @Argument var task: String
    @Option var title: String?
    @Option(help: "Due date: YYYY-MM-DD, a day like \"tomorrow\", \"fri\" or \"dec 3\", or \"none\" (clears the date, its repeat and your reminder, like the apps' Clear).") var due: String?
    @Flag(inversion: .prefixedNo) var star: Bool?
    @Option(help: "Assignee: \"me\", an email (unambiguous, best for scripts and agents) or a name, of a member of the to-do's list, or \"none\".") var assign: String?
    @Option(help: "Repeat: day, week, month or year, optionally :N (week:2 = every two weeks), weekly on days (week:mon,thu or week:2:mon,thu), or \"none\".") var `repeat`: String?
    @Option(help: "What a repeat counts from: \"due\" (its due date, the usual) or \"completion\" (the day it's completed).") var repeatFrom: String?

    func run() async throws {
        if let repeatFrom, repeatFrom != "due", repeatFrom != "completion" { throw CLIError("--repeat-from takes due or completion") }
        var recurrence: When.Repeat? = nil
        if let rep = `repeat` {
            guard let parsed = When.Repeat.parse(rep) else {
                throw CLIError("Use day, week, month or year, optionally :N (1 to 99), weekly days like week:mon,thu, or none")
            }
            recurrence = parsed
        }
        let clearDue = due == "none"
        if clearDue, let rep = `repeat`, rep != "none" { throw CLIError("--due none also clears the repeat; leave out --repeat") }
        let due: String? = clearDue ? nil : try due.map { try parseDue($0) }
        let finalRecurrence = clearDue ? When.Repeat(type: nil, interval: nil) : recurrence
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.task(task)
            if repeatFrom != nil, clearDue || (recurrence.map { $0.type == nil } ?? (t.recurrenceType == nil)) {
                throw CLIError("It doesn't repeat; give --repeat too")
            }
            if finalRecurrence?.type != nil, repeatFrom != "completion", t.dueDate == nil, due == nil, !clearDue {
                print("Note: a repeating to-do counts from its due date; with none, the next one counts from today.")
            }
            var assignee: String?? = nil
            if let assign { assignee = .some(try await s.assignee(assign, inList: t.listID)) }
            let (title, due, star, from) = (title, due, star, repeatFrom)
            let finalAssignee = assignee
            try await s.engine.updateTask(t.id) { r in
                if let title { r.title = title }
                if clearDue { r.dueDate = nil } else if let due { r.dueDate = due }
                if let star { r.starred = star }
                if let finalAssignee { r.assigneeID = finalAssignee }
                if let finalRecurrence {
                    r.recurrenceType = finalRecurrence.type
                    r.recurrenceInterval = finalRecurrence.interval
                    r.recurrenceDays = finalRecurrence.days
                }
                if let from { r.recurrenceFrom = from == "completion" ? TaskRecord.fromCompletion : nil }
                if r.recurrenceType == nil { r.recurrenceFrom = nil }
            }
            if clearDue { try await s.engine.clearReminder(task: t.id) }
            try await s.sync(common)
        }
    }
}

struct Complete: AsyncParsableCommand {
    // "done" first: a shell guard can take a command starting `complete` for the shell's own builtin.
    static let configuration = CommandConfiguration(commandName: "done", abstract: "Complete to-dos (or --undo). Also `wx complete`.", aliases: ["complete"])
    @OptionGroup var common: Common
    @Argument(help: "One or more to-dos.") var tasks: [String]
    @Flag var undo = false
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for id in try s.tasks(tasks) { try await s.engine.completeTask(id, !undo) }
            try await s.sync(common)
        }
    }
}

struct Move: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Move to-dos to another list (the last argument). They keep their ids.")
    @OptionGroup var common: Common
    @Argument(help: "One or more to-dos, then the list.") var arguments: [String]
    func run() async throws {
        guard arguments.count >= 2, let list = arguments.last else { throw CLIError("Give one or more to-dos and then a list") }
        try await withSession(common) { s in
            try await s.sync(common)
            let listID = try s.list(list).id
            for id in try s.tasks(Array(arguments.dropLast())) { try await s.engine.moveTask(id, toList: listID) }
            try await s.sync(common)
        }
    }
}

struct Remove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Delete to-dos. `wx undo` brings the last one back; `wx trash` has the rest.")
    @OptionGroup var common: Common
    @Argument(help: "One or more to-dos.") var tasks: [String]
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for id in try s.tasks(tasks) { try await s.engine.deleteTask(id) }
            try await s.sync(common)
        }
    }
}

// MARK: - Sharing

struct Share: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Invite someone to a list (needs the server). Without an email, shows people you work with who aren't on it yet.")
    @OptionGroup var common: Common
    @Argument var list: String
    @Argument var email: String?
    @Option(help: "owner, admin, editor, commenter or viewer") var role = "editor"
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let listID = try s.list(list).id
            guard let email else {
                let people = try s.store.peopleYouWorkWith(notIn: .list(listID))
                if common.json { return printJSON(.array(people.map { .object(["id": .string($0.id), "name": .string($0.name), "email": .string($0.email)]) })) }
                if people.isEmpty { return print("No suggestions. Give an email: wx share \(list) someone@example.com") }
                print("People you work with:")
                for p in people { print("  \(p.name)  \(p.email)") }
                return
            }
            switch try await s.engine.invite(email: email, toList: listID, role: role) {
            case .member(let m): print("Invited \(email) as \(role) (membership \(short(m.id)))")
            case .emailed(let address): print("Nobody uses \(address) for Wxnderlist yet: emailed them an invitation, with a link to join as \(role).")
            }
        }
    }
}

struct Invites: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show pending invitations to lists and shared folders.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for m in try s.store.myMemberships() where !m.isAccepted {
                let title = (try? s.store.fetch(ListRecord.self, id: m.listID))??.title ?? short(m.listID)
                print("\(short(m.id))  list \(title)  from \(s.userName(m.invitedByID))  as \(m.role)")
            }
            for m in try s.store.myFolderMemberships() where !m.isAccepted {
                let title = (try? s.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID))??.title ?? short(m.sharedFolderID)
                print("\(short(m.id))  folder \(title)  from \(s.userName(m.invitedByID))  as \(m.role)")
            }
        }
    }
}

struct Accept: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Accept an invitation (to a list or a shared folder).")
    @OptionGroup var common: Common
    @Argument var membership: String
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            if let folderMembership = try s.store.fetchAll(FolderMembershipRecord.self).first(where: { matchesID($0.id, membership) }) {
                try await s.engine.acceptFolderInvite(membershipID: folderMembership.id)
            } else {
                try await s.engine.acceptInvite(membershipID: try s.membership(membership).id)
            }
            try await s.sync(common)
            try await s.sync(common)
        }
    }
}

struct Leave: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Leave a list or shared folder, or decline its invitation.")
    @OptionGroup var common: Common
    @Argument(help: "A list or a shared folder.") var target: String
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            if case .sharedFolder(let folder)? = try? s.folder(target) {
                guard let mine = try s.store.myFolderMemberships().first(where: { $0.sharedFolderID == folder.id }) else {
                    throw CLIError("You're not a member of \(folder.title)")
                }
                try await s.engine.removeFolderMembership(mine.id)
            } else {
                let list = try s.list(target)
                guard let mine = try s.store.myMemberships().first(where: { $0.listID == list.id }) else {
                    throw CLIError("\(list.title) is shared through its folder; leave the folder instead")
                }
                try await s.engine.removeMembership(mine.id)
            }
            try await s.sync(common)
        }
    }
}

// MARK: - Folders

struct Folders: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show your folders.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            for f in try s.store.fetchAll(PrivateFolderRecord.self) {
                print("\(short(f.id))  \(f.title)  (private)")
            }
            for m in try s.store.myFolderMemberships() where m.isAccepted {
                guard let f = try s.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID) else { continue }
                let members = try s.store.memberships(ofFolder: f.id).filter(\.isAccepted).count
                print("\(short(f.id))  \(f.title)  (shared, \(members), you're \(m.role))")
            }
        }
    }
}

struct FolderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "folder", abstract: "Create, rename, share or delete a folder.",
        subcommands: [AddFolder.self, RenameFolder.self, ShareFolder.self, RemoveFolder.self])

    struct AddFolder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Create a private folder (or --shared).")
        @OptionGroup var common: Common
        @Argument var title: String
        @Flag var shared = false
        func run() async throws {
            try await withSession(common) { s in
                let id = shared ? try await s.engine.createSharedFolder(title: title).id : try await s.engine.createPrivateFolder(title: title).id
                try await s.sync(common)
                print("Created \(shared ? "shared" : "private") folder \(short(id))  \(title)")
            }
        }
    }

    struct RenameFolder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rename", abstract: "Rename a folder.")
        @OptionGroup var common: Common
        @Argument var folder: String
        @Argument var title: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                switch try s.folder(folder) {
                case .privateFolder(let f): try await s.engine.renamePrivateFolder(f.id, title: title)
                case .sharedFolder(let f): try await s.engine.renameSharedFolder(f.id, title: title)
                }
                try await s.sync(common)
            }
        }
    }

    struct ShareFolder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "share",
            abstract: "Invite someone to a folder. A private folder becomes shared first; lists you don't own stay out.")
        @OptionGroup var common: Common
        @Argument var folder: String
        @Argument var email: String
        @Option(help: "owner, admin, editor, commenter or viewer") var role = "editor"
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let folderID: String
                switch try s.folder(folder) {
                case .sharedFolder(let f):
                    folderID = f.id
                case .privateFolder(let f):
                    let (shared, skipped) = try await s.engine.sharePrivateFolder(f.id)
                    folderID = shared.id
                    print("\(f.title) is now a shared folder.")
                    for id in skipped {
                        let title = (try? s.store.fetch(ListRecord.self, id: id))??.title ?? short(id)
                        print("Left out \(title): someone else owns it.")
                    }
                }
                let invited = try await s.engine.inviteToFolder(email: email, folderID: folderID, role: role)
                try await s.sync(common)
                switch invited {
                case .member(let m): print("Invited \(email) as \(role) (membership \(short(m.id)))")
                case .emailed(let address): print("Nobody uses \(address) for Wxnderlist yet: emailed them an invitation, with a link to join as \(role).")
                }
            }
        }
    }

    struct RemoveFolder: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rm", abstract: "Delete a folder. A private folder's lists stay; a shared folder's lists are deleted with it.")
        @OptionGroup var common: Common
        @Argument var folder: String
        @Flag(help: "Confirm deleting a shared folder and its lists.") var yes = false
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                switch try s.folder(folder) {
                case .privateFolder(let f):
                    try await s.engine.deletePrivateFolder(f.id)
                case .sharedFolder(let f):
                    let count = try s.store.lists().filter { $0.sharedFolderID == f.id }.count
                    guard yes else { throw CLIError("This deletes \(f.title) and its \(count) lists for everyone. Run again with --yes.") }
                    try await s.engine.deleteSharedFolder(f.id)
                }
                try await s.sync(common)
            }
        }
    }
}

// MARK: - Members

/// A list or shared folder's memberships, whichever applies.
enum MemberTarget {
    case list(ListRecord, [MembershipRecord])
    case folder(SharedFolderRecord, [FolderMembershipRecord])

    var title: String {
        switch self {
        case .list(let l, _): l.title
        case .folder(let f, _): f.title
        }
    }

    /// (membership id, user id, role, status, can invite) for each member.
    var rows: [(id: String, userID: String, role: String, status: String, canInvite: Bool)] {
        switch self {
        case .list(_, let ms): ms.map { ($0.id, $0.userID, $0.role, $0.status, $0.canInvite) }
        case .folder(_, let ms): ms.map { ($0.id, $0.userID, $0.role, $0.status, $0.canInvite) }
        }
    }
}

extension Session {
    /// Members of a shared folder, a list, or (for a list in a shared folder) its folder.
    func memberTarget(_ query: String) throws -> MemberTarget {
        if case .sharedFolder(let f)? = try? folder(query) { return .folder(f, try store.memberships(ofFolder: f.id)) }
        let l = try list(query)
        if let folderID = l.sharedFolderID, let f = try store.fetch(SharedFolderRecord.self, id: folderID) {
            return .folder(f, try store.memberships(ofFolder: f.id))
        }
        return .list(l, try store.memberships(ofList: l.id))
    }

    func userID(forEmail email: String) throws -> String {
        guard let user = try store.fetchAll(UserRecord.self).first(where: { $0.email.lowercased() == email.lowercased() }) else {
            throw CLIError("No member with email \(email)")
        }
        return user.id
    }
}

struct Members: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show who has access to a list or shared folder.")
    @OptionGroup var common: Common
    @Argument var target: String
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.memberTarget(target)
            if case .folder(let f, _) = t, (try? s.list(target)) != nil { print("Shared through the folder \(f.title):") }
            for m in t.rows {
                // An agent's email is made up: say whose agent it is instead ("Ann's agent").
                let email = s.store.agentOf(m.userID) ?? (try? s.store.fetch(UserRecord.self, id: m.userID))??.email ?? short(m.userID)
                let extras = [m.status == "pending" ? "pending" : nil, m.canInvite && m.role != "owner" ? "can invite" : nil].compactMap { $0 }
                print("\(short(m.id))  \(s.userName(m.userID))  <\(email)>  \(m.role)\(extras.isEmpty ? "" : "  (" + extras.joined(separator: ", ") + ")")")
            }
        }
    }
}

struct Role: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Change someone's role on a list or shared folder (owners and admins).")
    @OptionGroup var common: Common
    @Argument var target: String
    @Argument var email: String
    @Argument(help: "owner, admin, editor, commenter or viewer") var role: String
    @Flag(name: .customLong("can-invite"), inversion: .prefixedNo) var canInvite: Bool?
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.memberTarget(target)
            let uid = try s.userID(forEmail: email)
            guard let m = t.rows.first(where: { $0.userID == uid }) else { throw CLIError("\(email) isn't a member of \(t.title)") }
            switch t {
            case .list: try await s.engine.setRole(listMembership: m.id, role: role, canInvite: canInvite)
            case .folder: try await s.engine.setRole(folderMembership: m.id, role: role, canInvite: canInvite)
            }
            try await s.sync(common)
            let after = try s.memberTarget(target).rows.first { $0.id == m.id }
            print(after?.role == role ? "\(email) is now \(role) on \(t.title)." : "Not changed (only owners and admins can change roles, and only an owner can make or change an owner).")
        }
    }
}

struct RemoveMember: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove someone from a list or shared folder (owners).")
    @OptionGroup var common: Common
    @Argument var target: String
    @Argument var email: String
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.memberTarget(target)
            let uid = try s.userID(forEmail: email)
            guard let m = t.rows.first(where: { $0.userID == uid }) else { throw CLIError("\(email) isn't a member of \(t.title)") }
            switch t {
            case .list: try await s.engine.removeMembership(m.id)
            case .folder: try await s.engine.removeFolderMembership(m.id)
            }
            try await s.sync(common)
            print("Removed \(email) from \(t.title).")
        }
    }
}

struct Me: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show your profile, or change your name.")
    @OptionGroup var common: Common
    @Option var name: String?
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            if let name { try await s.engine.rename(to: name); try await s.sync(common) }
            guard let me = try s.store.fetch(UserRecord.self, id: s.engine.userID) else { throw CLIError("Not synced yet") }
            if common.json { return printJSON(.object(try me.json())) }
            print("\(me.name) <\(me.email)>  \(short(me.id))")
        }
    }
}

// MARK: - Debugging

struct Sync: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Send pending changes and walk the tree.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            guard !s.profile.offline else { throw CLIError("Profile \"\(s.name)\" is offline. wx offline off") }
            try await s.engine.sync()
            print("Synced. \(try s.store.allPending().count) pending.")
        }
    }
}

struct Walk: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Sync, printing what the walk does.")
    @OptionGroup var common: Common
    @Flag(name: .shortAndLong) var verbose = false
    func run() async throws {
        try await withSession(common) { s in
            if verbose { await s.engine.setLogger { print("  " + $0) } }
            try await s.engine.sync()
        }
    }
}

struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show everything the client knows about one entity (to-do, list, subtask, note, comment, chat message, file, folder, membership or user) by id prefix/suffix.")
    @OptionGroup var common: Common
    @Argument var id: String

    func run() async throws {
        var noSync = common
        noSync.noSync = true
        // A to-do's link (wx://task/…) names it by its id.
        let id = TaskLink.id(from: id) ?? id
        try await withSession(noSync) { s in
            func describe<R: SyncRecord>(_ type: R.Type) throws -> Bool {
                guard let row = try s.store.fetchAll(R.self).first(where: { matchesID($0.id, id) }) else { return false }
                var out: [String: JSONValue] = ["row": .object(try row.json())]
                if let base = try s.store.base(R.entityType, row.id) { out["base"] = .object(base) }
                if let p = try s.store.pending(R.entityType, row.id) {
                    out["pending"] = ["kind": .string(p.kind.rawValue), "generation": .number(Double(p.generation))]
                }
                out["type"] = .string(R.entityType.rawValue)
                printJSON(.object(out))
                return true
            }
            if try describe(TaskRecord.self) || describe(ListRecord.self) || describe(MembershipRecord.self) || describe(UserRecord.self)
                || describe(NoteRecord.self) || describe(CommentRecord.self) || describe(MessageRecord.self) || describe(FileRecord.self) || describe(SubtaskRecord.self) || describe(PageRecord.self)
                || describe(PrivateFolderRecord.self) || describe(SharedFolderRecord.self) || describe(FolderMembershipRecord.self)
            {
                return
            }
            throw CLIError("Nothing local matches \(id)")
        }
    }
}

struct Pending: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show changes waiting to be sent.")
    @OptionGroup var common: Common
    func run() async throws {
        var noSync = common
        noSync.noSync = true
        try await withSession(noSync) { s in
            for p in try s.store.allPending() {
                print("\(p.kind.rawValue)\t\(p.type.rawValue)\t\(short(p.id))\tgeneration \(p.generation)")
            }
        }
    }
}

struct Offline: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Simulate going offline (edits queue locally) or back online.")
    @OptionGroup var common: Common
    @Argument(help: "on or off") var state: String

    func run() async throws {
        var profile = try Profile.load(common.profile)
        switch state {
        case "on": profile.offline = true
        case "off": profile.offline = false
        default: throw CLIError("Use: wx offline on|off")
        }
        try profile.save(common.profile)
        print("Profile \"\(common.profile)\" is \(profile.offline ? "offline" : "online").")
        if !profile.offline {
            try await withSession(common) { s in
                try await s.engine.sync()
                print("Synced. \(try s.store.allPending().count) pending.")
            }
        }
    }
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
