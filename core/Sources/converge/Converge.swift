import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WxCore

/// Convergence harness.
///
/// Each run signs in fresh users, gives each several devices (in-memory
/// stores, their own sockets), shares a list between them, then performs
/// seeded random operations: edits, moves, deletes, reorders, going offline
/// and back, concurrent syncs, removing and re-inviting members. At the end
/// everyone comes online and syncs until quiet, and every device's store
/// must equal what the server says that user can see.
///
/// A failing run prints its seed; `converge --seed <seed> --runs 1` replays
/// the same operations (live-update timing can still differ; add --no-live
/// for a stricter replay).
@main
struct ConvergeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "converge", subcommands: [Converge.self, Load.self], defaultSubcommand: Converge.self)
}

struct Converge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "run", abstract: "Convergence runs: random operations, then every store must equal the server.")
    @Option var server = ProcessInfo.processInfo.environment["WX_SERVER_URL"] ?? "http://localhost:4000"
    @Option(help: "Seed for the first run. Each following run uses seed + run number.") var seed: UInt64 = UInt64(Date().timeIntervalSince1970)
    @Option var runs = 20
    @Option var users = 2
    @Option(name: .customLong("devices")) var devicesPerUser = 2
    @Option var steps = 80
    @Flag(name: .customLong("no-live"), help: "Don't apply live updates.") var noLive = false
    @Flag(name: .shortAndLong) var verbose = false
    @Option(help: "Print the sync log of one device, for example u1d1.") var trace: String?
    @Option(help: "Lose the answer to this many of 100 writes (after the server has done them).") var lose = 3
    @Flag(help: "Each person's last device never asks for the Trash, as an app from before it.") var olderApps = false
    @Flag(help: "Self-test: corrupt one device's store before verifying. Every run should then fail.") var sabotage = false

    func run() async throws {
        lineBufferStandardOutput()
        var failures: [UInt64] = []
        let started = Date()

        for run in 0..<runs {
            let runSeed = seed &+ UInt64(run)
            var harness = Harness(
                server: URL(string: server)!, seed: runSeed, users: users, devicesPerUser: devicesPerUser,
                live: !noLive, verbose: verbose)
            harness.sabotage = sabotage
            harness.losing = lose
            harness.olderApps = olderApps
            harness.trace = trace
            do {
                let problems = try await harness.run(steps: steps)
                if problems.isEmpty {
                    print("run \(run + 1)/\(runs) seed \(runSeed): converged (\(harness.opCount) ops, \(harness.chatCount) in chats, \(harness.lost) answers lost)")
                } else {
                    failures.append(runSeed)
                    print("run \(run + 1)/\(runs) seed \(runSeed): DIVERGED")
                    for p in problems.prefix(20) { print("  " + p) }
                }
            } catch {
                failures.append(runSeed)
                print("run \(run + 1)/\(runs) seed \(runSeed): ERROR \(error)")
            }
            await harness.shutdown()
        }

        let seconds = Int(Date().timeIntervalSince(started))
        if failures.isEmpty {
            print("All \(runs) runs converged in \(seconds)s.")
        } else {
            print("\(failures.count) of \(runs) runs failed. Seeds: \(failures.map(String.init).joined(separator: ", "))")
            throw ExitCode.failure
        }
    }
}

/// Deterministic random numbers (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Loses the answers to some writes after the server has done them, as a dropped
/// connection does: the device can't tell whether they got through, and tries again.
actor LossyTransport: ApiTransport {
    let inner: any ApiTransport
    var rng: SeededRandom
    var percent = 0
    private(set) var lost = 0

    init(_ inner: any ApiTransport, seed: UInt64) {
        self.inner = inner
        rng = SeededRandom(seed: seed)
    }

    /// As an app from before the Trash: never asks for it.
    private(set) var withoutTrash = false

    func lose(_ percent: Int) { self.percent = percent }
    func leaveOutTheTrash() { withoutTrash = true }

    func listChat() async throws -> Bool? { try await inner.listChat() }

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        var params = params
        if withoutTrash {
            if path.hasPrefix("/trash") { throw ApiError(status: 404, body: ["error": "no_route"]) }
            if var plain = params.objectValue { plain["trash"] = nil; params = .object(plain) }
        }
        let reply = try await inner.request(method, path, params)
        if method != "GET", Int.random(in: 0..<100, using: &rng) < percent {
            lost += 1
            throw URLError(.networkConnectionLost)
        }
        return reply
    }
}

struct Device {
    let name: String
    let userIndex: Int
    let engine: SyncEngine
    let transport: SocketTransport
    /// What the engine sends through: the same socket, losing some answers.
    let lossy: LossyTransport
    var offline = false
    var store: Store { engine.store }
}

struct Account {
    let email: String
    let session: DevAuth.Session
}

struct Harness {
    let server: URL
    let seed: UInt64
    let userCount: Int
    let devicesPerUser: Int
    let live: Bool
    let verbose: Bool

    var rng: SeededRandom
    var accounts: [Account] = []
    var devices: [Device] = []
    var sharedListID = ""
    var sharedFolderID = ""
    var opCount = 0
    /// Of those, in a list\'s chat (0 from a server without LIST_CHAT=on).
    var chatCount = 0
    var sabotage = false
    var losing = 0
    var olderApps = false
    var lost = 0
    var trace: String?
    /// One agent per user (its token): a server-side writer in their lists, as an agent
    /// does from claude.ai. Each user adds their own agent to the shared list and their private one.
    var agentTokens: [String] = []
    var agentIDs: [String] = []
    var mcpCalls = 0

    init(server: URL, seed: UInt64, users: Int, devicesPerUser: Int, live: Bool, verbose: Bool) {
        self.server = server
        self.seed = seed
        self.userCount = users
        self.devicesPerUser = devicesPerUser
        self.live = live
        self.verbose = verbose
        self.rng = SeededRandom(seed: seed)
    }

