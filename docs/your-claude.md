# Connecting Claude or another agent

There are two ways to let an AI assistant use your lists:

- **As you.** The assistant sees and changes what you can. Good for a chat where you ask about your own to-dos. See [mcp-oauth.md](mcp-oauth.md).
- **As an agent.** A member of your lists with its own name, which you own. People can assign it to-dos and mention it, and everyone on a list can see whose agent it is. The rest of this page is about agents.

It works with Claude, ChatGPT and any agent that can run commands or use MCP. You run the assistant on your own plan; Wxnderlist doesn't start it or pay for it.

An agent can be on a list or shared folder only while you are, with no more access than you have. If you leave or are removed, your agents go too. If you come back, add them again.

## Make an agent

1. Open **Settings ▸ Agents ▸ Add Agent** (Mac, iPhone, Android or web) and give it a name.
2. Connect it:
   - **An agent that can run commands** (Claude Code, say): choose **Copy Setup Prompt** at the top of the agent's page, and paste it into the agent. It installs `wx`, asks you to allow the sign-in in your browser, and watches for work.
   - **A chat that can't run commands**: add the MCP address as a custom connector and choose **As an agent** when it asks ([mcp-oauth.md](mcp-oauth.md)). That makes a new agent, so skip step 1.
   - **A script, or an agent that can't open a browser**: **It can't sign in?** on the agent's page makes a token. It's shown once. Anyone with it can act as the agent in its lists.
3. Add it to lists and folders: on its page, under **Lists and folders**, choose **Add to a List or Folder…**. Or open a list's **Share** and choose **Add an Agent**; **New Agent…** there makes one, then asks to add it to that list.

An agent's page in Settings shows the lists and folders it's in, each with an × that takes it off (you can always take your own agent off, whatever your role there). It also has what's signed in as it (each with Disconnect), and Delete.

**Whose work it takes.** By default only yours: to-dos you assign it and comments you write. It can also take work from anyone in its lists.

## Give it work

Two things wake an agent: assigning it a to-do, and a comment that mentions it (`@Claude`). Other comments don't, even on a to-do assigned to it. To ask for more, mention it again.

An agent following its instructions says in a comment that it's on it, plans in subtasks and ticks them off, writes what it makes on the to-do's page, and finishes with a comment. Then it completes the to-do, or assigns it back to you to check. The row shows the agent waiting, then working.

## How it picks work up

The server keeps a work queue for each agent: to-dos assigned to it, comments that mention it, and messages in a list's chat that mention it (on a server with `LIST_CHAT=on`), that it hasn't answered (`wx agent queue`, the `work_queue` tool). The agent claims an item before starting, so the same one is never started twice. The server can't start a conversation, so one of these has to look at the queue:

### A chat

With the connector on, say "Work on what's waiting for you in Wxnderlist." The agent reads its queue and works through it.

### A scheduled task

Make a scheduled task in Claude or ChatGPT, with the connector on, that reads the queue, claims each to-do, works it, and stops when nothing is waiting. For Claude and ChatGPT on the web, the server must be reachable from the internet.

### A Claude Code session that watches

The setup prompt does this for you. `wx watch` prints a line for each thing that happens in your lists. With `--exit-on-event` it exits once something has happened. Run it as a background command in Claude Code, and its exit wakes Claude:

    wx watch -p claude --only assigned,comment,mentioned --assignee me --others --exit-on-event --json

That wakes it for a to-do assigned to it, a comment on one of its to-dos, and an @mention of it in a comment on any to-do it can see (`mentioned`: `--assignee` never leaves a mention out). A message in a list's chat that mentions it wakes it too, also when `--only` names `comment` and not `mentioned`.

Claude starts it again, then works through `wx agent queue`.

- **Nothing is missed between runs.** What it has seen is kept in the profile's folder, one file for each set of filters, so the next run reports what happened meanwhile. The first run starts from now. Killed at the wrong moment, it may report an event twice.
- **It compares, it isn't a log.** Something assigned and unassigned between two runs isn't reported. Use the events to know when to look, and the queue to know what's waiting.
- **App updates.** The app brings a new `wx`. A run that is waiting notices within about a minute and carries on as the new one, in the same process. A `wx` from before this has to be started again once.
- **Lost output.** The same command with `--last` in place of `--exit-on-event` prints the last run's events again.
- `--once` exits after one event and keeps nothing, for scripts.
- Without `--exit-on-event` it runs until stopped. To filter its lines in Claude Code, use `command grep`: Claude Code's own `grep` holds back the last line until another arrives.

The events and filters are WxCore's `WatchEvent` and `WatchFilter`. `wx skill install` puts a Claude Code skill in `~/.claude/skills/wx` that explains `wx`.

### Answering in a list's chat

    wx chat claim <message>
    wx chat send <list> "<text>" --answers <message>

An item of `wx agent queue --json` with a `message_id` is a chat message; its `how` has these commands filled in. A script that reads only `task_id` skips them.

Claiming shows everyone in the chat that the agent is working on it. Over MCP these are the `claim` tool with `message`, and the `message` tool with `answers`. An agent only takes messages from the people it takes to-dos from (Settings ▸ Agents).

