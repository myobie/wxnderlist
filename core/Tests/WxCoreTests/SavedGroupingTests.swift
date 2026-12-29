import Foundation
import GRDB
import Testing
@testable import WxCore

/// Group By as it's kept: per person, per list and smart list (`Store.chosenGrouping`, `SyncEngine.setGrouping`).
struct SavedGroupingTests {
    /// Keeps one person's list preferences and settings. `knows`: it has `group_by`; an older one drops
    /// it from a list's preference and refuses the settings.
    actor PreferenceServer: ApiTransport {
        let knows: Bool
        var root = 5
        var preferences: [String: [String: JSONValue]] = [:]
        var settings: [String: [String: JSONValue]] = [:]
        var sent: [JSONValue] = []

        init(knows: Bool = true, preference: [String: JSONValue]? = nil) {
            self.knows = knows
            if let preference { preferences[preference["id"]!.stringValue!] = preference }
        }

        func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
            switch (method, path) {
            case ("GET", "/root"):
                if params["since"]?.intValue == root { return ["unchanged": true] }
                return ["object": ["id": "r", "revision": .number(Double(root))], "personal": .string("p\(root)")]
            case ("GET", "/user"):
                return ["object": .object(try UserRecord(id: "me", revision: 1, rootID: "r", name: "Ann", email: "ann@example.com", avatarKey: nil, kind: "person", ownerID: nil).json())]
            case ("GET", "/list_preferences"): return ["objects": .array(preferences.values.map(JSONValue.object))]
            case ("GET", "/settings"): return ["objects": .array(settings.values.map(JSONValue.object))]
            case ("GET", _): return ["objects": []]
            case ("PUT", "/settings"):
                let items = params["settings"]?.arrayValue ?? []
                if !knows, items.contains(where: { $0["key"]?.stringValue?.hasPrefix("group_by.") == true }) {
                    throw ApiError(status: 422, body: ["error": "invalid", "fields": ["key": ["is not a known setting"]]])
                }
                let written = items.map { write($0, type: "setting", in: &settings) }
                return ["object": written[0], "changes": .array(written)]
            default:
                sent.append(params)
                if let id = params["id"]?.stringValue, let now = preferences[id], now["revision"] != params["revision"] {
                    throw ApiError(status: 409, body: ["current": .object(now)])
                }
                let written = write(params, type: "list_preference", in: &preferences)
                return ["object": written, "changes": [written]]
            }
        }

