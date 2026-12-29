import ArgumentParser
import Foundation
import WxCore

/// Moving an account between servers: `wx backup export` downloads everything
/// (files included) as a .wxbackup file; `wx backup import` restores one into
/// the profile's account, on whichever server that profile signs in to. Both
/// stream through disk: a backup can be gigabytes (WxCore's `Backup`, which the
/// apps use too).
struct BackupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Download your whole account as a backup, or restore one (to move to another server, or your own).",
        subcommands: [ExportBackup.self, ImportBackup.self])

    struct ExportBackup: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "export", abstract: "Download a backup of everything you can see, files included.")
        @OptionGroup var common: Common
        @Argument(help: "Where to write it (a .wxbackup file).") var file: String
        func run() async throws {
            let profile = try Profile.load(common.profile)
            let server = try BackupCommand.server(profile)
            let saved = try await BackupCommand.attempt { try await Backup.download(server: server, token: profile.token, to: URL(fileURLWithPath: file)) }
            print("Saved a backup of \(profile.email) (\(ByteCountFormatter.string(fromByteCount: Int64(saved.bytes), countStyle: .file))) to \(file)")
            if let warning = saved.warning { FileHandle.standardError.write(Data((warning + " Their names are in the backup's account.json.\n").utf8)) }
        }
    }

    struct ImportBackup: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: "Restore a backup into this profile's account. Lists shared with you become yours; importing twice makes two copies.")
        @OptionGroup var common: Common
        @Argument(help: "A .wxbackup file from `wx backup export` or Settings ▸ Download a backup.") var file: String
        func run() async throws {
            let profile = try Profile.load(common.profile)
            let server = try BackupCommand.server(profile)
            let r = try await BackupCommand.attempt { try await Backup.restore(server: server, token: profile.token, from: URL(fileURLWithPath: file)) }
            if common.json {
                var counts: [String: JSONValue] = [
                    "lists": .number(Double(r.lists)), "tasks": .number(Double(r.tasks)), "subtasks": .number(Double(r.subtasks)),
                    "notes": .number(Double(r.notes)), "comments": .number(Double(r.comments)), "messages": .number(Double(r.messages)), "files": .number(Double(r.files)),
                ]
                if let note = r.note { counts["note"] = .string(note) }
                return printJSON(.object(["restored": .object(counts)]))
            }
            print("Restored into \(profile.email): \(r.lists) lists, \(r.tasks) to-dos, \(r.subtasks) subtasks, \(r.notes) notes, \(r.comments) comments, \(r.files) files.")
            if let note = r.note { print(note) }
            print("Run `wx sync` to fetch it into this profile.")
        }
    }

    static func server(_ profile: Profile) throws -> URL {
        guard let url = URL(string: profile.server) else { throw CLIError("Bad server address \(profile.server)") }
        return url
    }

    /// The server's own words when it says no.
    static func attempt<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as ApiError {
            throw CLIError(error.message ?? error.code ?? "The server said \(error.status)")
        }
    }
}
