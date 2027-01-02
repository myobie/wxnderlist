# The Phoenix app

The server in `server/` is one Phoenix application (OTP app `:wxnderlist`, modules `Wx` and `WxWeb`). It stores entities, checks permissions, bumps revisions, and fans out changes. It never merges user data: clients do that ([architecture.md](../architecture.md)).

The other server docs:

- [conventions.md](conventions.md): how the code is written, with examples.
- [data.md](data.md): every table, how they relate, which rows carry revisions and what bumps what.
- [sync.md](sync.md): the walk, a write, live updates and convergence, as sequence diagrams.
- [../ui-state.md](../ui-state.md): how every UI (Mac, iPhone, web) draws from state, and the tests that check it.

## Run and test

| What | Command |
|---|---|
| Run on :4000 | `make server` (`cd server && mix phx.server`) |
| All Elixir tests | `make test-server` (`cd server && mix test`; the `test` alias creates and migrates the test database first, `server/mix.exs`) |
| One file | `cd server && mix test test/wx/sync/tree_test.exs` |
| Before committing | `cd server && mix precommit` (warnings as errors, unused deps, test) |
| Fresh database | `make reset-db` (drop, create, migrate, `priv/repo/seeds.exs`) |
| Convergence harness | `make converge ARGS="--runs 100"` (Swift, against a running dev server) |
| Web "live equals fresh" oracle | `cd server && mix test test/wx_web/state_oracle_test.exs` |

The test environment (`server/config/test.exs`) turns on `dev_auth` (sign-in without email), uses `Wx.Storage.Memory` instead of S3, runs Oban in `testing: :manual`, sends mail to `Swoosh.Adapters.Test`, and turns off link-preview fetching. Postgres is required: tests use the SQL sandbox, except `test/wx/sync/concurrency_test.exs`, which runs real concurrent transactions outside it and truncates afterwards.

Production configuration is all in `server/config/runtime.exs` (see [self-hosting.md](../self-hosting.md) for the environment variables). Migrations run from a release with `Wx.Release.migrate` (`server/lib/wx/release.ex`).

## The supervision tree

`Wx.Application` (`server/lib/wx/application.ex`) starts, in order:

1. `Wx.Errors`, `Wx.Alerts`, telemetry, `Wx.Repo` and `Wx.Status`: the database, and what `GET /_status` and `GET /_alerts` report.
2. `DNSCluster` and `Wx.PubSub`: the other machines, and messages between them.
3. `Wx.RootRevisions`: every root's latest revision in memory, so `GET /root` can answer "unchanged" without the database.
4. `Wx.LinkPreview`, `Wx.AppleKeys`, `Wx.Guests`, `Wx.Rates`: caches and counts in memory.
5. `Wx.Presence`, and `Wx.RequestSupervisor`, a `Task.Supervisor` that runs channel requests.
6. `Wx.Online`, a process group (`:pg`): who has a socket open.
7. Oban (queues `default`, `reminders` and `emails`, `server/config/config.exs`), `Wx.ClusterWatch`, `Wx.Metrics`, and `WxWeb.Endpoint`.

## How requests get in

Every write, whichever door it comes through, ends in `Wx.Api.Router.call/4`. That one function is the API: the socket, the HTTP controller, LiveView, remote MCP, mail-in and the importers all call it, so they all behave the same.

```mermaid
flowchart LR
  apps["Mac · iPhone · wx CLI<br/>(WxCore)"] -- "WebSocket /socket<br/>token param" --> us["WxWeb.UserSocket"]
  us --> uc["WxWeb.UserChannel<br/>user:ID"]
  us --> lc["WxWeb.ListChannel<br/>list:ID presence"]
  us --> nc["WxWeb.NoteChannel<br/>note:ID relay (older apps)"]
  us --> pc["WxWeb.PageChannel<br/>page:ID relay"]
  uc -- "one Task per request<br/>(max 32 in flight)" --> router["Wx.Api.Router.request/4<br/>(rate limits) → call/4"]

  curl["curl · scripts"] -- "/api/* Bearer token" --> ac["WxWeb.ApiController.dispatch"] --> router
  ai["assistants"] -- "/mcp, Bearer token from OAuth" --> mcpc["WxWeb.MCPController"] --> mcp["Wx.MCP"] --> web
  mcp --> router
  mail["mail webhook"] -- "/mail/:secret" --> mailc["WxWeb.MailController"] --> mailin["Wx.MailIn"] --> router
  cal["calendar apps"] -- "/calendar/:secret" --> calc["WxWeb.CalendarController"] --> calendar["Wx.Calendar"]

  browser["Browser"] -- "/live LiveView socket" --> lv["WxWeb.AppLive"]
  lv -- "reads" --> web["Wx.Web"]
  lv -- "writes" --> router
  web -- "writes (Wx.Web.api/4)" --> router

  router --> ctx["Contexts: Wx.Tasks, Wx.Lists,<br/>Wx.Memberships, Wx.Folders, Wx.ListItems, …"]
  ctx --> tree["Wx.Sync.Tree + Wx.Sync.Result<br/>lock · write · bump · history"]
  tree --> pg[("Postgres")]
  router -- "after commit" --> bc["Wx.Api.Broadcast"] --> ps(("Wx.PubSub<br/>user:ID"))
  ps --> uc
  ps --> lv
```