    func log(_ message: String) { if verbose { print("    " + message) } }

    // MARK: Setup

    mutating func setUp() async throws {
        let tag = "\(seed)-\(UUIDv7.generate().suffix(6))"
        for u in 0..<userCount {
            let email = "converge-\(tag)-u\(u)@example.com"
            accounts.append(Account(email: email, session: try await DevAuth.signIn(baseURL: server, email: email, name: "User \(u)")))
        }
        for account in accounts {
            let http = HTTPTransport(baseURL: server, token: account.session.token)
            let made = try await http.request("POST", "/agents", ["name": "Converge agent"])
            agentTokens.append(made["token"]?.stringValue ?? "")
            agentIDs.append(made["agent"]?["id"]?.stringValue ?? "")
        }
        for (u, account) in accounts.enumerated() {
            for d in 0..<devicesPerUser {
                let transport = SocketTransport(baseURL: server, token: account.session.token, userID: account.session.userID)
                let lossy = LossyTransport(transport, seed: seed &+ UInt64(devices.count))
                if olderApps, d == devicesPerUser - 1 { await lossy.leaveOutTheTrash() }
                let engine = try SyncEngine(store: try Store(), transport: lossy, userID: account.session.userID)
                devices.append(Device(name: "u\(u)d\(d)", userIndex: u, engine: engine, transport: transport, lossy: lossy))
            }
        }
        for device in devices {
            if device.name == trace {
                let name = device.name
                await device.engine.setLogger { print("      [\(name)] \($0)") }
            }
            if live { await device.engine.startLiveUpdates(from: device.transport) }
            try await device.engine.sync()
        }

        // User 0 shares a list with everyone; each user also has a private list.
        let owner = devices[0]
        let shared = try await owner.engine.createList(title: "Shared")
        sharedListID = shared.id
        try await owner.engine.sync()
        for u in 1..<userCount {
            try await owner.engine.invite(email: accounts[u].email, toList: shared.id)
            try await acceptOnFirstDevice(of: u)
        }
        for u in 0..<userCount {
            let device = devices[u * devicesPerUser]
            let mine = try await device.engine.createList(title: "Private \(u)")
            try await device.engine.sync()
            // Your own agent joins your lists straight away (over the socket, as the apps add it).
            for listID in [shared.id, mine.id] {
                _ = try await device.transport.request("POST", "/list_memberships", [
                    "id": .string(UUIDv7.generate()), "list_id": .string(listID), "agent_id": .string(agentIDs[u]), "role": "editor"])
            }
            try await device.engine.sync()
        }

        // User 0 also shares a folder with everyone, holding one list.
        let folder = try await owner.engine.createSharedFolder(title: "Folder")
        sharedFolderID = folder.id
        try await owner.engine.createList(title: "In folder", inSharedFolder: folder.id)
        try await owner.engine.sync()
        for u in 1..<userCount {
            try await owner.engine.inviteToFolder(email: accounts[u].email, folderID: folder.id)
            try await acceptFolderOnFirstDevice(of: u)
        }
        // Everyone's agent joins the folder too.
        for u in 0..<userCount {
            _ = try await devices[u * devicesPerUser].transport.request("POST", "/folder_memberships", [
                "id": .string(UUIDv7.generate()), "shared_folder_id": .string(folder.id), "agent_id": .string(agentIDs[u]), "role": "editor"])
        }
        for device in devices { try await device.engine.sync() }

        // Refused agent calls are fine later (a to-do moved away), so make sure here that
        // an agent can write at all: otherwise a run would pass without testing it.
        try await mcp(0, "add_task", ["list": .string(shared.id), "title": "An agent can write", "literal": true])
        try await owner.engine.sync()
        guard try owner.store.tasks(inList: shared.id).contains(where: { $0.title == "An agent can write" }) else {
            throw ConvergeError(description: "the agent's to-do never arrived")
        }
    }

    func acceptOnFirstDevice(of user: Int) async throws {
        let device = devices[user * devicesPerUser]
        try await device.engine.sync()
        if let invite = try device.store.myMemberships().first(where: { $0.listID == sharedListID && !$0.isAccepted }) {
            try await device.engine.acceptInvite(membershipID: invite.id)
            try await device.engine.sync()
            try await device.engine.sync()
        }
    }

    func acceptFolderOnFirstDevice(of user: Int) async throws {
        let device = devices[user * devicesPerUser]
        try await device.engine.sync()
        if let invite = try device.store.myFolderMemberships().first(where: { $0.sharedFolderID == sharedFolderID && !$0.isAccepted }) {
            try await device.engine.acceptFolderInvite(membershipID: invite.id)
            try await device.engine.sync()
            try await device.engine.sync()
        }
    }

    // MARK: Running

    mutating func run(steps: Int) async throws -> [String] {
        try await setUp()
        for device in devices { await device.lossy.lose(losing) }
        for _ in 0..<steps {
            try await step()
        }
        for device in devices {
            await device.lossy.lose(0)
            lost += await device.lossy.lost
        }
        try await settle()
        if sabotage {
            try devices[0].store.write { db in
                try db.execute(sql: "UPDATE lists SET title = title || ' (tampered)' WHERE id = ?", arguments: [sharedListID])
            }
        }
        return try await verify()
    }

    mutating func pick<T>(_ items: [T]) -> T? {
        items.isEmpty ? nil : items[Int.random(in: 0..<items.count, using: &rng)]
    }

