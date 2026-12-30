import ArgumentParser
import Foundation
import WxCore

/// `wx watch`: a line for each thing that happens in your lists, as it happens
/// (the server pushes over the socket; nothing polls). Made for Claude Code's
/// Monitor: every line is an event, flushed at once; `--json` makes each one a
/// JSON object. The events and filters are WxCore's `WatchEvent` / `WatchFilter`.
///
///   wx watch Collab --only new-task --by Sam --json
///   wx watch --only assigned,comment,mentioned --assignee me --others --exit-on-event --json
struct Watch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print what happens in your lists as it happens: one line per event (--json: one JSON object). Ctrl-C to stop.",
        discussion: """
            Events: \(WatchEvent.Kind.allCases.map(\.rawValue).joined(separator: ", ")).
            For Claude Code, run it with --exit-on-event in a background command: it exits, which wakes \
            Claude, when something happens. Start it again afterwards; it reports what happened meanwhile.
            If that output was lost (the run ended but nobody read what it printed), --last prints it again.
            """)
    @OptionGroup var common: Common
    @Argument(help: "Lists to watch (title or id). All your lists if none.") var lists: [String] = []
    @Option(help: "Only these events, comma-separated (new-task,assigned,comment…).") var only: String?
    @Option(help: "Only what these people did, comma-separated (name, email or \"me\").") var by: String?
    @Option(help: "Only to-dos assigned to these people, comma-separated (name, email or \"me\").") var assignee: String?
    @Flag(help: "Leave out what you did yourself.") var others = false
    @Flag(help: "Exit after the first event printed.") var once = false
    @Flag(help: "Exit once something has happened, after printing all of it. The next run with the same filters starts where this one stopped, so nothing in between is missed.") var exitOnEvent = false
    @Flag(help: "Print again what the last --exit-on-event run with the same filters printed, then exit (for when its output was lost).") var last = false
    @Flag(help: "Also print what sync does (to stderr).") var verbose = false

    func validate() throws {
        if once && exitOnEvent { throw ValidationError("Use --once or --exit-on-event, not both.") }
        if last && (once || exitOnEvent) { throw ValidationError("--last only prints what was printed before; leave out --once and --exit-on-event.") }
    }

    func run() async throws {
        lineBufferStandardOutput()  // a line at a time, even into a pipe or a Monitor
        let s = try await Session.open(common)
        if last {
            let file = MarkFile(profile: common.profile, userID: s.profile.userID, filter: try makeFilter(s))
            guard let text = try file.loadLast() else {
                FileHandle.standardError.write(Data("Nothing printed yet by --exit-on-event with these filters.\n".utf8))
                return
            }
            print(text, terminator: "")
            return
        }
        try await s.engine.sync()
        let filter = try makeFilter(s)
        if verbose { await s.engine.setLogger { FileHandle.standardError.write(Data("\($0)\n".utf8)) } }

        let file = exitOnEvent ? MarkFile(profile: common.profile, userID: s.profile.userID, filter: filter) : nil
        let start = WatchMark(try s.store.watchSnapshot())
        let seen = try file?.load()
        if seen == nil { try file?.save(start) }  // from now on, even if this run is killed
        let printer = Printer(session: s, filter: filter, json: common.json, once: once, verbose: verbose, baseline: seen ?? start, file: file)
        let observer = try s.store.observe { _Concurrency.Task { await printer.changed() } }
        let coordinator = SyncCoordinator(engine: s.engine, transport: s.transport)
        // After each sync, compare too, not only when this process writes the store: the store is
        // shared by every wx on this profile, and a change another one brought in first is never
        // seen by the observer (another process's write) nor written again by this sync.
        await coordinator.onStatus { status in
            if case .idle = status { _Concurrency.Task { await printer.changed() } }
        }
        await coordinator.start()
        await printer.changed()  // what happened since the last --exit-on-event
        // An app update while it waits: carry on as the new wx. What's been seen is kept on disk, so nothing is missed.
        let update = exitOnEvent ? ProgramFile(path: ProgramFile.current).map { program in
            _Concurrency.Task {
                var program = program
                while !_Concurrency.Task.isCancelled {
                    try? await _Concurrency.Task.sleep(for: .seconds(30))
                    if program.isReplaced(), await program.works() { await printer.become(program) }
                }
            }
        } : nil
        if let banner = Self.banner(lists: lists, email: s.profile.email, json: common.json) { FileHandle.standardError.write(Data(banner.utf8)) }
        await printer.done()
        update?.cancel()
        observer.cancel()
        await coordinator.stop()
        try await printer.check()
    }

    /// Where --exit-on-event keeps what it has seen: beside the profile's store, one for each set of filters.
    struct MarkFile {
        let url: URL

        init(profile: String, userID: String, filter: WatchFilter) {
            self.init(url: Profile.directory(profile).appendingPathComponent("watch-\(userID)-\(filter.key).json"))
        }

        init(url: URL) { self.url = url }

        /// What the last run printed, for --last: beside the mark, as it was printed.
        var lastURL: URL { url.deletingPathExtension().appendingPathExtension("last") }

        /// Nil the first time.
        func load() throws -> WatchMark? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try JSONDecoder().decode(WatchMark.self, from: Data(contentsOf: url))
        }

        func save(_ mark: WatchMark) throws { try JSONEncoder().encode(mark).write(to: url, options: .atomic) }

        /// Keeps the lines a run printed, replacing the last run's.
        func saveLast(_ lines: [String]) throws {
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: lastURL, options: .atomic)
        }

        /// Nil until a run has printed something.
        func loadLast() throws -> String? {
            guard FileManager.default.fileExists(atPath: lastURL.path) else { return nil }
            return try String(contentsOf: lastURL, encoding: .utf8)
        }
    }

    /// What it's watching, on stderr; nothing with --json, so a Monitor that
    /// merges stderr in still reads only JSON lines.
    static func banner(lists: [String], email: String, json: Bool) -> String? {
        guard !json else { return nil }
        return "Watching \(lists.isEmpty ? "all your lists" : lists.joined(separator: ", ")) as \(email). Ctrl-C to stop.\n"
    }

    func makeFilter(_ s: Session) throws -> WatchFilter {
        func split(_ value: String?) -> [String]? {
            value.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        }
        let users = try s.store.fetchAll(UserRecord.self)
        func person(_ query: String) throws -> String {
            if query.lowercased() == "me" { return s.profile.userID }
            let q = query.lowercased()
            let exact = users.filter { $0.name.lowercased() == q || $0.email.lowercased() == q || $0.id == query }
            let found = exact.isEmpty ? users.filter { $0.name.lowercased().hasPrefix(q) } : exact
            guard found.count == 1 else {
                throw CLIError(found.isEmpty ? "Nobody called \"\(query)\" in your lists" : "\"\(query)\" could be \(found.map(\.name).joined(separator: " or ")); say more")
            }
            return found[0].id
        }
        var kinds: Set<WatchEvent.Kind>?
        if let only = split(only) {
            kinds = Set(try only.map { name in
                guard let kind = WatchEvent.Kind(rawValue: name) else {
                    throw CLIError("No event \"\(name)\"; events are \(WatchEvent.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                return kind
            })
        }
        return WatchFilter(
            listIDs: lists.isEmpty ? nil : Set(try lists.map { try s.list($0).id }),
            kinds: kinds,
            byIDs: try split(by).map { Set(try $0.map(person)) },
            notByID: others ? s.profile.userID : nil,
            assigneeIDs: try split(assignee).map { Set(try $0.map(person)) })
    }

    /// Compares the store with what it held at the last change, and prints what matches.
    actor Printer {
        let session: Session
        let filter: WatchFilter
        let json: Bool
        let once: Bool
        let verbose: Bool
        var last: WatchMark
        /// With --exit-on-event: where what's been seen is kept.
        let file: MarkFile?
        var settling = false
        var failure: Error?
        var finished: CheckedContinuation<Void, Never>?
        var stopped = false

        init(session: Session, filter: WatchFilter, json: Bool, once: Bool, verbose: Bool = false, baseline: WatchMark, file: MarkFile? = nil) {
            self.session = session
            self.filter = filter
            self.json = json
            self.once = once
            self.verbose = verbose
            self.last = baseline
            self.file = file
        }

        /// What was seen couldn't be saved: the command fails, rather than repeat itself quietly.
        func check() throws { if let failure { throw failure } }

        /// Waits until --once or --exit-on-event has printed (forever otherwise).
        func done() async {
            if stopped { return }
            await withCheckedContinuation { finished = $0 }
        }

        /// Not while something is being printed: that run ends by itself.
        func become(_ program: ProgramFile) {
            guard !stopped, !settling else { return }
            log("watch: wx was updated; carrying on as the new one")
            let why = program.become()
            log("watch: couldn't start the new wx (\(String(cString: strerror(why))))")
        }

        private func settle() {
            settling = false
            changed(settled: true)
        }

        func changed(settled: Bool = false) {
            guard !stopped, !settling else { return }
            let now: WatchSnapshot
            do { now = try session.store.watchSnapshot() } catch {
                log("watch: couldn't read the store: \(error)")
                return
            }
            let all = WatchEvent.between(last, now)
            let events = all.filter(filter.matches)
            if file != nil, !settled, !events.isEmpty {
                // A to-do and its comment arrive one after the other: print them together.
                settling = true
                _Concurrency.Task {
                    try? await _Concurrency.Task.sleep(for: .seconds(1))
                    self.settle()
                }
                return
            }
            last = WatchMark(now)
            for e in all {
                log("watch: \(e.kind.rawValue) \(short(e.taskID)) by \(e.byID.map(short) ?? "-") to \(e.assigneeID.map(short) ?? "-"): \(filter.matches(e) ? "shown" : "left out")")
            }
            let lines = events.map(line)
            for text in lines {
                print(text)
                if once { return finish() }
            }
            if let file, !events.isEmpty {
                // After printing: killed in between, the next run says it twice rather than never.
                // What was printed is kept first, so --last can say it again if nobody read it.
                do {
                    try file.saveLast(lines)
                    try file.save(last)
                } catch { failure = error }
                finish()
            }
        }

        private func finish() {
            stopped = true
            finished?.resume()
            finished = nil
        }

        /// With --verbose, on stderr: what each comparison found, and a store it couldn't read.
        func log(_ text: String) {
            if verbose { FileHandle.standardError.write(Data("\(text)\n".utf8)) }
        }

        func line(_ e: WatchEvent) -> String {
            if e.kind == .invited { return invitedLine(e) }
            if e.messageID != nil { return messageLine(e) }
            let list = ((try? session.store.fetch(ListRecord.self, id: e.listID)) ?? nil)?.title ?? ""
            let by = e.byID.map(session.userName)
            let assignee = e.assigneeID.map(session.userName)
            if json {
                var object: [String: JSONValue] = [
                    "event": .string(e.kind.rawValue), "task_id": .string(e.taskID), "list_id": .string(e.listID),
                    "list": .string(list), "title": .string(e.title), "at": .string(ISO8601DateFormatter().string(from: Date())),
                ]
                if let id = e.byID { object["by_id"] = .string(id); object["by"] = .string(by ?? "") }
                if let id = e.assigneeID { object["assignee_id"] = .string(id); object["assignee"] = .string(assignee ?? "") }
                if let id = e.commentID { object["comment_id"] = .string(id) }
                if let text = e.text { object["text"] = .string(text) }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                return String(decoding: (try? encoder.encode(JSONValue.object(object))) ?? Data(), as: UTF8.self)
            }
            var text = "\(e.kind.rawValue)  \(list) · \"\(e.title)\""
            if let by { text += " · by \(by)" }
            if e.kind == .assigned, let assignee { text += " → \(assignee)" }
            if let comment = e.text { text += ": \(comment)" }
            return text + "  [\(short(e.taskID))]"
        }

        /// `message  Trip · by Ann: Who brings the tent?  [01a2…]`; --json: {"event": "message" or
        /// "mentioned", "message_id", "list_id", "list", "text", "by", "by_id", "at"}. No task_id.
        func messageLine(_ e: WatchEvent) -> String {
            let by = e.byID.map(session.userName) ?? "Someone"
            if json {
                let object: [String: JSONValue] = [
                    "event": .string(e.kind.rawValue), "message_id": .string(e.messageID ?? ""), "list_id": .string(e.listID), "list": .string(e.title),
                    "text": .string(e.text ?? ""), "by": .string(by), "by_id": .string(e.byID ?? ""), "at": .string(ISO8601DateFormatter().string(from: Date())),
                ]
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                return String(decoding: (try? encoder.encode(JSONValue.object(object))) ?? Data(), as: UTF8.self)
            }
            return "\(e.kind.rawValue)  \(e.title) · chat · by \(by): \(e.text ?? "")  [\(short(e.messageID ?? ""))]"
        }

        /// `invited  list · "Trip" · by Ann  [01a2…]` (accept with `wx accept <id>`); --json:
        /// {"event": "invited", "invitation_id", "kind": "list" or "folder", "list_id" or "folder_id", "title", "by", "by_id", "at"}.
        func invitedLine(_ e: WatchEvent) -> String {
            let kind = e.isFolder ? "folder" : "list"
            let by = e.byID.map(session.userName)
            if json {
                var object: [String: JSONValue] = [
                    "event": .string(e.kind.rawValue), "invitation_id": .string(e.invitationID ?? ""), "kind": .string(kind),
                    e.isFolder ? "folder_id" : "list_id": .string(e.listID), "title": .string(e.title),
                    "at": .string(ISO8601DateFormatter().string(from: Date())),
                ]
                if let id = e.byID { object["by_id"] = .string(id); object["by"] = .string(by ?? "") }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                return String(decoding: (try? encoder.encode(JSONValue.object(object))) ?? Data(), as: UTF8.self)
            }
            var text = "invited  \(kind) · \"\(e.title)\""
            if let by { text += " · by \(by)" }
            return text + "  [\(short(e.invitationID ?? ""))]"
        }
    }
}