        private func write(_ item: JSONValue, type: String, in rows: inout [String: [String: JSONValue]]) -> JSONValue {
            let id = item["id"]!.stringValue!
            var row = rows[id] ?? ["type": .string(type), "user_id": "me"]
            for (k, v) in item.objectValue! where k != "revision" && (knows || k != "group_by") { row[k] = v }
            row["revision"] = .number(Double((rows[id]?["revision"]?.intValue ?? 0) + 1))
            rows[id] = row
            root += 1
            return .object(row)
        }
    }

    final class Told: @unchecked Sendable { var refusals: [Refusal] = [] }

    func device(_ server: PreferenceServer, _ store: Store? = nil) throws -> (Store, SyncEngine) {
        let store = try store ?? Store()
        try store.setMeta("user_id", "me")
        return (store, try SyncEngine(store: store, transport: server, userID: "me"))
    }

    @Test func aPickReachesMyOtherDeviceAndNoneIsAPick() async throws {
        let server = PreferenceServer()
        let (mac, macEngine) = try device(server)
        let (phone, phoneEngine) = try device(server)
        #expect(try mac.chosenGrouping(.list("l1")) == nil)
        #expect(try mac.chosenGrouping(.smart(.starred)) == nil)

        try await macEngine.setGrouping(.list("l1"), .tag)
        try await macEngine.setGrouping(.smart(.starred), .ungrouped)
        try await macEngine.setGrouping(.smart(.completed), .completed)
        try await macEngine.sync()
        try await phoneEngine.sync()
        for store in [mac, phone] {
            #expect(try store.chosenGrouping(.smart(.completed)) == .completed)
            #expect(try store.chosenGrouping(.list("l1")) == .tag)
            #expect(try store.chosenGrouping(.smart(.starred)) == .ungrouped)
            #expect(try Grouping.applied(store.chosenGrouping(.smart(.starred)), smart: .starred) == .ungrouped)
            // Only the views picked for.
            #expect(try store.chosenGrouping(.list("l2")) == nil)
            #expect(try store.chosenGrouping(.smart(.all)) == nil)
            #expect(try store.allPending().isEmpty)
        }
    }

    @Test func groupingAndSortingLeaveEachOtherAlone() async throws {
        let (store, engine) = try device(PreferenceServer())
        try await engine.setPreference(listID: "l1", sort: "manual", manualOrder: ["b", "a"])
        try await engine.setGrouping(.list("l1"), .date)
        var pref = try #require(try store.preference(forList: "l1"))
        #expect(pref.sort == "manual" && pref.manualOrder == ["b", "a"] && pref.groupBy == "date")
        try await engine.setSort(listID: "l1", "alpha")
        pref = try #require(try store.preference(forList: "l1"))
        #expect(pref.sort == "alpha" && pref.manualOrder == ["b", "a"] && pref.groupBy == "date")
        // Grouped first: the shared order, as with no preference.
        try await engine.setGrouping(.list("l2"), .person)
        #expect(try store.preference(forList: "l2")?.sort == "shared")
    }

    /// Sorted on one device while grouped on another: both are kept.
    @Test func sortedHereAndGroupedThereMerge() async throws {
        let server = PreferenceServer(preference: ["id": "p1", "type": "list_preference", "user_id": "me", "list_id": "l1", "sort": "shared", "manual_order": [], "group_by": .null, "revision": 1])
        let (mac, macEngine) = try device(server)
        let (phone, phoneEngine) = try device(server)
        try await macEngine.sync()
        try await phoneEngine.sync()
        try await macEngine.setGrouping(.list("l1"), .agent)
        try await phoneEngine.setSort(listID: "l1", "due")
        try await macEngine.sync()
        try await phoneEngine.sync()
        try await macEngine.sync()
        for store in [mac, phone] {
            #expect(try store.preference(forList: "l1")?.sort == "due")
            #expect(try store.chosenGrouping(.list("l1")) == .agent)
        }
    }

    @Test func whatAViewDoesntOfferIsRefusedAndAnUnknownValueIsTheDefault() async throws {
        let (store, engine) = try device(PreferenceServer())
        await #expect(throws: (any Error).self) { try await engine.setGrouping(.list("l1"), .list) }
        await #expect(throws: (any Error).self) { try await engine.setGrouping(.smart(.completed), .date) }
        #expect(try store.preference(forList: "l1") == nil)

        try store.write { db in
            try ListPreferenceRecord(id: "p1", revision: 1, userID: "me", listID: "l1", sort: "shared", manualOrder: [], groupBy: "something new").insert(db)
            try SettingRecord(id: "s1", revision: 1, userID: "me", key: "group_by.starred", value: "auto").insert(db)
        }
        #expect(try Grouping.applied(store.chosenGrouping(.list("l1")), smart: nil) == .ungrouped)
        #expect(try Grouping.applied(store.chosenGrouping(.smart(.starred)), smart: .starred) == .list)
    }

    /// The settings are the smart lists that offer grouping, with what each offers.
    @Test func theSettingsAreWhatSmartListsOffer() throws {
        let spec = try Fixtures.load("settings.json", as: JSONValue.self)["settings"]?.objectValue ?? [:]
        for kind in Store.SmartList.allCases {
            let values = spec[GroupedView.settingKey(kind)]?.arrayValue?.compactMap(\.stringValue)
            let choices = Grouping.choices(smart: kind).map(\.rawValue)
            #expect(values.map(Set.init) == (choices.isEmpty ? nil : Set(choices + ["auto"])), "\(kind)")
        }
    }

    /// A store from before v29 had this row, at the server's revision, without the grouping another device
    /// had set; nothing else changed since. `pending`: a sort made here offline waits to be sent.
    func updated(pending: Bool) throws -> Store {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("wx-\(UUID().uuidString).sqlite").path
        let db = try DatabaseQueue(path: path)
        try Store.migrator.migrate(db, upTo: "v28 agent colours")
        try db.write { db in
            try db.execute(sql: "INSERT INTO roots (id, revision) VALUES ('r', 5)")
            try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('user_id', 'me'), ('personal_fingerprint', 'p5')")
            try db.execute(sql: "INSERT INTO list_preferences (id, revision, user_id, list_id, sort, manual_order) VALUES ('p1', 3, 'me', 'l1', ?, '[]')", arguments: [pending ? "alpha" : "due"])
            if pending {
                try db.execute(sql: #"INSERT INTO bases (entity_type, entity_id, json) VALUES ('list_preference', 'p1', '{"id":"p1","revision":3,"user_id":"me","list_id":"l1","sort":"due","manual_order":[]}')"#)
                try db.execute(sql: "INSERT INTO pending (entity_type, entity_id, kind, generation, seq) VALUES ('list_preference', 'p1', 'update', 1, 1)")
            }
        }
        try db.close()
        return try Store(path: path)
    }

    static let grouped: [String: JSONValue] = ["id": "p1", "type": "list_preference", "user_id": "me", "list_id": "l1", "sort": "due", "manual_order": [], "group_by": "tag", "revision": 3]

    @Test func anUpdatedAppFetchesAGroupingItHadLeftOut() async throws {
        let (store, engine) = try device(PreferenceServer(preference: Self.grouped), updated(pending: false))
        #expect(try store.chosenGrouping(.list("l1")) == nil)
        try await engine.sync()
        #expect(try store.chosenGrouping(.list("l1")) == .tag)
        #expect(try store.preference(forList: "l1")?.sort == "due")
    }

    /// How far the list's chat was read on another device, too (v31).
    @Test func anUpdatedAppFetchesHowFarItsChatWasRead() async throws {
        var read = Self.grouped
        read["chat_read_through_id"] = "m7"
        let (store, engine) = try device(PreferenceServer(preference: read), updated(pending: true))
        try await engine.sync()
        #expect(try store.preference(forList: "l1")?.chatReadThroughID == "m7")
        #expect(try store.preference(forList: "l1")?.sort == "alpha")
    }

    @Test func aChangeWaitingWhileTheAppUpdatesDoesntClearIt() async throws {
        let server = PreferenceServer(preference: Self.grouped)
        let (store, engine) = try device(server, updated(pending: true))
        try await engine.sync()
        #expect(try store.chosenGrouping(.list("l1")) == .tag)
        #expect(try store.preference(forList: "l1")?.sort == "alpha")
        #expect(await server.preferences["p1"]?["group_by"]?.stringValue == "tag")
        #expect(await server.preferences["p1"]?["sort"]?.stringValue == "alpha")
    }

    /// A server from before this: the view goes back to its default and says why; the sort is still kept.
    @Test func anOlderServerKeepsTheSortAndSaysTheGroupingWasnt() async throws {
        let server = PreferenceServer(knows: false)
        let (store, engine) = try device(server)
        let told = Told()
        await engine.setRefusalHandler { told.refusals.append($0) }
        let words = "The server doesn't know Group By, so it wasn't saved. The server may need updating."

        try await engine.setSort(listID: "l1", "alpha")
        try await engine.setGrouping(.list("l1"), .tag)
        try await engine.sync()
        #expect(try store.chosenGrouping(.list("l1")) == nil)
        #expect(try store.preference(forList: "l1")?.sort == "alpha")
        #expect(told.refusals.map(\.message) == [words])

        try await engine.setGrouping(.smart(.today), .tag)
        try await engine.sync()
        #expect(try store.chosenGrouping(.smart(.today)) == nil)
        #expect(told.refusals.map(\.message) == [words, words])
        #expect(try store.allPending().isEmpty)
        // Nothing more to say on the next sort.
        try await engine.setSort(listID: "l1", "due")
        try await engine.sync()
        #expect(told.refusals.count == 2)
        #expect(try store.preference(forList: "l1")?.sort == "due")
    }
}
