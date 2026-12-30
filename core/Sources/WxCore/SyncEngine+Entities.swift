import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB

/// Sending and storing settings, notes, comments, files, reminders and
/// read markers, and the actions on them.
extension SyncEngine {
    func sendLater(_ item: Store.Pending) async throws {
        switch item.type {
        case .setting: try await sendSettings(item)
        case .note: try await send(item, as: NoteRecord.self)
        case .comment: try await send(item, as: CommentRecord.self)
        case .message: try await send(item, as: MessageRecord.self)
        case .subtask: try await send(item, as: SubtaskRecord.self)
        case .link: try await send(item, as: LinkRecord.self)
        case .page:
            if item.kind == .create { try await sendNewPage(item) } else { try await send(item, as: PageRecord.self) }
        case .itemLink: try await send(item, as: ItemLinkRecord.self)
        case .reminder: try await send(item, as: ReminderRecord.self)
        case .readMarker: try await send(item, as: ReadMarkerRecord.self)
        case .file:
            if item.kind == .create { try await sendNewFile(item) } else { try await send(item, as: FileRecord.self) }
        default:
            try store.write { db in try Store.clearPending(db, item.type, item.id) }
        }
    }

    /// Stores a server object of one of the newer types. User-level rows are
    /// only ever ours; list children are only stored if we can read the list.
    static func storeLaterType(_ db: Database, _ object: JSONValue, keepRevision: Bool, me: String) throws {
        guard let typeName = object["type"]?.stringValue, let type = EntityType(rawValue: typeName) else { return }
        func save<R: SyncRecord>(_ type: R.Type) throws {
            var record = try R.decode(object)
            if keepRevision {
                let local = try Int.fetchOne(db, sql: "SELECT revision FROM \(R.entityType.table) WHERE id = ?", arguments: [record.id])
                if let local, local >= 0, record.revision <= local { return }
                record.revision = local ?? -1
            }
            try record.save(db)
        }
        if type.isUserLevel, object["user_id"]?.stringValue != me { return }
        if type.isListChild, keepRevision, try !canRead(db, listID: object["list_id"]?.stringValue ?? "", me: me) {
            try db.execute(sql: "DELETE FROM \(type.table) WHERE id = ?", arguments: [object["id"]?.stringValue ?? ""])
            return
        }
        switch type {
        case .setting: try save(SettingRecord.self)
        case .note: try save(NoteRecord.self)
        case .comment: try save(CommentRecord.self)
        case .message: try save(MessageRecord.self)
        case .subtask: try save(SubtaskRecord.self)
        case .link: try save(LinkRecord.self)
        case .page:
            // Only the columns that differ: the answer to my own save moves the revision, and nothing draws again for that (StoreChange).
            if !keepRevision, let old = try PageRecord.fetchOne(db, key: object["id"]?.stringValue) {
                try PageRecord.decode(object).updateChanges(db, from: old)
            } else {
                try save(PageRecord.self)
            }
            try SyncEngine.foldLocalPages(db)
        case .itemLink: try save(ItemLinkRecord.self)
        case .file: try save(FileRecord.self)
        case .reminder: try save(ReminderRecord.self)
        case .readMarker: try save(ReadMarkerRecord.self)
        default: break
        }
    }

