import ArgumentParser
import Foundation
import Testing
@testable import wx
@testable import WxCore

/// The Claude Code Watching prompt (fixtures/agent_prompts.json, written by
/// the server's `Wx.Agents.watch_prompt/2`, which checks it makes exactly
/// that) is pasted into a session that runs its commands as written. Each
/// one goes through `wx`'s own argument parser here, so a prompt and the
/// command line can't drift apart again.
@Suite struct PromptCommandsTests {
    struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let server: String
            let id: String
            let profile: String
            let watch_prompt: String
        }
        let watch: [Case]
    }

    static let fixture: Fixture = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/agent_prompts.json")
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()

    /// Every `wx …` in backticks, split into words as a shell does; `<id>` stands for a to-do's id, `<list>` for a list.
    static func commands(_ prompt: String) -> [[String]] {
        prompt.split(separator: "`", omittingEmptySubsequences: false).enumerated()
            .filter { $0.offset % 2 == 1 && $0.element.hasPrefix("wx ") }
            .map { $0.element.replacingOccurrences(of: "<id>", with: "0193abcd").replacingOccurrences(of: "<list>", with: "Trip") }
            .map { command in
                command.split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                    .flatMap { $0.offset % 2 == 1 ? [String($0.element)] : $0.element.split(separator: " ").map(String.init) }
            }
    }

    /// Parses as `wx` does: a leading -p comes off first (GlobalProfile).
    static func parse(_ words: [String]) throws -> ParsableCommand {
        let (_, rest) = GlobalProfile.split(Array(words.dropFirst()))
        return try WX.parseAsRoot(rest)
    }

    @Test func everyCommandInThePromptParses() throws {
        for c in Self.fixture.watch {
            let commands = Self.commands(c.watch_prompt)
            #expect(commands.count == 8, "\(c.name): \(commands)")
            for words in commands {
                #expect(throws: Never.self, "\(words.joined(separator: " "))") { _ = try Self.parse(words) }
            }
        }
    }

    @Test func itSignsInOnTheGivenServerAndEveryCommandUsesThatProfile() throws {
        for c in Self.fixture.watch {
            let commands = Self.commands(c.watch_prompt)
            let login = try #require(try Self.parse(commands[0]) as? Login)
            #expect(login.server == c.server && login.agent == c.id && login.token == nil && login.email == nil && login.common.profile == c.profile && !login.dev)

            let skill = try Self.parse(commands[1])
            #expect(skill is SkillCommand.Install)

            // The to-do that shows it works, on a list it's on, or on one it makes.
            let lists = try #require(try Self.parse(commands[2]) as? Lists)
            #expect(lists.common.profile == c.profile)
            let add = try #require(try Self.parse(commands[3]) as? Add)
            #expect(add.common.profile == c.profile && add.list == "Trip" && add.title == "👋 I'm connected")
            let make = try #require(try Self.parse(commands[4]) as? ListCommand.AddList)
            #expect(make.common.profile == c.profile && make.title == "My agent")

            let watch = try #require(try Self.parse(commands[5]) as? Watch)
            #expect(watch.common.profile == c.profile && watch.common.json && watch.others && watch.only == "assigned,comment,mentioned" && watch.assignee == "me")

            let queue = try #require(try Self.parse(commands[6]) as? AgentWorkQueue)
            #expect(queue.common.profile == c.profile && queue.agent == nil && queue.common.json)

            let done = try #require(try Self.parse(commands[7]) as? Complete)
            #expect(done.common.profile == c.profile)
        }
    }

    @Test func aProfileBeforeTheCommandWorksLikeOneAfter() {
        #expect(GlobalProfile.split(["-p", "claude", "lists"]) == ("claude", ["lists"]))
        #expect(GlobalProfile.split(["--profile", "claude", "watch", "--json"]) == ("claude", ["watch", "--json"]))
        #expect(GlobalProfile.split(["--profile=claude", "lists"]) == ("claude", ["lists"]))
        // After the command it's the command's own option, untouched.
        #expect(GlobalProfile.split(["lists", "-p", "claude"]) == (nil, ["lists", "-p", "claude"]))
        #expect(GlobalProfile.split([]) == (nil, []))
    }

    /// Between a command's words too: `wx page -p X write <id>` once failed with "Unexpected
    /// argument" (the option went to `page`, whose default subcommand took `write`).
    @Test func aProfileBetweenTheCommandsWordsWorks() throws {
        #expect(GlobalProfile.split(["page", "-p", "yarrow", "write", "abcd1234", "hello"]) == ("yarrow", ["page", "write", "abcd1234", "hello"]))
        #expect(GlobalProfile.split(["subtask", "--profile=yarrow", "rm", "abcd1234", "22d5c580"]) == ("yarrow", ["subtask", "rm", "abcd1234", "22d5c580"]))
        // A one-word command's own -p, and a title that's just "-p", stay where they are.
        #expect(GlobalProfile.split(["add", "Inbox", "-p"]) == (nil, ["add", "Inbox", "-p"]))
        let (_, rest) = GlobalProfile.split(["page", "-p", "yarrow", "write", "abcd1234", "hello"])
        let write = try #require(try WX.parseAsRoot(rest) as? PageCommand.WritePage)
        #expect(write.task == "abcd1234" && write.words == ["hello"])
    }

    @Test func skillInstallTakesAProfileAndIgnoresIt() throws {
        let install = try #require(try WX.parseAsRoot(["skill", "install", "-p", "agent"]) as? SkillCommand.Install)
        #expect(install.profile == "agent" && install.dir == nil)
    }

    @Test func theQueueIsTheAgentsOwnFromItsProfileAndANamedOneFromYours() throws {
        #expect(try AgentWorkQueue.target(nil, signedInAsAgent: true, myID: "a1", profile: "claude") == .me)
        #expect(try AgentWorkQueue.target("me", signedInAsAgent: true, myID: "a1", profile: "claude") == .me)
        #expect(try AgentWorkQueue.target("claude", signedInAsAgent: true, myID: "a1", profile: "claude") == .me)
        #expect(throws: CLIError.self) { try AgentWorkQueue.target("Helper", signedInAsAgent: true, myID: "a1", profile: "claude") }
        #expect(try AgentWorkQueue.target("Garden Claude", signedInAsAgent: false, myID: "p1", profile: "me") == .yours("Garden Claude"))
        #expect(try AgentWorkQueue.target(nil, signedInAsAgent: false, myID: "p1", profile: "me") == .yours("claude"))
        #expect(throws: CLIError.self) { try AgentWorkQueue.target("me", signedInAsAgent: false, myID: "p1", profile: "default") }
    }

    @Test func withJSONTheWatchPrintsNothingButEvents() {
        #expect(Watch.banner(lists: [], email: "a@example.com", json: true) == nil)
        #expect(Watch.banner(lists: ["Collab"], email: "a@example.com", json: false) == "Watching Collab as a@example.com. Ctrl-C to stop.\n")
    }

    @Test func aMissingProfileListsTheOnesThereByName() {
        let message = Profile.missing("default", existing: ["claude-garden", "me"])
        #expect(message.contains("\"claude-garden\", \"me\"") && message.contains("WX_PROFILE") && message.contains("-p <name>"))
        #expect(Profile.missing("default", existing: []).contains("none signed in yet"))
    }

    @Test func loginWithoutAServerParsesButDoesntAssumeOne() throws {
        let login = try #require(try WX.parseAsRoot(["login", "--token", "T"]) as? Login)
        #expect(login.server == nil && !login.dev)
    }

    @Test func oneWayToSignInAtATime() throws {
        let login = try #require(try WX.parseAsRoot(["login", "-p", "claude", "--agent", "Claude for Wx", "--no-browser", "--dev"]) as? Login)
        #expect(login.agent == "Claude for Wx" && login.noBrowser)
        #expect(throws: (any Error).self) { try WX.parseAsRoot(["login", "--agent", "Claude", "--token", "T"]) }
        #expect(throws: (any Error).self) { try WX.parseAsRoot(["login", "--email", "ann@example.com", "--no-browser"]) }
    }

    @Test func lastPrintsAgainWhatTheLastRunPrinted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-last-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = Watch.MarkFile(url: dir.appendingPathComponent("watch-u-k.json"))
        #expect(try file.loadLast() == nil)
        try file.saveLast(["{\"event\":\"assigned\"}", "{\"event\":\"comment\"}"])
        #expect(try file.loadLast() == "{\"event\":\"assigned\"}\n{\"event\":\"comment\"}\n")
        try file.saveLast(["{\"event\":\"comment\"}"])
        #expect(try file.loadLast() == "{\"event\":\"comment\"}\n")
        #expect(file.lastURL.lastPathComponent == "watch-u-k.last")
    }

    @Test func lastParsesAloneButNotWithExitOnEvent() throws {
        #expect(try Self.parse("wx watch -p wxnderlist --only assigned,comment --assignee me --others --last --json".split(separator: " ").map(String.init)) is Watch)
        #expect(throws: (any Error).self) { try Self.parse("wx watch --last --exit-on-event".split(separator: " ").map(String.init)) }
    }

    @Test func meAssignsWhoeverIsSignedInIfTheyreOnTheList() throws {
        let ann = UserRecord(id: "a", revision: 1, rootID: nil, name: "Ann", email: "ann@example.com", avatarKey: nil, kind: "person", ownerID: nil)
        let bot = UserRecord(id: "c", revision: 1, rootID: nil, name: "Claude for Wx", email: "c@agents.wxnderlist.invalid", avatarKey: nil, kind: "agent", ownerID: "a")
        #expect(try Session.pickAssignee("me", me: "c", members: [ann, bot]) == "c")
        #expect(try Session.pickAssignee("@Me", me: "a", members: [ann, bot]) == "a")
        #expect(try Session.pickAssignee("claude for wx", me: "a", members: [ann, bot]) == "c")
        #expect(try Session.pickAssignee("ann@example.com", me: "c", members: [ann, bot]) == "a")
        #expect(throws: (any Error).self) { try Session.pickAssignee("me", me: "z", members: [ann, bot]) }
    }
}