### HTTP routes (`server/lib/wx_web/router.ex`)

| Scope | Routes | Handler |
|---|---|---|
| `/` (browser pipeline) | `GET /`, sign-in (`/sign_in`, `/sign_in/verify`, `GET`/`POST /sign_in/:token`), `DELETE /sign_out`, `GET`/`POST /join/:token`, `GET`/`POST /account/emails/:token` | `PageController` (`controllers/page_controller.ex`); `SessionController` and `JoinController` (both in `server/lib/wx_web/auth.ex`); `EmailController` and `ConfirmPage` (`controllers/email_controller.ex`). Links in emails and invite links: the GET only shows a page (mail scanners open links), its button POSTs with the page's forgery token |
| | `/oauth/authorize`, `/oauth/resume`, `/oauth/consent` | `OAuthController`: an assistant asking to connect ([mcp-oauth.md](../mcp-oauth.md)) |
| | `/connect`, `/connect/:code` | `ConnectController`: allowing `wx login --agent` |
| | `GET /files/:id`, `/avatars/:id`, `/export.json`, `/export.wxbackup` | `FileController`: checks access, then redirects to a signed URL or sends the export |
| | `live /app/settings/people/…` (an admin of a self-hosted server; a 404 for anyone else and everywhere else) | `AppLive` with `PeoplePane`, guarded by the `server_admin` plug, `on_mount {WxWeb.Auth, :require_server_admin}` and a check in each of the pane's events |
| | `live /app`, `/app/lists/:list_id`, `/app/tasks/:task_id`, `/app/smart/:kind`, `/app/settings/…` (a section each), `/app/settings/agents/…` | `AppLive` (Settings is a dialog in it: `WxWeb.SettingsPage`, with `SettingsPane`, `AgentsPane` or `PeoplePane`), guarded by `on_mount {WxWeb.Auth, :require_user}` |
| `/api` (JSON, `WxWeb.Plugs.BearerAuth`) | `POST /dev/session` (only with `dev_auth`), `GET /sign_in/options` (which ways to sign in this server has: `apple`, `apple_web`, `email_codes`, `new_accounts`, `try_without_account`), `POST /sign_in`, `/sign_in/verify`, `/sign_in/link/check` (whose link: `{token}` gives `{email}`) and `/sign_in/link` (`{token, device, device_id}` gives a device token, like `/sign_in/verify`), `/sign_in/apple`, `/sign_in/agent`, `/try` (guests), `DELETE /session`, `GET`/`POST /backup` | `ApiController` |
| | `match :*, "/*path"` | `ApiController.dispatch/2` → `Wx.Api.Router.request/4` (rate limits, then `call/4`) |
| `/auth/apple` | `GET /`, `GET /finish`, `POST /callback` | `AppleWebController`: Sign in with Apple on the web and in the Mac download |
| `/` (no session) | `/.well-known/oauth-*`, `POST /oauth/register`, `/oauth/token`, `/oauth/revoke` | `OAuthController` |
| `/mcp` (Bearer) | `POST /`, `POST /:secret` (old links), `GET` and `DELETE` (405) | `MCPController` → `Wx.MCP` |
| `/mail` (JSON) | `POST /:secret` | `MailController` → `Wx.MailIn` |
| `/calendar` | `GET /:secret` | `CalendarController` → `Wx.Calendar` |
| `/dev` (dev only) | `/mailbox` | Swoosh preview |