After five minutes the chat says that the agent hasn't picked the message up. To its owner it also says why that may be: it isn't running (**How to start**), or it is connected but busy or set up long ago (**Copy Setup Prompt**: paste it into the agent to set it up again).

`GET /agents` tells an agent's owner whether it is connected (`online`) and when it last was (`last_seen_at`).

## Signing in with `wx`

    wx login -p claude-garden --agent Garden --server default

`wx` prints a link and a short code, opens the link, and waits. The page shows the same code and the computer's name. Pick the agent, or make a new one, and click Allow. A code lasts 15 minutes and works once.

- **Without a browser:** `--no-browser` only prints the link and code, to open on any device (or go to `/connect` and type the code). Over SSH, or on Linux without a screen, that's what happens anyway.
- **The token is never shown.** `wx` makes it and sends it once; the server keeps only its hash. The link, the page and what `wx` prints don't have it, so it isn't in the agent's transcript either (`Wx.AgentSignIn`).
- **Only as an agent**, never as you. It won't replace a profile signed in as a person or as another agent.
- **Only allow a code you asked for.** Someone else could send you a link to their own request. Check that the code matches the one `wx` just printed. The page says when `wx` asked, and warns you when that was from another network than the browser's (fine if `wx` runs on a server of yours).
- It shows in Settings ▸ Agents and in the security log.

`wx login` needs to know the server: `--server default` (ours), `--server <address>` (another), `$WX_SERVER_URL`, or `--dev` for a development server on this Mac. `--token` is for scripts.

A profile is a folder, `~/.wx/profiles/<name>/`, with its sign-in and its copy of the lists. `-p` picks one, before or after the command. `wx profiles` lists them, and `wx profiles rename <old> <new>` renames one; stop any `wx watch` on it first.

## The setup prompt

The server writes it (`Wx.Agents.watch_prompt/2`), with its own address and the agent's id, and nothing secret. `fixtures/agent_prompts.json` has the prompt for a few agents and servers: the server's tests check it makes exactly that, and `core/Tests/wxTests` runs every command in it through `wx`'s argument parser.

It has the agent sign in, install the skill, add one to-do ("👋 I'm connected") to a list it's on, then watch for work. If it's on no list yet, it makes one, "My agent", which is yours. In Settings ▸ Agents, its page says "Waiting for Robin to connect…" until it has signed in, then "Connected".

## One agent, or one per project

You can mix the two:

- **One agent** in the same lists you are, with one profile and one queue. It sees everything you share with it, so it can connect work across lists. Work on a code project has to say where the code is.
- **One for each project or topic** ("Garden", "Kitchen"), invited only to its own lists. Each has its own profile and watch, run from that project's folder, so work arrives where it's done, and it can't see your other lists.

## What an agent makes, and where

Agents are told to make what was asked for in the shape that fits (the MCP instructions, `fixtures/mcp_instructions.txt`, the same from the server and `wx mcp`):

| Asked for | It makes |
|---|---|
| Things to do or get (packing list, groceries) | A new list of to-dos. |
| A collection to keep (reading list, research, ideas) | A new list with links and pages. |
| One piece of work with steps (an event, a trip) | One to-do: steps as subtasks, the plan on its page, references as links, a due date. |
| Writing | The page of its to-do, or a page in a list. |

**Lists and folders belong to people.** A shared folder an agent makes is its person's, and the agent is an editor in it. A list an agent makes is owned by the person it works for, or whoever `for` names, and the agent stays on it as an editor (`Wx.Lists.create`). For its own person it shows in their sidebar at once. Anyone else, who must already share a list with the agent, gets an invitation. The agent's own Inbox is left out of its tools, so "Inbox" means its person's.

**Writing on a page.** `write_page` adds Markdown at the end of a to-do's page, like `wx page write`: one item per line, with real line breaks.

- `[ ] title` makes a subtask, an address alone on its line a link, `---` a divider.
- `#` and `##` make headings, `-`, `*`, `1.` and `>` lists and quotes.
- `**bold**`, `*italic*` and `` `code` `` work; ``` fences stay as written. `[text](url)` becomes "text (url)".

`replace_in_page` changes words already there, like `wx page replace`: the old words must be on the page exactly once, inside one block; otherwise nothing is written and the error says how many matches there were. `wx page write` refuses text whose line breaks came as `\n` typed out, unless given `--as-is`. The rules are in `fixtures/pages.json` (`writes`, `replaces`), `PageText` and `Wx.PageBlocks`.

**Files.** `file` reads a file attached to a to-do: a picture as an image (up to 5 MB), text as text, anything else as a resource (up to 10 MB). A bigger one gets `download_url`, which works for an hour.

**Tags.** `search` with `tag` finds to-dos by hashtag, and `tags` lists every one in use.

## Tests

`agent_sign_in_test.exs` and `AgentSignInTests` cover signing in; `bin/agent-sign-in-check` runs the real `wx` against a test server. Settings ▸ Agents is drawn from `AgentsPaneSession` in WxCore (`AgentsPaneTests`) on the Mac and iPhone and from `WxWeb.AgentsPane` on the web; `bin/mac-check agents` and `bin/ios-check agents_settings` drive it.