    mutating func step() async throws {
        let index = Int.random(in: 0..<devices.count, using: &rng)
        let device = devices[index]
        let engine = device.engine
        let roll = Int.random(in: 0..<232, using: &rng)
        opCount += 1

        let lists = (try? device.store.lists()) ?? []
        let tasks = lists.flatMap { (try? device.store.tasks(inList: $0.id)) ?? [] }
        let word = ["milk", "bread", "eggs", "tea", "jam", "rice", "soap", "figs"][Int.random(in: 0..<8, using: &rng)]

        do {
            switch roll {
            case 0..<8:
                devices[index].offline.toggle()
                let offline = devices[index].offline
                log("\(device.name) goes \(offline ? "offline" : "online")")
                await engine.setOffline(offline)
                if offline {
                    await engine.stopLiveUpdates()
                } else {
                    if live { await engine.startLiveUpdates(from: device.transport) }
                    try await engine.sync()
                }
            case 8..<26:
                if let list = pick(lists) {
                    log("\(device.name) adds \(word) to \(list.title)")
                    try await engine.createTask(listID: list.id, title: word, starred: Bool.random(using: &rng))
                }
            case 26..<38:
                if let task = pick(tasks) {
                    log("\(device.name) renames \(task.title) -> \(word)")
                    try await engine.updateTask(task.id) { $0.title = word }
                }
            case 38..<46:
                if let task = pick(tasks) {
                    let star = Bool.random(using: &rng)
                    log("\(device.name) stars \(task.title) = \(star)")
                    try await engine.updateTask(task.id) { $0.starred = star }
                }
            case 46..<54:
                if let task = pick(tasks) {
                    log("\(device.name) completes \(task.title) = \(!task.completed)")
                    try await engine.completeTask(task.id, !task.completed)
                }
            case 54..<60:
                if let task = pick(tasks) {
                    let due = Bool.random(using: &rng) ? "2026-12-\(10 + Int.random(in: 0..<18, using: &rng))" : nil
                    log("\(device.name) sets due of \(task.title) = \(due ?? "none")")
                    try await engine.updateTask(task.id) { $0.dueDate = due }
                }
            case 60..<67:
                if let task = pick(tasks), let list = pick(lists) {
                    log("\(device.name) moves \(task.title) to \(list.title)")
                    try await engine.moveTask(task.id, toList: list.id)
                }
            case 67..<72:
                if let task = pick(tasks) {
                    let siblings = (try? device.store.tasks(inList: task.listID)) ?? []
                    if siblings.count > 1 {
                        let first = siblings[0]
                        let position = try FractionalIndex.keyBefore(first.position)
                        log("\(device.name) moves \(task.title) to the top")
                        try await engine.moveTask(task.id, toList: task.listID, position: position)
                    }
                }
            case 72..<76:
                if let task = pick(tasks) {
                    log("\(device.name) deletes \(task.title)")
                    try await engine.deleteTask(task.id)
                }
            case 76..<80:
                if let list = pick(lists.filter { !$0.isInbox }) {
                    log("\(device.name) renames list \(list.title) -> \(word.capitalized)")
                    try await engine.renameList(list.id, title: word.capitalized)
                }
            case 80..<86:
                if !device.offline {
                    log("\(device.name) syncs")
                    try await engine.sync()
                }
            case 86..<92:
                // As the apps do after an edit: send, and walk only if one is owed.
                if !device.offline {
                    log("\(device.name) sends (no walk)")
                    try await engine.sync(walk: false)
                }
            case 92..<96:
                log("all online devices sync at once")
                let online = devices.filter { !$0.offline }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for d in online { group.addTask { try await d.engine.sync() } }
                    try await group.waitForAll()
                }
            case 96..<99:
                try await churnMembership()
            case 99..<102:
                try await churnFolderMembership()
            case 102..<106:
                // Move a list into the shared folder, or back out of it.
                if !device.offline, let list = pick(lists.filter { !$0.isInbox }) {
                    let dest: String? = list.sharedFolderID == nil ? sharedFolderID : nil
                    log("\(device.name) moves list \(list.title) \(dest == nil ? "out of" : "into") the folder")
                    try await engine.moveList(list.id, toSharedFolder: dest)
                }
            case 106..<108:
                if let mine = try device.store.myMemberships().first(where: { $0.isAccepted }) {
                    let folder = try await engine.createPrivateFolder(title: word.capitalized)
                    log("\(device.name) groups a list into private folder \(folder.title)")
                    try await engine.placeList(mine.listID, inPrivateFolder: folder.id)
                }
            case 108..<111:
                if try device.store.myFolderMemberships().contains(where: { $0.sharedFolderID == sharedFolderID && $0.isAccepted }) {
                    log("\(device.name) adds list \(word.capitalized) to the folder")
                    try await engine.createList(title: word.capitalized, inSharedFolder: sharedFolderID)
                }
            case 111..<112:
                if try device.store.fetch(SharedFolderRecord.self, id: sharedFolderID) != nil {
                    log("\(device.name) renames the folder -> \(word.capitalized)")
                    try await engine.renameSharedFolder(sharedFolderID, title: word.capitalized)
                }
            case 112..<115:
                // The owner changes someone's role on the shared list or folder.
                guard userCount > 1 else { break }
                let owner = devices[0]
                let target = accounts[Int.random(in: 1..<userCount, using: &rng)].session.userID
                let role = ["editor", "commenter", "viewer"][Int.random(in: 0..<3, using: &rng)]
                if Bool.random(using: &rng) {
                    if let m = try owner.store.memberships(ofList: sharedListID).first(where: { $0.userID == target }) {
                        log("owner makes \(target.suffix(4)) \(role) on Shared")
                        try await owner.engine.setRole(listMembership: m.id, role: role)
                    }
                } else if let m = try owner.store.memberships(ofFolder: sharedFolderID).first(where: { $0.userID == target }) {
                    log("owner makes \(target.suffix(4)) \(role) on the folder")
                    try await owner.engine.setRole(folderMembership: m.id, role: role)
                }
            case 115..<117:
                log("\(device.name) renames its user -> \(word.capitalized)")
                try await engine.rename(to: word.capitalized)
            case 117..<121:
                if let task = pick(tasks) {
                    let siblings = try device.store.tasks(inList: task.listID).filter { $0.id != task.id }
                    if let other = pick(siblings) {
                        log("\(device.name) reorders \(task.title) after \(other.title)")
                        try await engine.reorderTask(task.id, .after(other.id))
                    }
                }
            case 121..<124:
                if let list = pick(lists) {
                    let sort = ListSort.values[Int.random(in: 0..<ListSort.values.count, using: &rng)]
                    log("\(device.name) sorts \(list.title) by \(sort)")
                    try await engine.setSort(listID: list.id, sort)
                    if let by = pick(Grouping.choices(smart: nil)) {
                        log("\(device.name) groups \(list.title) by \(by.rawValue)")
                        try await engine.setGrouping(.list(list.id), by)
                    }
                }
            case 124..<125:
                let key = ["new_todo_position", "badge", "smart_list.today", "sounds", "group_by.starred"][Int.random(in: 0..<5, using: &rng)]
                let value = ["new_todo_position": "top", "badge": "inbox", "smart_list.today": "show", "sounds": "false", "group_by.starred": "none"][key]!
                log("\(device.name) sets \(key) = \(value)")
                try await engine.setSetting(key, value)
            case 125..<126:
                if let task = pick(tasks) {
                    log("\(device.name) moves \(task.title) to the top of its private order")
                    try await engine.reorderTaskPrivately(task.id, .top)
                }
            case 126..<128:
                let items = try device.store.sidebar()
                if items.count > 1, let item = pick(items) {
                    let ref: SyncEngine.SidebarItemRef =
                        switch item {
                        case .list(let l, _): .list(l.id)
                        case .privateFolder(let f, _): .privateFolder(f.id)
                        case .sharedFolder(let f, _, _): .sharedFolder(f.id)
                        }
                    log("\(device.name) moves a sidebar item to the top")
                    try await engine.moveInSidebar(ref, .top)
                }
            case 128..<131:
                if let task = pick(tasks) {
                    log("\(device.name) writes on \(task.title)'s page")
                    try await engine.writeAtEndOfPage(taskID: task.id, text: "\(word) notes")
                }
            case 131..<136:
                // Concurrent writing on the same page must merge, not overwrite.
                let paged = Set(try device.store.fetchAll(PageRecord.self).map(\.taskID))
                if let task = pick(tasks.filter { paged.contains($0.id) }) {
                    log("\(device.name) writes more on \(task.title)'s page")
                    try await engine.writeAtEndOfPage(taskID: task.id, text: "\(device.name) \(word)")
                }
            case 136..<138:
                if let task = pick(tasks) {
                    log("\(device.name) comments on \(task.title)")
                    try await engine.addComment(to: task.id, text: "\(word)!")
                }
            case 138..<139:
                if let task = pick(tasks) {
                    log("\(device.name) reads \(task.title)'s comments")
                    try await engine.markRead(task: task.id)
                }
            case 139..<140, 200..<220:
                if try device.store.listChatOn(), let list = pick(lists) {
                    try await chatStep(device: device, list: list, word: word)
                }
            case 140..<142:
                if let task = pick(tasks) {
                    let type = pick(["day", "week", "month", "year"])!
                    log("\(device.name) makes \(task.title) repeat every \(type)")
                    try await engine.updateTask(task.id) { $0.recurrenceType = type; $0.recurrenceInterval = 1 }
                    // Half of them counted from the day they're completed, sometimes changed back.
                    let completed = Bool.random(using: &rng)
                    log("\(device.name) counts \(task.title) from its \(completed ? "completion" : "due date")")
                    try await engine.setRepeatFrom(task: task.id, completed: completed)
                }
            case 142..<144:
                if let task = pick(tasks) {
                    let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(Int.random(in: 3600...86400, using: &rng))))
                    log("\(device.name) sets a reminder on \(task.title)")
                    try await engine.setReminder(task: task.id, at: at)
                    if Bool.random(using: &rng), let reminder = try device.store.reminder(forTask: task.id) {
                        log("\(device.name) snoozes it")
                        try await engine.snooze(reminder: reminder.id, Snooze.allCases.randomElement(using: &rng)!)
                    }
                }
            case 148..<164:
                try await agentStep(user: device.userIndex, roll: roll, lists: lists, tasks: tasks, word: word)
            case 164..<178:
                try await subtaskStep(device: device, roll: roll, tasks: tasks, word: word)
            case 178..<190:
                try await mixedStep(device: device, roll: roll, lists: lists, tasks: tasks, word: word)
            case 190..<200:
                try await pageStep(device: device, roll: roll, tasks: tasks, word: word)
            case 220..<226:
                if let item = pick(try device.store.trash()), try device.store.canPutBack(item) {
                    log("\(device.name) puts back \(item.kind.rawValue) \(item.title)")
                    try await engine.putBack(item.id)
                }
            case 226..<228:
                if let item = pick(try device.store.trash()), try device.store.canDeleteForGood(item) {
                    log("\(device.name) deletes \(item.kind.rawValue) \(item.title) for good")
                    try await engine.deleteForGood(item.id)
                }
            case 228..<229:
                log("\(device.name) empties the Trash")
                try await engine.emptyTrash()
            case 229..<232:
                // (Never the shared one: the rest of the run is about it.)
                if let list = pick(lists.filter { !$0.isInbox && $0.id != sharedListID && $0.createdByID == engine.userID }) {
                    log("\(device.name) deletes list \(list.title)")
                    try await engine.deleteList(list.id)
                }
            case 145..<147:
                log("\(device.name) undoes a delete")
                try await engine.undoDelete()
            case 144..<145:
                if let reminder = pick(try device.store.fetchAll(ReminderRecord.self)) {
                    log("\(device.name) clears a reminder")
                    try await engine.clearReminder(task: reminder.taskID)
                }
            default:
                if let task = pick(tasks) {
                    let path = FileManager.default.temporaryDirectory.appendingPathComponent("converge-\(UUIDv7.generate()).txt").path
                    try Data("\(word)\n".utf8).write(to: URL(fileURLWithPath: path))
                    log("\(device.name) attaches a file to \(task.title)")
                    try await engine.attachFile(to: task.id, path: path, contentType: "text/plain")
                }
            }
        } catch let error as ApiError where error.status < 500 {
            // An online-only action the server refused (no permission, already moved): fine.
            log("  refused: \(error.status) \(error.code ?? "")")
        } catch is URLError where losing > 0 {
            log("  its answer was lost")
        } catch SyncEngine.EngineError.notFound {
            // The entity vanished locally between picking and editing: fine.
        } catch SyncEngine.EngineError.offline {
            // Online-only action attempted offline: fine.
        } catch SyncEngine.EngineError.invalid {
            // Not allowed (nesting a to-do that has subtasks): fine.
        }
    }

    /// Items: adding notes and links, changing kinds, links between items.
    mutating func mixedStep(device: Device, roll: Int, lists: [ListRecord], tasks: [TaskRecord], word: String) async throws {
        let engine = device.engine
        switch roll {
        case 178..<183:
            if let list = pick(lists) {
                let text = pick(["\(word) https://example.com/\(word)", "\(word) notes\nline two", "! \(word)", "\(word) tomorrow"])!
                log("\(device.name) adds item \(text.debugDescription) to \(list.title)")
                try await engine.addItem(text, toList: list.id)
            }
        case 183..<185:
            if let task = pick(tasks) {
                let kind = pick(TaskRecord.Kind.allCases)!
                log("\(device.name) turns \(task.title) into a \(kind.rawValue)")
                try await engine.setKind(task.id, kind)
            }
        case 185..<187:
            if let a = pick(tasks), let b = pick(tasks.filter { $0.listID == a.listID && $0.id != a.id }) {
                log("\(device.name) links \(a.title) and \(b.title)")
                try await engine.linkItems(a.id, b.id)
            }
        case 187..<189:
            let links = tasks.flatMap { (try? device.store.linkedItems(to: $0.id)) ?? [] }.map(\.link)
            if let link = pick(links) {
                log("\(device.name) unlinks two items")
                try await engine.unlink(link.id)
            }
        default:
            if let task = pick(tasks.filter { $0.kind != .todo }) {
                log("\(device.name) turns \(task.title) back into a to-do")
                try await engine.setKind(task.id, .todo)
            }
        }
    }

    /// Pages: written (often by two devices at once, sometimes both starting
    /// the same to-do's page), subtask blocks moved around, blocks removed,
    /// pages deleted. Concurrent edits must merge; one page per to-do.
    mutating func pageStep(device: Device, roll: Int, tasks: [TaskRecord], word: String) async throws {
        let engine = device.engine
        let pages = try device.store.fetchAll(PageRecord.self)
        switch roll {
        case 190..<194:
            // Write on some to-do's page: into a text block, or a new one somewhere (makes the page if it has none).
            if let task = pick(tasks) {
                let blocks = try device.store.page(forTask: task.id)?.blocks ?? []
                let line = "\(device.name) \(word)"
                log("\(device.name) writes on \(task.title)'s page")
                if let text = pick(blocks.filter(\.isText)), Bool.random(using: &rng) {
                    let old = text.text ?? ""
                    try await engine.editPage(taskID: task.id, [.setText(block: text.id, text: old.isEmpty ? line : old + "\n" + line)])
                } else {
                    try await engine.editPage(taskID: task.id, [.insert(after: pick(blocks)?.id, block: .text(line))])
                }
            }
        case 194..<197:
            // Place a subtask: its block goes somewhere (moved if it was there).
            if let page = pick(pages), let subtask = pick(try device.store.subtasks(forTask: page.taskID)) {
                let blocks = page.blocks
                let after = pick(blocks)?.id
                log("\(device.name) places subtask \(subtask.title) on a page")
                if let placed = blocks.first(where: { $0.kind == .subtask && $0.ref?.lowercased() == subtask.id.lowercased() }) {
                    try await engine.editPage(taskID: page.taskID, [.move(block: placed.id, after: after == placed.id ? nil : after)])
                } else {
                    try await engine.editPage(taskID: page.taskID, [.insert(after: after, block: .child(.subtask, ref: subtask.id))])
                }
            }
        case 197..<199:
            if let page = pick(pages), let block = pick(page.blocks) {
                log("\(device.name) removes a block from a page")
                try await engine.editPage(taskID: page.taskID, [.remove(block: block.id)])
            }
        default:
            if let page = pick(pages) {
                log("\(device.name) deletes a page")
                try await engine.deletePage(page.id)
            }
        }
    }

    /// Subtasks: added, ticked, renamed, reordered, deleted, and to-dos nested
    /// under the one above (Tab) or subtasks promoted back (Shift-Tab).
    mutating func subtaskStep(device: Device, roll: Int, tasks: [TaskRecord], word: String) async throws {
        let engine = device.engine
        let subtasks = tasks.flatMap { (try? device.store.subtasks(forTask: $0.id)) ?? [] }
        switch roll {
        case 164..<168:
            if let task = pick(tasks) {
                log("\(device.name) adds subtask \(word) to \(task.title)")
                try await engine.addSubtask(to: task.id, title: word)
            }
        case 168..<171:
            if let s = pick(subtasks) {
                log("\(device.name) ticks subtask \(s.title)")
                try await engine.setSubtask(s.id, completed: !s.completed)
            }
        case 171..<173:
            if let s = pick(subtasks) {
                log("\(device.name) renames subtask \(s.title) to \(word)")
                try await engine.renameSubtask(s.id, title: word)
            }
        case 173..<174:
            if let s = pick(subtasks) {
                let siblings = ((try? device.store.subtasks(forTask: s.taskID)) ?? []).filter { $0.id != s.id }
                log("\(device.name) moves subtask \(s.title)")
                try await engine.reorderSubtask(s.id, pick(siblings).map { .before($0.id) } ?? .top)
            }
        case 174..<175:
            if let s = pick(subtasks) {
                log("\(device.name) deletes subtask \(s.title)")
                try await engine.deleteSubtask(s.id)
            }
        case 175..<177:
            if let child = pick(tasks), let parent = pick(tasks.filter { $0.listID == child.listID && $0.id != child.id }) {
                log("\(device.name) nests \(child.title) under \(parent.title)")
                try await engine.nestTask(child.id, under: parent.id)
            }
        default:
            if let s = pick(subtasks) {
                log("\(device.name) promotes subtask \(s.title)")
                try await engine.promoteSubtask(s.id)
            }
        }
    }

    /// A server-side writer acting as a user over remote MCP: it reads the
    /// current row and writes with its revision (never conflicting with
    /// itself), and writes pages as Automerge documents on the server. Devices
    /// must converge with it like with any other client.
    mutating func agentStep(user u: Int, roll: Int, lists: [ListRecord], tasks: [TaskRecord], word: String) async throws {
        switch roll {
        case 148..<151:
            if let list = pick(lists) {
                log("agent u\(u) adds \(word) to \(list.title)")
                try await mcp(u, "add_task", ["list": .string(list.id), "title": .string("\(word) (agent)"), "literal": true])
            }
        case 151..<155:
            if let task = pick(tasks) {
                let change: [String: JSONValue] = [
                    ["completed": .bool(!task.completed)], ["starred": .bool(!task.starred)],
                    ["due_date": .string(Store.localDate(addingDays: Int.random(in: 0..<9, using: &rng)))], ["title": .string("\(word) by agent")],
                ][Int.random(in: 0..<4, using: &rng)]
                log("agent u\(u) updates \(task.title): \(change.keys.first!)")
                try await mcp(u, "update_task", change.merging(["task": .string(task.id)]) { a, _ in a })
            }
        case 155..<157:
            if let task = pick(tasks) {
                log("agent u\(u) comments on \(task.title)")
                try await mcp(u, "comment", ["task": .string(task.id), "text": .string("agent: \(word)")])
            }
        default:
            if let task = pick(tasks) {
                log("agent u\(u) writes on \(task.title)'s page")
                try await mcp(u, "write_page", ["task": .string(task.id), "text": .string("\(word) (agent)")])
            }
        }
    }

    /// One MCP tool call as the user's agent. A refused call (the
    /// to-do moved away, no permission) is fine, like a refused API write.
    mutating func mcp(_ u: Int, _ tool: String, _ args: [String: JSONValue]) async throws {
        mcpCalls += 1
        var request = URLRequest(url: server.appendingPathComponent("mcp"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(agentTokens[u])", forHTTPHeaderField: "Authorization")
        let body: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(mcpCalls)), "method": "tools/call", "params": ["name": .string(tool), "arguments": .object(args)]]
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ApiError(status: 500, body: .string("mcp http \((response as? HTTPURLResponse)?.statusCode ?? 0)")) }
        let reply = try JSONDecoder().decode(JSONValue.self, from: data)
        if reply["result"]?["isError"]?.boolValue == true { log("  agent refused: \(reply["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "")") }
        if reply["error"] != nil { throw ApiError(status: 500, body: reply) }
    }

    /// The owner removes someone from the shared list, or re-invites someone who left.
    mutating func churnMembership() async throws {
        let owner = devices[0]
        guard !owner.offline, userCount > 1 else { return }
        let u = Int.random(in: 1..<userCount, using: &rng)
        let target = accounts[u].session.userID
        try await owner.engine.sync()

        if let m = try owner.store.memberships(ofList: sharedListID).first(where: { $0.userID == target }) {
            log("owner removes user \(u) from Shared")
            try await owner.engine.removeMembership(m.id)
            try await owner.engine.sync()
        } else if devices[u * devicesPerUser].offline == false {
            log("owner re-invites user \(u) to Shared")
            try await owner.engine.invite(email: accounts[u].email, toList: sharedListID)
            try await acceptOnFirstDevice(of: u)
            await addAgentAgain(of: u, "/list_memberships", "list_id", sharedListID)
        }
    }

    /// The owner removes someone from the shared folder, or re-invites someone who left.
    mutating func churnFolderMembership() async throws {
        let owner = devices[0]
        guard !owner.offline, userCount > 1 else { return }
        let u = Int.random(in: 1..<userCount, using: &rng)
        let target = accounts[u].session.userID
        try await owner.engine.sync()

        if let m = try owner.store.memberships(ofFolder: sharedFolderID).first(where: { $0.userID == target }) {
            log("owner removes user \(u) from the folder")
            try await owner.engine.removeFolderMembership(m.id)
            try await owner.engine.sync()
        } else if devices[u * devicesPerUser].offline == false {
            log("owner re-invites user \(u) to the folder")
            try await owner.engine.inviteToFolder(email: accounts[u].email, folderID: sharedFolderID)
            try await acceptFolderOnFirstDevice(of: u)
            await addAgentAgain(of: u, "/folder_memberships", "shared_folder_id", sharedFolderID)
        }
    }

    /// Someone removed takes their agent with them, and adds it again once they're back (so it
    /// keeps writing there for the rest of the run). Refused or lost is fine: then it stays out.
    func addAgentAgain(of u: Int, _ path: String, _ key: String, _ id: String) async {
        do {
            _ = try await devices[u * devicesPerUser].transport.request("POST", path, [
                "id": .string(UUIDv7.generate()), key: .string(id), "agent_id": .string(agentIDs[u]), "role": "editor"])
            log("user \(u) adds their agent again")
        } catch {
            log("user \(u)'s agent isn't back: \(error)")
        }
    }

    // MARK: Settling and checking

    mutating func settle() async throws {
        // Like an app before checking its state: stop taking wet paint, then
        // sync until quiet. Earlier live updates were marked wet, so these
        // walks re-dry them.
        for device in devices { await device.engine.stopLiveUpdates() }
        for i in devices.indices where devices[i].offline {
            devices[i].offline = false
            await devices[i].engine.setOffline(false)
        }
        for _ in 0..<8 {
            for device in devices { try await device.engine.sync() }
            let pending = try devices.contains { try $0.store.hasPending() }
            if !pending { break }
        }
        // One more quiet round so everyone has walked everyone else's last writes.
        for device in devices { try await device.engine.sync() }
    }

    /// Writes, edits, deletes or reads messages in a list's chat.
    mutating func chatStep(device: Device, list: ListRecord, word: String) async throws {
        chatCount += 1
        let messages = try device.store.messages(inList: list.id)
        switch Int.random(in: 0..<8, using: &rng) {
        case 0..<4:
            log("\(device.name) writes in \(list.title)'s chat")
            try await device.engine.addMessage(toList: list.id, text: "\(word)?")
        case 4:
            if let mine = pick(messages.filter { $0.authorID == accounts[device.userIndex].session.userID }) {
                log("\(device.name) edits a message in \(list.title)")
                try await device.engine.editMessage(mine.id, text: "\(word) (edited)")
            }
        case 5:
            if let message = pick(messages) {
                log("\(device.name) deletes a message in \(list.title)")
                try await device.engine.deleteMessage(message.id)
            }
        default:
            log("\(device.name) reads \(list.title)'s chat")
            try await device.engine.markChatRead(list: list.id)
        }
    }

    /// Compares each device to the server's view of its user.
    func verify() async throws -> [String] {
        var problems: [String] = []
        for device in devices {
            if try device.store.hasPending() {
                let what = try device.store.allPending().map { "\($0.kind.rawValue) \($0.type.rawValue) \($0.id)" }.joined(separator: ", ")
                problems.append("\(device.name) still has pending changes: \(what)")
            }
            // Every note's Automerge body holds exactly its plain text (whoever wrote it: Swift, JS, the server).
            for note in try device.store.fetchAll(NoteRecord.self) where try NoteDocument(bytes: note.body).text != note.plainText {
                problems.append("\(device.name) note \(note.id): body text differs from plain_text")
            }
            // One page per to-do.
            let pagesPerTask = Dictionary(grouping: try device.store.fetchAll(PageRecord.self), by: \.taskID)
            for (taskID, pages) in pagesPerTask where pages.count > 1 {
                problems.append("\(device.name) to-do \(taskID) has \(pages.count) pages")
            }
            let account = accounts[device.userIndex]
            var truth = try await serverSnapshot(for: account)
            var local = try device.store.snapshot()
            if await device.lossy.withoutTrash {
                // It shows no Trash: everything else has to be right.
                let trashed = Set(truth.keys.filter { $0.hasPrefix("trash/") }.map { String($0.dropFirst(6)) })
                let kept: (String, JSONValue) -> Bool = { key, value in
                    !key.hasPrefix("trash/") && !(value["task_id"]?.stringValue.map(trashed.contains) ?? false)
                }
                truth = truth.filter(kept)
                local = local.filter(kept)
            }
            for key in Set(truth.keys).union(local.keys).sorted() where truth[key] != local[key] {
                problems.append("\(device.name) \(key): server \(truth[key]?.description ?? "missing") / local \(local[key]?.description ?? "missing")")
                let object = truth[key] ?? local[key]
                if let listID = object?["list_id"]?.stringValue {
                    let title = (try? device.store.fetch(ListRecord.self, id: listID))??.title ?? "not in local store"
                    let mine = try device.store.myMemberships().first { $0.listID == listID }
                    problems.append("    list \(listID == sharedListID ? "Shared" : title); local membership: \(mine.map { "\($0.status) r\($0.revision)" } ?? "none")")
                }
                if let creator = object?["created_by_id"]?.stringValue,
                    let u = accounts.firstIndex(where: { $0.session.userID == creator }) {
                    problems.append("    created by u\(u)")
                }
            }
        }
        return problems
    }

    /// What the server says a user can see, shaped like `Store.snapshot()`.
    func serverSnapshot(for account: Account) async throws -> [String: JSONValue] {
        let http = HTTPTransport(baseURL: server, token: account.session.token)
        var out: [String: JSONValue] = [:]

        func add<R: SyncRecord>(_ type: R.Type, _ objects: JSONValue?) throws {
            for object in objects?.arrayValue ?? [] {
                var json = try R.decode(object).json()
                json["revision"] = nil
                json["updated_at"] = nil  // moves with the revision (Store.snapshot leaves it out too)
                json["body"] = nil
                out["\(R.entityType.rawValue)/\(object["id"]!.stringValue!)"] = .object(json)
            }
        }

        func addTrash(_ objects: JSONValue?) {
            for object in objects?.arrayValue ?? [] {
                out["trash/\(object["id"]!.stringValue!)"] = [
                    "type": object["type"] ?? .null, "title": object["title"] ?? .null, "list_id": object["type"] == "task" ? object["list_id"] ?? .null : .null,
                    "deleted_by_id": object["deleted_by_id"] ?? .null, "inside": object["items"] ?? [],
                ]
            }
        }

        let mine = try await http.request("GET", "/list_memberships", [:])["objects"]
        try add(MembershipRecord.self, mine)
        let memberships = try (mine?.arrayValue ?? []).map { try MembershipRecord.decode($0) }
        let listIDs = memberships.map(\.listID)
        if !listIDs.isEmpty {
            try add(ListRecord.self, try await http.request("GET", "/lists", ["ids": .array(listIDs.map(JSONValue.string))])["objects"])
        }
        // Invited counts: their devices download everything before they accept, and keep it hidden
        // (docs/architecture.md). A lost answer can leave someone invited at the end of a run.
        for m in memberships {
            try add(TaskRecord.self, try await http.request("GET", "/tasks", ["list_id": .string(m.listID)])["objects"])
            try add(MembershipRecord.self, try await http.request("GET", "/list_memberships", ["list_id": .string(m.listID)])["objects"])
        }

        try add(PrivateFolderRecord.self, try await http.request("GET", "/private_folders", [:])["objects"])
        let myFolders = try await http.request("GET", "/folder_memberships", [:])["objects"]
        try add(FolderMembershipRecord.self, myFolders)
        let folderMemberships = try (myFolders?.arrayValue ?? []).map { try FolderMembershipRecord.decode($0) }
        if !folderMemberships.isEmpty {
            let ids = folderMemberships.map { JSONValue.string($0.sharedFolderID) }
            try add(SharedFolderRecord.self, try await http.request("GET", "/shared_folders", ["ids": .array(ids)])["objects"])
        }
        for fm in folderMemberships {
            let folder: JSONValue = ["shared_folder_id": .string(fm.sharedFolderID)]
            try add(FolderMembershipRecord.self, try await http.request("GET", "/folder_memberships", folder)["objects"])
            let lists = try await http.request("GET", "/lists", folder)["objects"]
            try add(ListRecord.self, lists)
            for list in lists?.arrayValue ?? [] {
                try add(TaskRecord.self, try await http.request("GET", "/tasks", ["list_id": list["id"]!])["objects"])
            }
        }

        // Notes, comments, files and subtasks of every list we can read.
        let readableLists = out.compactMap { key, value -> String? in
            key.hasPrefix("task/") ? value["list_id"]?.stringValue : nil
        } + memberships.map(\.listID)
        for listID in Set(readableLists).union(out.filter { $0.key.hasPrefix("list/") }.compactMap { $0.value["id"]?.stringValue }) {
            // With what's in the Trash, and what's in that (Trash.swift).
            let children = try await http.request("GET", "/lists/\(listID)/children", ["trash": true])["revisions"]
            let trashed = (children?["trash"]?.arrayValue ?? []).compactMap { $0["id"] }
            if !trashed.isEmpty { addTrash(try await http.request("GET", "/tasks", ["ids": .array(trashed), "trash": true])["objects"]) }
            for path in ["/notes", "/comments", "/files", "/subtasks", "/item_links", "/pages"] {
                let ids = (children?[String(path.dropFirst())]?.arrayValue ?? []).compactMap { $0["id"] }
                guard !ids.isEmpty else { continue }
                let objects = try await http.request("GET", path, ["ids": .array(ids), "trash": true])["objects"]
                switch path {
                case "/notes":
                    try add(NoteRecord.self, objects)
                    for object in objects?.arrayValue ?? [] {
                        let note = try NoteRecord.decode(object)
                        if try NoteDocument(bytes: note.body).text != note.plainText {
                            out["note-body-mismatch/\(note.id)"] = .string("server body text differs from plain_text")
                        }
                    }
                case "/comments": try add(CommentRecord.self, objects)
                case "/subtasks": try add(SubtaskRecord.self, objects)
                case "/item_links": try add(ItemLinkRecord.self, objects)
                case "/pages": try add(PageRecord.self, objects)
                default: try add(FileRecord.self, objects)
                }
            }
        }
        addTrash(try await http.request("GET", "/trash", [:])["objects"])
        // Chats: every list, with or without to-dos.
        for listID in Set(out.keys.filter { $0.hasPrefix("list/") }.map { String($0.dropFirst("list/".count)) }) {
            let children = try await http.request("GET", "/lists/\(listID)/children", [:])
            let ids = (children["revisions"]?["messages"]?.arrayValue ?? []).compactMap { $0["id"] }
            for start in stride(from: 0, to: ids.count, by: 100) {
                try add(MessageRecord.self, try await http.request("GET", "/messages", ["ids": .array(Array(ids[start..<min(start + 100, ids.count)]))])["objects"])
            }
        }

        // Profiles of everyone in any membership we can see, plus ourselves.
        var userIDs = Set([account.session.userID])
        for (key, value) in out where key.hasPrefix("list_membership/") || key.hasPrefix("folder_membership/") {
            if let id = value["user_id"]?.stringValue { userIDs.insert(id) }
        }
        let users = try await http.request("GET", "/users", ["ids": .array(userIDs.sorted().map(JSONValue.string))])["objects"]
        try add(UserRecord.self, users)
        try add(ListPreferenceRecord.self, try await http.request("GET", "/list_preferences", [:])["objects"])
        try add(SettingRecord.self, try await http.request("GET", "/settings", [:])["objects"])
        try add(ReminderRecord.self, try await http.request("GET", "/reminders", [:])["objects"])
        try add(ReadMarkerRecord.self, try await http.request("GET", "/read_markers", [:])["objects"])
        return out
    }

    func shutdown() async {
        for device in devices {
            await device.engine.stopLiveUpdates()
            await device.transport.disconnect()
        }
    }
}

struct ConvergeError: Error, CustomStringConvertible {
    var description: String
}