    /// Can I read this list's to-dos, as far as the local store knows? My membership of the list
    /// (or of its shared folder), accepted or still an invitation: an invited member keeps the
    /// list up to date, hidden, so accepting shows it as it is.
    static func canRead(_ db: Database, listID: String, me: String) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                  SELECT 1 FROM lists l
                  LEFT JOIN list_memberships m ON m.list_id = l.id AND m.user_id = :me
                  LEFT JOIN folder_memberships fm ON fm.shared_folder_id = l.shared_folder_id AND fm.user_id = :me
                  WHERE l.id = :list AND ((l.shared_folder_id IS NULL AND m.id IS NOT NULL) OR fm.id IS NOT NULL))
                """, arguments: ["me": me, "list": listID]) ?? false
    }

    // MARK: Settings

    /// Sets a preference (see `Store.settingDefaults` for the keys).
    public func setSetting(_ key: String, _ value: String) throws {
        try setSettings([(key, value)])
    }

    /// All the activity has been seen (the bell's number goes).
    public func markActivityRead(now: Date = Date()) throws {
        try setSetting("activity_read_at", store.activitySeenTime(now: now))
    }

    /// Sets several preferences as one change: stored together in one transaction, and sent to
    /// the server together (`sendSettings`), so they're kept or refused together.
    public func setSettings(_ pairs: [(key: String, value: String)]) throws {
        for (key, _) in pairs where !Store.knownSetting(key) { throw EngineError.notFound(key) }
        let me = userID, limits = limits
        try store.write { db in
            for (key, value) in pairs {
                if var row = try SettingRecord.filter(Column("user_id") == me && Column("key") == key).fetchOne(db) {
                    let pending = try Store.pending(db, .setting, row.id)
                    guard row.value != value || pending != nil else { continue }
                    if pending?.kind != .create, try Store.base(db, .setting, row.id) == nil {
                        try Store.setBase(db, .setting, row.id, try row.json())
                    }
                    row.value = value
                    try row.update(db)
                    try Store.markPending(db, .setting, row.id, .update)
                } else {
                    let row = SettingRecord(id: UUIDv7.generate(), revision: 0, userID: me, key: key, value: value)
                    try Self.checkRoom(db, for: row, limits)
                    try row.insert(db)
                    try Store.markPending(db, .setting, row.id, .create)
                }
            }
        }
    }

    /// Chooses a theme (Settings, ⌘K) without changing the font on screen:
    /// see `Appearance.settingsToChoose(theme:)`. The theme and the font kept are one change.
    public func chooseTheme(_ name: String) throws {
        try setSettings(store.appearance().settingsToChoose(theme: name))
    }

    /// Sends every pending setting in one write (`PUT /settings`): the server keeps all of them or
    /// none, so choosing a theme can't leave only the font changed. A refusal puts each back as the
    /// server has it and says why. A server from before this (404) gets them one by one.
    /// `languages` always goes alone: an older server that refuses it still takes the others.
    func sendSettings(_ item: Store.Pending) async throws {
        let alone = try store.fetch(SettingRecord.self, id: item.id).map { Store.newerSetting($0.key) } ?? false
        if item.kind == .delete || settingsOneByOne || alone { return try await send(item, as: SettingRecord.self) }
        for _ in 0..<20 {
            let items = try store.allPending().filter { $0.type == .setting && $0.kind != .delete }
            var batch: [(pending: Store.Pending, row: SettingRecord, sent: Store.Sent?)] = []
            for pending in items {
                guard let row = try store.fetch(SettingRecord.self, id: pending.id) else {
                    try store.write { db in try Store.clearPending(db, .setting, pending.id) }
                    continue
                }
                if Store.newerSetting(row.key) { continue }
                batch.append((pending, row, pending.kind == .create ? try store.sending(pending, try row.json()) : nil))
            }
            guard !batch.isEmpty else { return }
            var objects: [JSONValue] = []
            for (pending, row, sent) in batch {
                var object: [String: JSONValue] = ["id": .string(row.id), "key": .string(row.key), "value": sent?.json["value"] ?? .string(row.value)]
                if pending.kind == .update {
                    let revision = try store.base(.setting, row.id)?["revision"]?.intValue ?? row.revision
                    // Unconfirmed (a live update said there's a newer copy): that one fetches and merges alone.
                    if revision < 0 { return try await send(pending, as: SettingRecord.self) }
                    object["revision"] = .number(Double(revision))
                }
                objects.append(.object(object))
            }
            log("push settings \(batch.map(\.row.key).joined(separator: ","))")
            do {
                let reply = try await transport.request("PUT", "/settings", ["settings": .array(objects)])
                for (pending, _, sent) in batch {
                    if let sent { try applyCreateReply(SettingRecord.self, reply, for: pending, sent: sent) } else { try applyWriteReply(reply, for: pending) }
                }
                return
            } catch let error as ApiError where error.status == 404 {
                log("settings one by one: the server answered \(error)")
                settingsOneByOne = true
                for (pending, _, _) in batch { try await send(pending, as: SettingRecord.self) }
                return
            } catch let error as ApiError where error.status == 409 {
                log("conflict settings: merging")
                let current = error.body["current"] ?? .null
                guard let id = current["id"]?.stringValue else { return }
                try mergeConflict(SettingRecord.self, id: id, theirs: current)
            } catch let error as ApiError where error.isRefusal {
                log("refused settings: \(error)")
                refusalHandler?(Refusal(type: .setting, settings: Dictionary(batch.map { ($0.row.key, $0.row.value) }, uniquingKeysWith: { a, _ in a }),
                                        reason: Refusal.reason(error), status: error.status))
                for (pending, row, sent) in batch {
                    if let sent {
                        try store.write { db in
                            guard try Self.settle(db, pending, sent: sent) else { return }
                            _ = try SettingRecord.deleteOne(db, key: row.id)
                            try Store.clearPending(db, .setting, row.id)
                        }
                    } else {
                        try revert(SettingRecord.self, id: row.id, unlessNewerThan: pending)
                    }
                }
                return
            }
        }
    }

    /// A server from before lists kept Group By takes the write and leaves the grouping out of its
    /// answer, so the list goes back to its default: say why, as for a refused setting.
    func sayIfGroupingWasDropped<R: SyncRecord>(_ row: R, _ reply: JSONValue) {
        guard let by = (row as? ListPreferenceRecord)?.groupBy, let object = reply["object"]?.objectValue, object["group_by"] == nil else { return }
        refusalHandler?(Refusal(type: .listPreference, settings: ["group_by": by], reason: "is not known", status: 200))
    }

    /// Tells the app the server refused this change (before it's put back).
    func refused<R: SyncRecord>(_ row: R, _ error: ApiError) {
        let settings = (row as? SettingRecord).map { [$0.key: $0.value] } ?? [:]
        // Nobody chose it: nothing to tell.
        if settings["languages"] != nil { languagesRefused = true; return }
        let message = row as? MessageRecord, isNew = message?.revision == 0
        refusalHandler?(Refusal(type: R.entityType, settings: settings, reason: Refusal.reason(error), status: error.status,
                                unsent: isNew ? message : nil, unsaved: isNew ? nil : message))
    }

    /// Writes the synced `time_zone` setting when it isn't `zone` (the
    /// device's, by default), so the server reckons "today" (MCP's due_today
    /// and overdue, repeating to-dos) where this person is. Only a change is
    /// written: no revision churn. Call it after a sync has finished, so a
    /// setting another device already wrote is in the store (not created twice).
    /// Returns whether it wrote.
    @discardableResult
    public func adoptTimeZone(_ zone: String = TimeZone.current.identifier) throws -> Bool {
        guard !zone.isEmpty, TimeZone(identifier: zone) != nil else { return false }
        let stored = try store.read { db in
            try SettingRecord.filter(Column("user_id") == userID && Column("key") == "time_zone").fetchOne(db)
        }
        guard stored?.value != zone else { return false }
        try setSetting("time_zone", zone)
        return true
    }

    /// Adds the device's languages to the synced `languages` setting, so dates are read in them
    /// everywhere (mail-in, MCP, the web). Those other devices added stay: a phone in German and a
    /// Mac in English don't take turns. Only a change is written. An older server that doesn't
    /// know the setting is asked once. Call it when `adoptTimeZone` is. Returns whether it wrote.
    @discardableResult
    public func adoptLanguages(_ languages: [String] = Locale.preferredLanguages) throws -> Bool {
        guard !languagesRefused else { return false }
        let stored = Store.languageCodes(try store.setting("languages"))
        let all = Set(stored).union(DateWords.known(languages)).sorted()
        guard all.count > stored.count else { return false }
        try setSetting("languages", all.joined(separator: ","))
        return true
    }

    /// Inserts a locally created entity and marks it for sending.
    func insertNew<R: SyncRecord>(_ record: R) throws {
        try store.write { db in
            try Self.checkRoom(db, for: record, limits)
            try record.insert(db)
            try Store.markPending(db, R.entityType, record.id, .create)
        }
    }

    func task(_ id: String) throws -> TaskRecord {
        guard let task = try store.fetch(TaskRecord.self, id: id) else { throw EngineError.notFound(id) }
        return task
    }

    // MARK: Notes

    public func deleteNote(_ noteID: String) throws {
        try deleteEntity(NoteRecord.self, noteID)
    }

    // MARK: Comments and read markers

    @discardableResult
    public func addComment(to taskID: String, text: String) throws -> CommentRecord {
        let task = try task(taskID)
        let comment = CommentRecord(
            id: UUIDv7.generate(), revision: 0, taskID: task.id, listID: task.listID, authorID: userID, text: text, editedAt: nil)
        try insertNew(comment)
        return comment
    }

    public func editComment(_ id: String, text: String) throws {
        try edit(CommentRecord.self, id) { $0.text = text }
    }

    public func deleteComment(_ id: String) throws {
        try deleteEntity(CommentRecord.self, id)
    }

    /// Opening a to-do: everything about it so far is seen (its comments, and
    /// the activity about it: added, completed, commented). The marker
    /// reads through now (a new UUIDv7 sorts after every comment so far).
    /// Writes only when something is newer than the marker.
    public func markRead(task taskID: String) throws {
        guard let latest = try store.latestActivity(onTask: taskID) else { return }
        let through = UUIDv7.generate()
        if let marker = try store.read({ db in
            try ReadMarkerRecord.filter(Column("user_id") == userID && Column("task_id") == taskID).fetchOne(db)
        }) {
            guard (UUIDv7.date(of: marker.readThroughID) ?? .distantPast) < latest else { return }
            try edit(ReadMarkerRecord.self, marker.id) { $0.readThroughID = through }
        } else {
            try insertNew(ReadMarkerRecord(id: UUIDv7.generate(), revision: 0, userID: userID, taskID: taskID, readThroughID: through))
        }
    }

    // MARK: Reminders

    /// Sets (or moves) my reminder for a to-do. `at` is ISO 8601 (UTC).
    /// A fixed reminder: this instant (ISO 8601). `zone` is where it was chosen, so a repeat
    /// can advance it at the same wall-clock time.
    public func setReminder(task taskID: String, at: String, zone: TimeZone? = .current) throws {
        _ = try task(taskID)
        let zoneID = zone?.identifier
        if let existing = try store.reminder(forTask: taskID) {
            try edit(ReminderRecord.self, existing.id) {
                $0.remindAt = at
                $0.mode = "fixed"
                $0.dayOffset = nil
                $0.localTime = nil
                $0.timeZone = zoneID
                $0.snoozedUntil = nil
            }
        } else {
            try insertNew(ReminderRecord(id: UUIDv7.generate(), revision: 0, userID: userID, taskID: taskID, remindAt: at, timeZone: zoneID))
        }
    }

    /// A reminder relative to the due date: `dayOffset` days from it (0 the day, -1 the day
    /// before) at `time` ("HH:MM") in `zone`. Needs a due date; it follows the date when
    /// anyone moves it.
    /// An edit keeps the zone the reminder was set in; `zone` is for a new one.
    public func setRelativeReminder(task taskID: String, dayOffset: Int, time: String, zone newZone: TimeZone = .current) throws {
        let task = try task(taskID)
        guard let due = task.dueDate else { throw EngineError.invalid("a reminder relative to the due date needs a due date") }
        let existing = try store.reminder(forTask: taskID)
        let zone = existing?.timeZone.flatMap(TimeZone.init(identifier:)) ?? newZone
        let at = ReminderRule.iso(ReminderRule.resolve(due: due, dayOffset: dayOffset, time: time, zone: zone))
        if let existing {
            try edit(ReminderRecord.self, existing.id) {
                $0.remindAt = at
                $0.mode = "relative"
                $0.dayOffset = dayOffset
                $0.localTime = time
                $0.timeZone = zone.identifier
                $0.snoozedUntil = nil
            }
        } else {
            try insertNew(ReminderRecord(id: UUIDv7.generate(), revision: 0, userID: userID, taskID: taskID, remindAt: at,
                                         mode: "relative", dayOffset: dayOffset, localTime: time, timeZone: zone.identifier))
        }
    }

    public func clearReminder(task taskID: String) throws {
        guard let existing = try store.reminder(forTask: taskID) else { return }
        try deleteEntity(ReminderRecord.self, existing.id)
    }

    /// The When editor's due date: nil takes it off, and a repeat with it (nothing repeats without a date).
    public func setDueDate(task taskID: String, _ day: String?) throws {
        try updateTask(taskID) {
            $0.dueDate = day
            if day == nil { $0.recurrenceType = nil; $0.recurrenceInterval = nil; $0.recurrenceDays = nil; $0.recurrenceFrom = nil }
        }
    }

    /// The When editor's repeat ("week", 2; nil for Never), and a weekly repeat's weekdays (ISO, Monday
    /// 1; nil or empty: the due date's day). A to-do without a date becomes due `today` (nothing
    /// repeats without a date).
    public func setRepeat(task taskID: String, _ type: String?, _ interval: Int?, days: [Int]? = nil, today: String = Store.localDate()) throws {
        let days = type == "week" ? days.map { Array(Set($0.filter { (1...7).contains($0) })).sorted() } : nil
        let undated = try self.task(taskID).dueDate == nil
        let due: String? = type != nil && undated ? today : nil
        try updateTask(taskID) {
            $0.recurrenceType = type
            $0.recurrenceInterval = interval
            $0.recurrenceDays = days?.isEmpty == false ? days : nil
            if type == nil { $0.recurrenceFrom = nil }
            if let due { $0.dueDate = due }
        }
    }

    /// What its repeat counts from: its due date, or the day it's completed. Nothing for a to-do that doesn't repeat.
    public func setRepeatFrom(task taskID: String, completed: Bool) throws {
        guard try self.task(taskID).recurrenceType != nil else { return }
        try updateTask(taskID) { $0.recurrenceFrom = completed ? TaskRecord.fromCompletion : nil }
    }

    /// Clear all: the shared due date and repeat, and my reminder (nobody else's).
    public func clearSchedule(task taskID: String) throws {
        try updateTask(taskID) { $0.dueDate = nil; $0.recurrenceType = nil; $0.recurrenceInterval = nil; $0.recurrenceDays = nil; $0.recurrenceFrom = nil }
        try clearReminder(task: taskID)
    }

    // MARK: Files

    /// Attaches a local file to a to-do. The bytes upload during the next push.
    @discardableResult
    /// The bytes are copied first, into a folder beside the store (`uploads`), so the upload
    /// doesn't depend on the file staying where it was: moved or deleted before the next
    /// sync, it used to stop every sync after it. The copy goes once the file is sent.
    public func attachFile(to taskID: String, path: String, contentType: String, id: String = UUIDv7.generate()) throws -> FileRecord {
        let task = try task(taskID)
        let source = URL(fileURLWithPath: path)
        let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        let file = FileRecord(
            id: id, revision: 0, taskID: task.id, listID: task.listID, uploaderID: userID,
            name: source.lastPathComponent, contentType: contentType, byteSize: size, state: "pending")
        try store.read { db in try Self.checkRoom(db, for: file, limits) }
        let copy = store.uploads.appendingPathComponent(id).appendingPathComponent(source.lastPathComponent)
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        // On APFS a copy shares the bytes until one of them changes: quick, and no more room.
        try FileManager.default.copyItem(at: source, to: copy)
        do {
            try store.write { db in
                try Self.checkRoom(db, for: file, limits)
                try file.insert(db)
                try db.execute(sql: "INSERT OR REPLACE INTO file_uploads (file_id, local_path) VALUES (?, ?)", arguments: [file.id, copy.path])
                try Store.markPending(db, .file, file.id, .create)
            }
        } catch {
            store.forgetUpload(id)
            throw error
        }
        return file
    }

    public func deleteFile(_ id: String) throws {
        try deleteEntity(FileRecord.self, id)
        // Deleted before it was sent: its copy isn't needed any more.
        let unsent = try store.write { db in
            guard try Store.pending(db, .file, id) == nil else { return false }
            try db.execute(sql: "DELETE FROM file_uploads WHERE file_id = ?", arguments: [id])
            return true
        }
        if unsent { store.forgetUpload(id) }
    }

    /// A short-lived URL to download a file's bytes.
    public func downloadURL(file id: String) async throws -> URL {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            let reply = try await transport.request("GET", "/files/\(id)/download", [:])
            guard let text = reply["url"]?.stringValue, let url = URL(string: text) else { throw EngineError.notFound(id) }
            return url
        }
    }

    /// Uploads a file on disk to a signed URL (streamed, never read whole).
    func upload(file: URL, to url: URL, contentType: String) async throws {
        if let uploader { return try await uploader(file, url, contentType) }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ApiError(status: (response as? HTTPURLResponse)?.statusCode ?? 500, body: "upload failed")
        }
    }

    /// Creates the file on the server, uploads its bytes to the signed URL, then
    /// marks it ready. Stays pending until all three succeed; a retried create
    /// returns the same file and a fresh upload URL.
    func sendNewFile(_ item: Store.Pending) async throws {
        guard let file = try store.fetch(FileRecord.self, id: item.id),
            let path = try store.read({ db in
                try String.fetchOne(db, sql: "SELECT local_path FROM file_uploads WHERE file_id = ?", arguments: [item.id])
            })
        else {
            try store.write { db in try Store.clearPending(db, .file, item.id) }
            return
        }

        // Its copy is gone (someone deleted it from the app's folder): it can never be sent,
        // so it goes, as a refused one does, instead of stopping every sync after it.
        guard FileManager.default.fileExists(atPath: path) else {
            log("file \(item.id): its bytes are gone from this device")
            try store.write { db in
                _ = try FileRecord.deleteOne(db, key: item.id)
                try db.execute(sql: "DELETE FROM file_uploads WHERE file_id = ?", arguments: [item.id])
                try Store.clearPending(db, .file, item.id)
            }
            refusalHandler?(Refusal(type: .file, reason: "“\(file.name)” is no longer on this device, so it wasn't added.", status: 0))
            return
        }

        let sent = try store.sending(item, try file.json())
        let created: JSONValue
        do {
            created = try await transport.request("POST", "/files", .object(sent.json))
        } catch let error as ApiError where error.isRefusal {
            try store.write { db in
                guard try Self.settle(db, item, sent: sent) else { return }
                _ = try FileRecord.deleteOne(db, key: item.id)
                try db.execute(sql: "DELETE FROM file_uploads WHERE file_id = ?", arguments: [item.id])
                try Store.clearPending(db, .file, item.id)
            }
            store.forgetUpload(item.id)
            return
        }

        // An earlier try did everything and only its answer got lost: the bytes are there.
        if created["object"]?["state"]?.stringValue == "ready" {
            try finishFile(created, for: item, sent: sent)
            return
        }

        guard let uploadText = created["upload_url"]?.stringValue, let uploadURL = URL(string: uploadText),
            let revision = created["object"]?["revision"]
        else { return }

        // The bytes go after the push, outside the network lock: a big file mustn't hold up
        // every other change (sendUploads). It stays pending until it's marked ready.
        uploads[item.id] = Upload(item: item, sent: sent, path: path, url: uploadURL, revision: revision)
    }

    /// A file created on the server, waiting for its bytes.
    struct Upload {
        let item: Store.Pending
        let sent: Store.Sent
        let path: String
        let url: URL
        let revision: JSONValue
    }

    /// Sends the bytes of the files the push created, each outside the network lock, then
    /// marks each ready under it. One that fails stays pending: the next push asks the server
    /// for a new address and it's tried again; the rest go on.
    func sendUploads() async throws {
        let waiting = uploads
        uploads = [:]
        for (id, up) in waiting.sorted(by: { $0.key < $1.key }) where !uploading.contains(id) {
            guard let file = try store.fetch(FileRecord.self, id: id) else { continue }
            uploading.insert(id)
            defer { uploading.remove(id) }
            do {
                try await upload(file: URL(fileURLWithPath: up.path), to: up.url, contentType: file.contentType)
            } catch {
                log("file \(id): its bytes weren't sent (\(error)); tried again next sync")
                continue
            }
            try await withNetworkLock { try await markReady(up) }
        }
    }

    private func markReady(_ up: Upload) async throws {
        // Deleted while its bytes went: the delete is sent as any other.
        guard let file = try store.fetch(FileRecord.self, id: up.item.id) else { return }
        let item = up.item
        var ready = try file.json()
        ready["revision"] = up.revision
        ready["state"] = "ready"
        let reply: JSONValue
        do {
            reply = try await transport.request("PUT", "/files/\(file.id)", .object(ready))
        } catch let error as ApiError where error.isRefusal {
            // The to-do went away (deleted, or moved where we can't see it)
            // between creating the file and marking it uploaded: let it go,
            // like a refused create. The walk shows whatever still exists.
            try store.write { db in
                _ = try FileRecord.deleteOne(db, key: item.id)
                try db.execute(sql: "DELETE FROM file_uploads WHERE file_id = ?", arguments: [item.id])
                try Store.clearPending(db, .file, item.id)
            }
            store.forgetUpload(item.id)
            return
        }
        try finishFile(reply, for: item, sent: up.sent)
    }

    private func finishFile(_ reply: JSONValue, for item: Store.Pending, sent: Store.Sent) throws {
        try applyCreateReply(FileRecord.self, reply, for: item, sent: sent)
        try store.write { db in try db.execute(sql: "DELETE FROM file_uploads WHERE file_id = ?", arguments: [item.id]) }
        store.forgetUpload(item.id)
    }

    // MARK: Deleting

    /// Deletes any entity locally and queues the delete (or forgets an unsent create).
    func deleteEntity<R: SyncRecord>(_ type: R.Type, _ id: String) throws {
        try store.write { db in
            guard let row = try R.fetchOne(db, key: id) else { throw EngineError.notFound(id) }
            let neverSent = try Store.neverSent(db, R.entityType, id)
            if try Store.base(db, R.entityType, id) == nil { try Store.setBase(db, R.entityType, id, try row.json()) }
            _ = try R.deleteOne(db, key: id)
            if neverSent { try Store.clearPending(db, R.entityType, id) } else { try Store.markPending(db, R.entityType, id, .delete) }
        }
    }
}

extension Store {
    public func notes(forTask taskID: String) throws -> [NoteRecord] {
        try read { db in try NoteRecord.filter(Column("task_id") == taskID).order(Column("id")).fetchAll(db) }
    }

    public func comments(forTask taskID: String) throws -> [CommentRecord] {
        try read { db in try CommentRecord.filter(Column("task_id") == taskID).order(Column("id")).fetchAll(db) }
    }

    public func files(forTask taskID: String) throws -> [FileRecord] {
        try read { db in try FileRecord.filter(Column("task_id") == taskID).order(Column("id")).fetchAll(db) }
    }

    /// A file item's own file: its first file by id (the one its row's tile shows). It shows
    /// above the item's page, so the page doesn't draw it again (`PageChildren.hiding`).
    /// Not a file item, or no file yet: nil.
    public func ownFile(of task: TaskRecord) throws -> FileRecord? {
        guard task.kind == .file else { return nil }
        return try files(forTask: task.id).first
    }

    public func reminder(forTask taskID: String) throws -> ReminderRecord? {
        guard let me = try currentUserID() else { return nil }
        return try read { db in try ReminderRecord.filter(Column("task_id") == taskID && Column("user_id") == me).fetchOne(db) }
    }

    /// Comments newer than my read marker for this to-do, and than the last time I saw the
    /// activity (it shows comments too).
    public func unreadCount(forTask taskID: String) throws -> Int {
        guard let me = try currentUserID() else { return 0 }
        let marker = try read { db in try ReadMarkerRecord.filter(Column("task_id") == taskID && Column("user_id") == me).fetchOne(db) }
        let new = try comments(forTask: taskID).filter { $0.authorID != me && $0.id > (marker?.readThroughID ?? "") }
        // Asked for every row: the setting only when there's something to compare it with.
        guard !new.isEmpty else { return 0 }
        let seen = try activityReadAt()
        return new.filter { UUIDv7.date(of: $0.id).map { $0 > seen } ?? true }.count
    }
}
