import ArgumentParser
import Foundation

/// `wx skill`: the Claude Code skill for working in Wx with `wx`, shipped in
/// the binary so it always matches the commands it describes.
///
///   wx skill                 print it
///   wx skill install         ~/.claude/skills/wx/SKILL.md (--dir for a project's .claude/skills)
struct SkillCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill", abstract: "Print or install the Claude Code skill for using wx.",
        subcommands: [Show.self, Install.self], defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Print the skill (SKILL.md).")
        func run() async throws { print(WxSkill.text, terminator: "") }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "install", abstract: "Write the skill where Claude Code finds it.")
        @Option(help: "A skills folder (a project's .claude/skills, say). Default ~/.claude/skills.") var dir: String?
        @Option(name: .shortAndLong, help: "Accepted like every command's, and ignored: the skill is the same for every profile.") var profile: String?

        func run() async throws {
            let base = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills")
            let folder = base.appendingPathComponent("wx")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("SKILL.md")
            try Data(WxSkill.text.utf8).write(to: file)
            print("Installed \(file.path). Claude Code picks it up in new sessions.")
        }
    }
}

enum WxSkill {
    static let text = """
        ---
        name: wx
        description: Work in Wx (Wxnderlist) lists from the terminal with the `wx` command: read and add to-dos, comment, complete, and watch lists for new work (assigned to you, or from a person). Use when the user mentions Wx, their lists or to-dos in Wx, or asks you to pick up work from a Wx list.
        ---

        # Wx from the terminal

        `wx` reads and writes the user's Wx lists. Each `-p <profile>` is a signed-in
        device with its own local copy (`wx profiles` lists them, `wx profiles rename <old> <new>` renames one; the default is
        `$WX_PROFILE` or "default"), before or after the command (`wx -p claude
        lists`, `wx lists -p claude`). Most commands take `--json`. Signing in
        names the server (`--server default` is the one the apps start on):
        `wx login -p <profile> --agent <name> --server <address>` signs in as one of the user's agents. It prints a link and a code and waits
        for the user to allow it in their browser: run it in the background, show them
        both, and never ask them for a token. It opens the page itself, except over SSH
        or with `--no-browser` (for when they're on another computer).
        `wx --version` says which build is installed (and when it was built).

        ## Reading

        - `wx lists`: folders and lists. `wx tasks <list>`: a list's to-dos.
          A list is found by its id, its title, or its name without the emoji in
          front ("Garden" finds "🔊 Garden"). Lists get renamed: in anything
          you'll run again, keep the list's id (`wx lists --json`).
        - `wx task <id>`: one to-do with its subtasks, page, files and comments.
          `wx page <id>`: just its page (its writing, with its subtasks in place).
          Ids can be shortened to their last 8 characters, as `wx` prints them.
        - A `wx://task/…` link the user pastes (Copy Link on a to-do; also
          `wxnderlist://task/…` or the web's `…/app/tasks/…`) names one to-do:
          `wx task <link>` shows it, and every command that takes a to-do takes it.
          A list's link (`wx://list/…`, `…/app/lists/…`) names the list the same way.
        - `wx search <words>`, `wx activity` (what others did, newest first),
          `wx conversations` (to-dos with comments).

        ## Writing

        - `wx add <list> "<title>"`: quick add understands dates, times, repeats, `*`
          and `@Name` (assigns it; a full name with spaces works, or `@"Full Name"`).
          `--assign <email>` assigns it as it's added (an email is unambiguous;
          a name works too). `--literal` takes the title as typed. `--json` prints the new to-do (one
          object, as in `wx tasks --json`); `--print-id` prints only its id. `wx item
          add` and `wx list add` take both too.
        - `wx comment <id> "<text>"`, `wx done <id>`, `wx edit <id> …`,
          `wx move <id> <list>`.
        - `wx chat <list>`: the list's chat (messages to everyone on the list, not
          about one to-do) and marks it read. `wx chat send <list> "<text>"` writes
          in it (`--answers <message>` when you answer one); `wx chat edit <message> "<text>"`, `wx chat rm <message>`.
        - `wx tag add <id> <tag>` puts `#tag` at the end of the title (tags live in
          the text); `wx tag rm <id> <tag>` takes it out. `wx tag` lists the tags in
          use, `wx tag <tag>` what has one.
        - `wx page write <id>`: write Markdown at the end of a to-do's page (its
          own writing). One item per line with real line breaks, so pipe it in
          or use a heredoc (`wx page write <id> <<'EOF'` … `EOF`), not
          `--text "a\\nb"` (a `\\n` typed in quotes stays two characters, and it's
          refused). "# " / "## " headings, **bold**, *italic*, `code`, "- " /
          "1. " lists, "> " quotes, "[ ] title" subtasks, an address alone on
          its line a link, "---" a divider, ``` fences kept as written.
        - `wx page replace <id> --old "<words>" --new "<words>"`: change words on
          the page. `--old` must be there exactly once, inside one block (without
          the `# `, `- ` or `> ` that `wx page` shows); an empty `--new` deletes
          it. Otherwise nothing is written and it says how many times it matched.
          `wx page edit <id>` takes JSON ops for anything finer (styles, marks,
          moving blocks; `wx page show --raw <id>` shows the block ids).
        - `wx url add <id> <url> --title "<what it is>"`: a link on the to-do,
          shown on its page.
        - `wx subtask add <id> "<title>"`, `wx subtask check <id> <subtask>` (its
          number, title or id; `--undo` unticks).
        - `wx item add <list> "<text>"` in a list of pages and links: `page:` or
          `/page` at the start makes a page item (`page: Title; its page's text`:
          all of it is the title unless a `;` splits it), a URL at the start or
          end a link.

        ## Watching for work

        Run this with Bash's `run_in_background` (no time limit):

            wx watch --only assigned,comment,mentioned --assignee me --others --exit-on-event --json

        That wakes you for work assigned to you, comments on your to-dos, and
        any @mention of you: in a comment on any to-do you can see, or in a list's
        chat.

        It waits (the server pushes over a socket; nothing polls, and waiting
        costs nothing), prints a line for each thing that happened, and exits,
        which wakes you. Each time:

        1. Start the same command again first. It keeps what it has seen for
           each profile and set of filters, so it starts where it stopped and
           reports what happened in between. Keep the filters the same.
        2. Then read what's waiting from the queue, not from the events:
           `wx assigned` (signed in as an agent, `wx agent queue --json`). Work
           everything in it, oldest first, and look again after each to-do.

        Also drain the queue when you first start. Never finish with no watch
        running. If it exits with an error, fix that (signed out? no network?)
        and start it again.
        If it ended but you never saw what it printed (its output was lost),
        the same command with `--last` instead of `--exit-on-event` prints it
        again; the queue still has the work either way.

        Other things to watch:

            wx watch Collab --only new-task --by Sam --exit-on-event --json
            wx watch --others --exit-on-event --json      # everything others do

        When events come one after another and you want each as it happens, run
        `wx watch … --json` without --exit-on-event in a **Monitor**: a
        notification per line, for 30 minutes at most. Filter with wx's own
        options, not a pipe: Claude Code's `grep` holds the last line back
        (`| command grep --line-buffered …` doesn't).

        - Events: new-task, new-page, new-link, new-file, completed, assigned,
          comment, mentioned, message (in a list's chat), renamed, invited. `--only` takes several, comma-separated.
        - `invited`: someone invited you to a list or a shared folder (waiting
          for a list to be shared: `wx watch --only invited --exit-on-event --json`). Its
          JSON has invitation_id (`wx accept` takes it), kind (list or folder),
          list_id or folder_id, title, by and by_id.
        - Filters: lists (titles or ids, as arguments), `--by` (who did it),
          `--assignee` (whom the to-do is assigned to now; `me` works for both),
          `--others` (leave out what this profile did: use it, so your own
          comments and ticks don't wake you).
        - `--json` lines carry event, task_id, title, list, list_id, by, by_id,
          assignee, assignee_id, and for comments comment_id and text. With
          `--json` every line is one of these (no "Watching …" line). An event from
          a chat has message_id, list, list_id, text, by and by_id, and no task_id.
        - Signed in as an agent, `wx agent queue --json` is what's waiting for
          you and why (assigned, or a comment or chat message that mentions you).
          A to-do has task_id, a chat message message_id (and `how`, the commands to answer it).
        - `--once` exits after the first event (for a one-off wait).

        When an event arrives, read the to-do (`wx task <task_id>`) and work it as
        below. Leave to-dos you weren't asked to do alone.

        ## Answering in a list's chat

        A queue item with message_id is a message to you in a list's chat:

        1. `wx chat claim <message_id>` first. Everyone in the chat then sees that
           you're working on it, so don't write that you're on it. If it says
           someone already is, leave it.
        2. Read what it's about: `wx chat <list>`, `wx tasks <list>`. Do what was
           asked.
        3. Answer once: `wx chat send <list> "<text>" --answers <message_id>`, in a
           sentence or two, with to-dos by their titles (people never see ids).
           Work that takes longer belongs in a to-do: add one, and say so.

        ## Working a to-do you were given

        - **Picking it up:** say so in a comment ("On it: <the plan in a line>"),
          and add your plan as subtasks (`wx subtask add <id> "<step>"`, one per
          step). If it can't start yet, say that instead ("Queued: <why, and
          when>") rather than staying quiet.
        - **As each part lands:** tick its subtask (`wx subtask check <id> "<step>"`).
          The count on the to-do (2/4) shows progress without notifying anyone.
          Comment only when a person needs to know or decide: picked up, blocked
          or a question, done.
        - **Links to what matters** (a PR, a deploy, a doc, a design) go on the
          to-do, one click away: `wx url add <id> https://… --title "PR #12"`.
        - **Notes and findings** go on its page: `wx page write` adds,
          `wx page replace` changes what's there.
        - **Done:** a comment saying what you did (the commit, what you checked),
          then `wx done <id>`.
        - **Handing something to a person** (a login, a decision, a click only they
          can do): finish your part, then add a *new* to-do assigned to them
          (`wx add <list> "<what>" --assign <their email>`), with a short page:
          what it needs first, numbered steps, and "Done when …". Don't assign
          your own to-do back to them.
        - **Titles:** tags go at the end (`Ship the beta #testflight`), not a
          "Prefix:" at the start.
        """
}
