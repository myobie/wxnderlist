import ArgumentParser
import Foundation
import WxCore

/// Your Claude as a member of your lists, from Terminal (the same as
/// Settings ▸ Agents in the Mac app):
///
///   wx agent claude setup                  makes an agent named Claude and its connector URL
///   wx agent queue claude                  what's waiting for it (its work queue)
///
/// To have it pick up work, ask in a chat, give a scheduled task its prompt,
/// or keep a Claude Code session watching with `wx watch` (docs/your-claude.md).
struct ClaudeAgent: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "claude", abstract: "Your Claude: set it up as a member of your lists.",
        subcommands: [Setup.self])

    struct Setup: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "setup", abstract: "Make an agent for Claude (or use the one this profile made) and its connector URL.")
        @OptionGroup var common: Common
        @Option(help: "Profile to save the agent as.") var save = "claude"

        func run() async throws {
            let owner = try Profile.load(common.profile)
            try await withSession(common) { s in
                let existing = try? Profile.load(save)
                let agent: Agent
                if let existing, let found = try await s.engine.agents().first(where: { $0.id == existing.userID }) {
                    agent = found
                } else {
                    let (made, token, url) = try await s.engine.createAgent(assistant: .claude)
                    var profile = Profile(server: owner.server, email: made.user.email, token: token, userID: made.id)
                    profile.mcpURL = url
                    try profile.save(save)
                    agent = made
                }
                var profile = try Profile.load(save)
                if let connections = try? await s.engine.mcpConnections(), !connections.url.isEmpty {
                    profile.mcpURL = connections.url
                    try profile.save(save)
                } else if profile.mcpURL == nil {
                    profile.mcpURL = try await s.engine.newAgentURL(agent.id)
                    try profile.save(save)
                }
                print("\(agent.name) is ready (profile \"\(save)\").")
                print("")
                print("1. Add it to a list:      wx agent invite -p \(common.profile) \(save) <list>")
                let oauth = profile.mcpURL?.hasSuffix("/mcp") == true
                print("2. Add a custom connector in Claude with this URL:")
                print("     \(profile.mcpURL ?? "")")
                print(oauth ? "   Choose OAuth, then As an agent, named \(agent.name)." : "   Choose No sign-in. Keep this legacy URL secret.")
                print("3. Then assign it a to-do and ask in a chat, give a scheduled task its prompt,")
                print("   or keep a Claude Code session watching:  wx watch -p \(save) --only assigned,comment,mentioned --assignee me --others --json")
                print("   (wx skill show explains; Settings ▸ Agents ▸ Copy a prompt has one for each)")
            }
        }
    }
}

struct AgentWorkQueue: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "queue", abstract: "What's waiting for an agent (its work queue): its own, signed in as it, or one of yours.", aliases: ["inbox"])
    @OptionGroup var common: Common
    @Argument(help: "Signed in as the agent: nothing or \"me\". Otherwise one of your agents (its profile, name or id; default claude).") var agent: String?

    /// Whose queue: the agent's own ("me" on the server) when signed in as it, else one of yours by name.
    enum Target: Equatable { case me, yours(String) }

    static func target(_ ref: String?, signedInAsAgent: Bool, myID: String, profile: String) throws -> Target {
        if signedInAsAgent {
            guard ref == nil || ref == "me" || ref == myID || ref == profile else {
                throw CLIError("Signed in as an agent, this shows its own queue: wx agent queue -p \(profile). An agent has no agents of its own.")
            }
            return .me
        }
        guard ref != "me" else {
            throw CLIError("\"me\" is the agent's own queue, from its own profile. From yours, name one of your agents: wx agent queue -p \(profile) <agent>.")
        }
        return .yours(ref ?? "claude")
    }

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let me = try s.store.fetch(UserRecord.self, id: s.profile.userID)
            let id: String
            switch try Self.target(agent, signedInAsAgent: me?.isAgent ?? false, myID: s.profile.userID, profile: common.profile) {
            case .me: id = "me"
            case .yours(let ref): id = try await resolveAgent(ref, s)
            }
            let items = try await s.engine.agentWorkQueue(id)
            let chat = items.chat ?? []
            if common.json {
                // A to-do has task_id, a chat message message_id.
                let tasks = items.tasks.map { i -> JSONValue in ["task_id": .string(i.taskID), "title": .string(i.title), "trigger": .string(i.trigger), "reason": .string(i.reason)] }
                let messages = chat.map { m -> JSONValue in
                    ["message_id": .string(m.messageID), "list": .string(m.list), "list_id": .string(m.listID), "text": .string(m.text), "author": .string(m.author), "reason": .string(m.reason),
                     // For an agent whose wx skill is from before there were chats.
                     "how": .string("wx chat claim \(m.messageID), then wx chat send \(m.listID) \"<answer>\" --answers \(m.messageID)")]
                }
                print(String(decoding: try JSONEncoder.pretty.encode(JSONValue.array(tasks + messages)), as: UTF8.self))
                return
            }
            if items.tasks.isEmpty && chat.isEmpty { print("Nothing waiting.") }
            for i in items.tasks { print("\(short(i.taskID))  \(i.title)  (\(i.reason))") }
            for m in chat { print("\(short(m.messageID))  \(m.list) · chat · \(m.author): \(m.text)") }
        }
    }
}

/// An agent of yours by profile name, name or id.
func resolveAgent(_ ref: String, _ s: Session) async throws -> String { try await findAgent(s, ref).id }
