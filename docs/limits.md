# Limits

How much of everything there can be. The numbers are in `fixtures/limits.json`. The server reads that file (`Wx.Limits`), and the apps keep the same numbers (`Limits.swift`; a test compares the two).

An app checks a limit **before** it saves, and says what's full, so nothing you typed is refused later. The server checks too.

| What | At most |
|---|---|
| To-dos in a list (done ones count) | 10,000. Completing a repeating to-do needs room for its next one. |
| Things from one list the Trash shows (`trash_per_list`) | 500, the newest |
| To-dos of a deleted list, or lists of a deleted folder, that unfold under it in the Trash (`trash_inside`) | 100, the first; then "and 12 more" |
| Lists a person has | 1,000 |
| Lists in a shared folder | 500 |
| Folders a person has | 200 |
| Lists open side by side in a window (Mac, web), or at hand on an iPhone | 12 |
| Members of a list or shared folder | 100 |
| Invitations waiting for one person | 200 |
| Invitations emailed to addresses with no account, from one person | 20 a day |
| Invitations emailed to one address with no account, from anyone | 3 a day |
| People one person has blocked (`blocks_per_person`) | 1,000 |
| A report's note (`report_note_length`) | 2,000 characters |
| A diagnostic report (`diagnostic_report_bytes`; docs/diagnostics.md) | 32,000 bytes (a full one is under 8,000) |
| People on a self-hosted server (Wx.People) | 10,000 |
| Emails on one account (Wx.UserEmails) | 10 |
| Devices that get pushes (Wx.Push) | one per sign-in, 20 a person (registering another drops the least recently seen) |
| On one to-do: comments | 2,000 |
| On one to-do: subtasks | 500 |
| Messages in a list's chat (`messages_per_list`) | 5,000 |
| On one to-do: notes, links, files or linked items (each) | 200 |
| … of which linked items in other lists | the same 200: a link counts toward the item it was made on, wherever the other item is (links made on other items, to this one, don't count here) |
| Agents / MCP URLs a person has | 10 / 20 |
| Assistants connected with OAuth | 100 a person. Apps that registered but have no connection and no sign-in for 90 days are deleted (after a week, if nobody ever connected them; at most 10,000 of those are kept, and the oldest go first), as are refresh tokens after 90 days |
| A to-do, list or folder name (shared or private) | 255 characters. A to-do's title that's longer ends at the last word that fits, and the rest goes at the top of its page (`Wx.Task.split_title`, `TaskRecord.split`). |
| A person's or agent's name (`name_length`) | 255 characters |
| A position key (`position_length`; fractional index, docs/architecture.md) | 2,000 bytes (Postgres can't index much past 2.7 KB; nothing ordered by hand gets near) |
| A comment; a chat message (`message_length`) | 10,000 characters |
| A note or page | 2 MB, and 2 MB of plain text |
| A file | 1 GB (its `byte_size` a whole number; its upload URL takes exactly that many bytes, for 15 minutes) |
| A file's name, and its type | 1,000 characters; 255 |
| A profile picture | 10 MB (the same kind of upload URL; a new one sends the old one's bytes to be deleted) |
| All of a person's files | 5 GB |
| A backup | 2 GB of files, and 256 MB of everything else (`account.json`); restoring: 2.1 GB uploaded, 3 GB unpacked, 1.6 GB of memory to read `account.json`. One at a time for each person, made or restored, and one being restored at a time on each machine. |
| Searches a person keeps in the sidebar | 50, each up to 500 characters |
| Settings in one write (`PUT /settings` with a list) | one for each setting there is (fixtures/settings.json) and each saved search, each key once |
| Ids one request asks for (`?ids=`) | 1,000 (the apps ask for 100 at a time); more is a 422 |
| A request to the HTTP API (JSON or a form) | 8 MB |
| To-dos changed in one write (`PUT /tasks` with `tasks`) | 1,000; all of them change, or none |
| Requests waiting on one connection | 1,000 |
| Sign-in or delete-account codes for one person | 5 an hour |
| Wrong sign-in codes for one address | 20 a day (then no code works for it until the day has passed, and its sign-in emails have only a link) |
| An email sent to mail-in (raw) | 2 MB read; the rest isn't |
| History entries for one thing (a to-do, list, comment, subtask…) | 500; older ones are deleted each night (`Wx.History.trim`). A to-do's history shows its newest 1,000 |

Counts are of what's there now: deleting something makes room. Two writes at the same moment can go one or two over.

**Uploads that never finish** are cleared away after 48 hours (`Wx.UploadSweeper`, every hour). So is a profile picture that was uploaded and never used (`Wx.Storage.Deletions`, every night).

**Link previews the server read** (for the web's link rows and details, kept in memory, `Wx.LinkPreview`): at most 10,000 addresses of 2,000 bytes or less, the oldest dropped first (down to 9,000), each keeping a title of 300 characters, a description of 1,000 and picture and icon addresses of 2,000 bytes (a longer address is dropped); a page that couldn't be read (say a 429) is read again after an hour, one that could after a week. At most 16 pages are read at once. The apps keep their own on the device (`LinkMarks`: 400 decoded pictures in memory, 4 pages read at once).

## Rate limits

These stop abuse, and are far above what anyone does by hand. These are the defaults, in `fixtures/rates.json` (server only). A server can have other ones, and `Wx.Rates` counts them. Each action has a window and a most, per person and per network (the visitor's address; for IPv6 its first half, the /64).

| What | Per person | Per network |
|---|---|---|
| Invitations (to a list or folder; adding your own agent isn't one) | 50 an hour | 200 an hour |
| Invite links: making one or changing its role (`invite_link`) | 100 an hour | 300 an hour |
| Joining by an invite link (`invite_link_join`; a wrong link counts too, so links can't be guessed) | 100 an hour | 300 an hour |
| Reports (of an invitation, a comment or a person; `report`) | 20 an hour | 60 an hour |
| Diagnostic reports (`diagnostic`) | 5 an hour | 30 an hour |
| Comments | 300 an hour | 1,000 an hour |
| Chat messages (`message`) | 300 an hour | 1,000 an hour |
| New to-dos (restoring a deleted one, and mail-in, count too) | 2,000 an hour | 5,000 an hour |
| Putting a list back the way it was (`list_restore`) | 20 an hour | 100 an hour |
| Uploads (bytes; files and profile pictures) | 5 GB a day | 20 GB a day |
| Connecting an assistant: registering it, opening its sign-in (`oauth`; everyone on Claude.ai registers from a few addresses) | – | 300 a minute |
| Allowing an assistant to connect (`oauth_allow`) | 10 an hour | – |
| An assistant's token requests (`oauth_token`; everyone on Claude.ai comes from a few addresses) | – | 3,000 a minute |
| `wx login --agent` asking to be allowed (`agent_sign_in`) | – | 100 an hour |
| `wx login --agent` waiting for the answer (`agent_sign_in_wait`; it asks every 25 seconds) | – | 4,000 an hour |
| Opening the page that allows it (`agent_sign_in_code`) | 100 an hour | – |
| Sign-in links opened on the web, in an app or with `wx login --link`: asking whose it is, and signing in (`sign_in_link`) | – | 100 an hour |
| Sign-in codes typed in, right or wrong (`sign_in_code`) | – | 200 an hour |
| Add a Device: a code for another device (`device_code`) | 5 an hour | – |
| Trying it without an account (`guest`; also 2,000 a day from everyone) | – | 5 a day |
| Sign-in emails (and "add an email" links, counted before saying whether an address is on another account) | 5 per address in 10 minutes; "add an email": 30 an hour a person | 30 an hour |

- **Changing them:** `RATE_LIMITS` in the server's environment, as JSON shaped like `fixtures/rates.json` with only what's different: `{"comment": {"person": {"max": 100}}}`. `max` is how many, `seconds` how long the window is. The server reads it when it starts, and doesn't start with a mistake in it (the log says what's wrong). Size limits and wrong sign-in codes aren't in it.
- **Where:** requests from outside: the apps' socket, the HTTP API, MCP and the web app (`Wx.Api.Router.request/4`, and `Wx.SignIn.start`). What the server writes itself (imports, restoring a backup, duplicating a list, the sample list) isn't counted.
- **Over the limit:** HTTP 429 with a plain `message` ("Too many invitations at once. Try again in 10 minutes.") and `retry_after` in seconds. Nothing is counted for a refused try. The web shows the message like any error.
- **The apps** treat a 429 like a server that's down for a moment: the change stays pending, nothing you typed is dropped, and the next sync sends it. The Mac shows the message where it says "Syncing…". The walk still brings in everyone else's changes meanwhile.
- **Counts** live in a Mnesia table in memory, keyed by `{window start, action, who}` (who is hashed: no addresses are kept). Windows are fixed (an hour starts on the hour). Every 5 minutes the windows that have ended are dropped. A restart starts every count again.
- **If Mnesia isn't ready** (the machine just started, the table isn't there), everything is allowed.
- **The network** is `CLIENT_IP_HEADER`'s address when set (Fly: `fly-client-ip`), else the connection's. The apps' socket can only see headers starting with `x-`, so on Fly socket requests count per person only (never as the proxy's address, which everyone would share).
- **More than one machine:** the machines share one set of counts. When two connect (DNSCluster, docs/operations.md), the newer one drops its own counts, joins the older one's Mnesia and takes a RAM copy of `:wx_rates` (`Wx.Rates.join/2`). If joining fails, that machine counts on its own.
- **Tests** override numbers with `config :wxnderlist, :rates, %{action => %{scope => %{seconds:, max:}}}` (config/test.exs raises the per-network ones: every test shares 127.0.0.1).

## Files stream

Nothing holds a whole file in memory, so a 1 GB file doesn't make iOS stop the app or fill a small server's memory.

- **Uploads** go from the file on disk (`URLSession.upload(fromFile:)`). Attaching a file on the iPhone copies it, never reads it.
- **Downloads** go straight to disk (`URLSession.download`, `SyncEngine.downloadFile`), into the file cache.
- **Pictures** in the apps are thumbnails ImageIO reads from the file (`Thumbnail`), never the whole picture.
- **Backups** are built on disk: each file goes from storage to a temporary folder, then into the zip, and the zip is sent from disk. Restoring writes the upload to disk, unpacks it to a temporary folder (only `account.json` and `files/<id>`), and sends each file to storage from there (`Wx.Backup`). The server needs free disk of about twice a backup while it builds one. 2 GB keeps that small, and the zip well under 4 GB.
- Imports from other apps (Todoist, TickTick…) are read whole, so they're limited to 50 MB, all the files together.
- An import from Microsoft To Do reads up to 30,000 to-dos a list, holds them in memory until the person chooses (half an hour at most), and downloads files one at a time. One import a person at a time.

## Not limited

- Requests per minute for one person, across all their connections.