The API paths themselves (`GET /tasks/revisions?list_id=…`, `PUT /tasks/:id`, `PUT /tasks` for several in one write, …) are the `route/4` clauses in `server/lib/wx/api/router.ex`. A `v1/` prefix is accepted and stripped (`router.ex`). Unknown paths are a 404 `no_route`.

### The socket (`server/lib/wx_web/channels/`)

- `UserSocket` authenticates with `?token=` (a device token, looked up by SHA-256 hash in `api_tokens`). Its id is `token_socket:<hash>`, so revoking a token disconnects exactly those sockets (`user_socket.ex`).
- `UserChannel` (`user:<id>`, only your own id): `"request"` events carry `{method, path, params}`. Each runs in its own task under `Wx.RequestSupervisor` and replies to the push's ref, so replies come back out of order. Live updates arrive as `"change"`; reminders as `"reminder"`.
- `ListChannel` (`list:<id>`): Phoenix Presence for who has the list open. Push `"open"`; everyone gets the whole `"presence"` summary on every change.
- `NoteChannel` (`note:<id>`): relays Automerge `"changes"` and `"cursor"` between open copies without parsing them. For older apps: notes are gone.
- `PageChannel` (`page:<id>`): the same for a to-do's page.

### LiveView

`WxWeb.AppLive` (`server/lib/wx_web/live/app_live.ex`, the largest file) is the web app. It subscribes to the user's topic, reads everything it renders in `load/1` (`app_live.ex`) through `Wx.Web`, and writes through `Wx.Web.api/4`, `Wx.Web.update/5` or `Wx.Api.Router.call/4` directly. Settings is a dialog in it. `WxWeb.SettingsPage` reads its addresses, has the list of sections and draws what is around the open one; live components draw that: `WxWeb.SettingsPane`, `WxWeb.AgentsPane` (Settings ▸ Agents) or `WxWeb.PeoplePane` (People and This Server). They read again when `AppLive` does (`reload_settings`).

With several lists open (`/app/lists/<id>?beside=<id>,today`), `AppLive` is the first list, the sidebar, the open to-do, the dialogs and the toasts. Each list beside it is a `WxWeb.PaneLive`, a nested LiveView that runs `AppLive`'s code for one list and tells the page what to open, close or say (`{:pane, …}` messages). `Wx.OpenLists` has the rules, and `assets/js/pages.js` the motion.

## Module map

### Sync core

| Module | File | Owns |
|---|---|---|
| `Wx.Api.Router` | `lib/wx/api/router.ex` | `(method, path)` → context function; maps context errors to `{:error, status, body}`; broadcasts and notifies after successful writes |
| `Wx.Api.Json` | `lib/wx/api/json.ex` | Wire format of every entity (`type`, `id`, `revision`, timestamps, fields); masks other people's `sidebar_position` / `private_folder_id` |
| `Wx.Api.Broadcast` | `lib/wx/api/broadcast.ex` | Live updates on `user:<id>` after commit; `gone` stand-ins for people who lost access; `user_changed/1` for changes outside the tree |
| `Wx.Sync.Tree` | `lib/wx/sync/tree.ex` | Lock helpers in the global order, the `Access` struct, and `bump/1` / `bump_lists/3` (revision propagation) |
| `Wx.Sync.Result` | `lib/wx/sync/result.ex` | The `%Result{value, changes, users}` every write returns; `transact/1` (transaction, history snapshot, deadlock retry) |
| `Wx.Sync.Params` | `lib/wx/sync/params.ex` | Client id (or a new UUIDv7), base `revision`, `check_revision/2` (409) |
| `Wx.Sync.Reads` | `lib/wx/sync/reads.ex` | Read side of the walk: only live rows the user may see |
| `Wx.RootRevisions` | `lib/wx/root_revisions.ex` | Every root's latest revision in memory |
| `Wx.Permissions` | `lib/wx/permissions.ex` | Role → capabilities; `can?/2` |
| `Wx.Limits` | `lib/wx/limits.ex` | How much of everything there can be ([limits.md](../limits.md)) |
| `Wx.Schema` | `lib/wx/schema.ex` | `use Wx.Schema` and `synced_fields/0` for synced schemas; also defines `Wx.Root`, `Wx.User`, `Wx.ApiToken`, `Wx.List`, `Wx.ListMembership`, `Wx.Task`, `Wx.PrivateFolder`, `Wx.SharedFolder`, `Wx.FolderMembership`, `Wx.Schema.Validations` |
| `Wx.FractionalIndex` | `lib/wx/fractional_index.ex` | Position keys between neighbours (checked against `fixtures/fractional_index.json`) |
| `Wx.UUIDv7` | `lib/wx/uuidv7.ex` | Generate and validate ids |

### Write contexts (each returns `{:ok, %Wx.Sync.Result{}}` or `{:error, reason}`)

| Module | File | Owns |
|---|---|---|
| `Wx.Tasks` | `lib/wx/tasks.ex` | To-do create, update (including moves and completion), delete, restore |
| `Wx.Lists` | `lib/wx/lists.ex` | List create (with owner membership, or inside a shared folder), rename/reposition, delete; `authorize/2` |
| `Wx.Memberships` | `lib/wx/memberships.ex` | List sharing: invite, accept, change role, leave, remove; `heir/2` |
| `Wx.Folders` | `lib/wx/folders.ex` | Private folders, shared folders, folder memberships, moving lists between folders, `access_change/3` |
| `Wx.ListItems` | `lib/wx/list_items.ex` | Notes, comments, files, subtasks, item links, links and pages (children of a to-do that sync per list); also defines their schemas `Wx.Note`, `Wx.Page`, `Wx.Comment`, `Wx.Subtask`, `Wx.Link`, `Wx.ItemLink`, `Wx.Attachment` (table `files`) |
| `Wx.Messages` | `lib/wx/messages.ex` | A list's chat (`LIST_CHAT=on`): messages that belong to the list, not a to-do; also defines `Wx.Message` |
| `Wx.Pages`, `Wx.PageBlocks` | `lib/wx/pages.ex`, `lib/wx/page_blocks.ex` | A to-do's page (a list of blocks): server-side writes as page ops (the web's detail page, duplicate, backup restore), the shared rules for drawing its blocks and its `plain_text` (fixtures/pages.json, `draws`), and for what written Markdown becomes (`written/1`, `inline/1`, `writing/4`; fixtures `writes`). The ops themselves run in the NIF: `Wx.Automerge.page_blocks/1`, `page_new/1`, `page_apply/2` (`native/wx_automerge`, fixtures `edits`) |
| `Wx.UserItems` | `lib/wx/user_items.ex` | Settings, reminders, read markers (one user's own rows); also defines `Wx.Setting`, `Wx.Reminder`, `Wx.ReadMarker` |
| `Wx.Blocks` | `lib/wx/blocks.ex` | Blocking a person ([features.md](../features.md#report-and-block)); also defines `Wx.Block` |
| `Wx.Preferences` | `lib/wx/preferences.ex` | Per-list view settings; also defines `Wx.ListPreference` |
| `Wx.Files` | `lib/wx/storage.ex` | File attachments: create returns a signed upload URL, `ready` only once the object exists, download URLs |
| `Wx.Accounts` | `lib/wx/accounts.ex` | Users with their root, Inbox and owner membership; profile updates; account deletion; device tokens |
| `Wx.Repeat` | `lib/wx/reminders.ex` | Next occurrence of a repeating to-do, in the completing transaction |

### Around the tree (not synced, or built on the router)

| Module | File | Owns |
|---|---|---|
| `Wx.SignIn`, `Wx.SignInLink` | `lib/wx/sign_in.ex`, `sign_in_link.ex` | Email code and sign-in link, and the link that opens the app (`fixtures/sign_in_links.json`); same file defines `Wx.Mailer` and `Wx.Emails` |
| `Wx.Rates`, `WxWeb.ClientIP` | `lib/wx/rates.ex`, `lib/wx_web/client_ip.ex` | Rate limits against abuse: counts per person and network in a RAM Mnesia table, swept every 5 minutes; the requester's network (docs/limits.md, "Rate limits") |
| `Wx.AppleAuth`, `Wx.AppleKeys` | `lib/wx/apple_auth.ex`, `apple_keys.ex` | Sign in with Apple token check, and Apple's keys |
| `Wx.Guests` | `lib/wx/guests.ex` | Trying it without an account ([guests.md](../guests.md)) |
| `Wx.UserEmails`, `Wx.AccountDeletion` | `lib/wx/user_emails.ex`, `account_deletion.ex` | More emails on an account; the code that confirms deleting it |
| `Wx.SelfHosted`, `Wx.People` | `lib/wx/self_hosted.ex`, `people.ex` | A self-hosted server (`SELF_HOSTED=on`): only an admin adds and removes people ([self-hosting.md](../self-hosting.md#people)) |
| `Wx.Security` | `lib/wx/security.ex` | Security log and devices |
| `Wx.McpUrls` | `lib/wx/mcp_urls.ex` | Secret URLs (calendar, mail, old MCP links), stored hashed |
| `Wx.Secrets` | `lib/wx/secrets.ex` | Encrypts what the server has to show again (invite links) |
| `Wx.MCP` | `lib/wx/mcp.ex` | Remote MCP tools, reading through `Wx.Web` and writing through the router |
| `Wx.MCP.OAuth`, `Wx.MCP.Scopes` (and `Client`, `Grant`, `RefreshToken`) | `lib/wx/mcp/` | Connecting an assistant, and what each tool needs ([mcp-oauth.md](../mcp-oauth.md)) |
| `Wx.MCP.Settings` | `lib/wx/mcp/settings.ex` | The `settings` and `update_settings` tools: your own settings, for a connection acting as you only ([mcp-oauth.md](../mcp-oauth.md)) |
| `Wx.MCP.Apps` | `lib/wx/mcp/apps.ex`, `priv/mcp/app.html` | MCP Apps: the list, to-do and work queue views drawn in the chat, for clients that say they draw them ([mcp-apps.md](../mcp-apps.md)) |
| `Wx.Agents`, `Wx.AgentWork`, `Wx.AgentSignIn` | `lib/wx/agents.ex`, `agent_work.ex`, `agent_sign_in.ex` | Agent users you own; their work queue and claims; `wx login --agent` ([your-claude.md](../your-claude.md)) |
| `Wx.ChatPane`, `Wx.ListChat`, `Wx.LinkedText` | `lib/wx/chat_pane.ex`, `list_chat.ex`, `linked_text.ex` | What the web shows of a list's chat: open, and beside the list's people while it's closed; the rules WxCore has too (`fixtures/list_chat.json`); to-dos' titles in place of their addresses |
| `Wx.ChatWork` | `lib/wx/chat_work.ex` | Messages in lists' chats that mention an agent: waiting, picked up, answered |
| `Wx.InviteLinks` | `lib/wx/invite_links.ex` | Invite links for lists and folders; also defines `Wx.InviteLink` |
| `Wx.History` | `lib/wx/history.ex` | Snapshots after each write, diffs, restore (for people, not sync) |
| `Wx.Notify` | `lib/wx/notify.ex` | Who to tell after a write, by push or email; `Wx.Notify.EmailJob` (Oban) |
| `Wx.Push`, `Wx.Push.APNs`, `Wx.Push.JWT` | `lib/wx/push.ex`, `lib/wx/push/` | Push notifications ([push.md](../push.md)) |
| `Wx.Reminders` | `lib/wx/reminders.ex` | Reminder delivery job (`Wx.Reminders.Job`) |
| `Wx.Presence` | `lib/wx/presence.ex` | Who has a list open |
| `Wx.Storage` | `lib/wx/storage.ex` | Signed URLs; adapters `Wx.Storage.S3`, `Wx.Storage.Folder` (`FILES_DIR`; its addresses are `WxWeb.StoredFiles`, `/stored/<token>`) and `Wx.Storage.Memory` |
| `Wx.Storage.Deletions`, `Wx.UploadSweeper`, `Wx.DeletedAtSweeper` | `lib/wx/storage/deletions.ex`, `upload_sweeper.ex`, `deleted_at_sweeper.ex` | Deleting files' bytes, unfinished uploads and old deleted rows ([deleted-at-sweeping.md](../deleted-at-sweeping.md)) |
| `Wx.Trash`, `Wx.TrashContent`, `Wx.TrashWords` | `lib/wx/trash.ex`, `trash_content.ex`, `trash_words.ex` | The Trash: what's in it, putting back, deleting for good ([architecture.md](../architecture.md#the-trash)); its rows and words for the web and assistants |
| `Wx.Notes` | `lib/wx/notes.ex` | Server-side note writes (409 → Automerge merge → retry), for old note rows |
| `Wx.Automerge` | `lib/wx/automerge.ex` | Rustler NIF around the automerge crate (`server/native/wx_automerge`) |
| `Wx.Web` | `lib/wx/web.ex` | Reads and writes for LiveView (sidebar, smart lists, row metadata, activity) |
| `Wx.Export` | `lib/wx/export.ex` | Everything a user can see, as JSON |
| `Wx.Backup` | `lib/wx/backup.ex` | A whole account as a `.wxbackup` file, and restoring one |
| `Wx.Duplicate` | `lib/wx/duplicate.ex` | Duplicate a list |
| `Wx.Import.Common`, `.Sources`, `.Wunderlist` | `lib/wx/import/` | Importers, all writing through the router |
| `Wx.Import.Microsoft`, `.MicrosoftAPI`, `.MicrosoftRun` | `lib/wx/import/` | Microsoft To Do: its answers in the importers' shape; signing in and reading; one person's import, a process that holds the access in memory |
| `Wx.MailIn`, `Wx.Calendar` | `lib/wx/mail_in.ex`, `lib/wx/calendar.ex` | Mail-in to-dos; iCalendar feed |
| `Wx.LinkPreview` | `lib/wx/link_preview.ex` | Titles and pictures of linked pages |
| `Wx.Reports`, `Wx.Diagnostics`, `Wx.TipJar`, `Wx.OtherDevices` | `lib/wx/reports.ex`, `diagnostics.ex`, `tip_jar.ex`, `other_devices.ex` | Reports and diagnostic reports, sent by email; tips; where to get the apps |
| `Wx.Status`, `Wx.Errors`, `Wx.Alerts`, `Wx.Metrics`, `Wx.ClusterWatch` | `lib/wx/` | How the server is doing ([operations.md](../operations.md)) |
| `Wx.QuickAdd`, `Wx.MixedAdd`, `Wx.Mention`, `Wx.CommandBar`, `Wx.Theme`, `Wx.ColorSystem`, `Wx.Grouping`, `Wx.ItemQuery`, `Wx.ActivityFeed`, `Wx.SharingSheet`, `Wx.ShareMark`, `Wx.OpenLists` | `lib/wx/*.ex` | Elixir ports of WxCore logic, each checked against a shared fixture in `fixtures/` |
| `Wx.SampleList` | `lib/wx/sample_list.ex` | The first list a new account gets |

### Web

| Module | File | Owns |
|---|---|---|
| `WxWeb.ChatView` | `lib/wx_web/live/chat_view.ex`, `assets/js/chat.js`, `floating.js`, `floating_chat.js` | Draws a list's chat over its list, and the button it grows out of, with a new message in it; its events are `AppLive`'s |
| `WxWeb.Endpoint`, `WxWeb.Router` | `lib/wx_web/endpoint.ex`, `router.ex` | Sockets (`/socket`, `/live`), plugs, routes |
| `WxWeb.Auth` | `lib/wx_web/auth.ex` | Browser session (a device token), `fetch_user`, `on_mount :require_user`; also `SessionController`, `SessionHTML`, `JoinController` |
| `WxWeb.ApiController`, `WxWeb.Plugs.BearerAuth` | `lib/wx_web/controllers/api_controller.ex` | HTTP door to the router, sign-in JSON endpoints |
| `WxWeb.UserSocket`, `UserChannel`, `ListChannel`, `NoteChannel`, `PageChannel` | `lib/wx_web/channels/` | See above |
| `WxWeb.AppLive`, `WxWeb.PaneLive`, `WxWeb.SettingsPane`, `WxWeb.AgentsPane`, `WxWeb.PeoplePane`, `WxWeb.Reporting` | `lib/wx_web/live/` | The web app |
| `WxWeb.OAuthController`, `WxWeb.ConnectController`, `WxWeb.AppleWebController` | `lib/wx_web/controllers/` | Connecting assistants, allowing `wx login --agent`, Apple's web sign-in |
| `WxWeb.CoreComponents`, `WxWeb.Layouts` | `lib/wx_web/components/` | Components and layouts |

## Where to start reading

1. `lib/wx/sync/tree.ex`. The lock order and `bump/1`.
2. `lib/wx/sync/result.ex` and `lib/wx/sync/params.ex`. How a write is wrapped, and where a 409 comes from.
3. `lib/wx/tasks.ex`. The most complete write: create, update with a move, completion side effects, delete, restore.
4. `lib/wx/api/router.ex`. Every path and every error mapping in one file.
5. `lib/wx_web/channels/user_channel.ex`. How requests run concurrently.
6. `test/wx/sync/tree_test.exs` with `test/support/sync_helpers.ex` (`assert_bumped/3`). The bump rules as executable examples.
7. `lib/wx_web/live/app_live.ex` with `lib/wx/web.ex`, and `test/wx_web/state_oracle_test.exs`. The web app.
