# Wxnderlist

## This repository is public

It is public. Write everything in it as if strangers read it, because they do: code, comments, tests, fixtures, docs, screenshots, file names, branch names, commit messages, and pull request titles, text and pictures. Deleting something later doesn't take it back; git and GitHub keep it.

Never put in:

- **Personal data:** real people's names, email addresses, phone numbers, photos, or anything from someone's real account (their lists, to-dos, comments). Use made-up people (Ann Avery, `ann@example.com`) and made-up lists, in screenshots too. Where feedback came from a person, write "design feedback, Dec 15", not who said it.
- **Secrets:** keys, tokens, passwords, sign-in links, connector addresses, database addresses. They belong in the environment or a gitignored file, and an `.example` file shows the names only.
- **Private details:** home folder paths, private hostnames and IP addresses, device ids, account and team ids, other private projects' names, production logs or data.

Public on purpose: the LICENSE's names, the website's people and legal pages (`site/`), the support and sender addresses, and the settings of our own servers (`fly*.toml`).

Write simply: short sentences and everyday words. Say what something does and stop. No slogans ("X is a commitment, not a side effect"), no drama, no selling. Docs say what a thing is, how it works and how to use it: no promises, no plans, no history of how it came to be, and no reasons for choosing it over something the reader never heard of.

Look at your diff for these before you commit. If something private was already pushed, say so to whoever you work for at once (a leaked secret has to be replaced, not only deleted).

A list app for people who share lists. Design docs live in `docs/`:

- `docs/architecture.md`: entities, revision propagation, sync walk, transport. Read this before touching sync code.
- `docs/developing.md`: building, running and testing everything; signing; the CLI. The README is for curious people: getting the apps, what's where. Nothing about developing goes in it.
- `docs/features.md`: what it does, and where. Report and block (blocking people, reporting invitations, comments and people; Apple's App Review guideline 1.2) is a section of it. Keep it to what's built: plans, design feedback and test diaries don't belong in the repository.
- `docs/security.md`, `docs/self-hosting.md`: what protects people's data, self-hosting. `SELF_HOSTED=on` (compose.yaml; off everywhere else) means only an admin makes accounts: `Wx.People`, `Wx.SelfHosted`. Its own OIDC provider can let a group in (`Wx.OIDC`). A new way to sign in or make an account has to stay shut there: add it to `test/wx_web/self_hosted_doors_test.exs`.
- `bin/self-host`: sets up and looks after someone's own server (setup, status, people, https, backup, restore, stop, update…). It never deletes a Docker volume that was there before it ran. To do that for someone, follow `.claude/skills/self-host/SKILL.md`. A new command needs a line in the guide and the skill (`make test-bin` checks).
- `docs/server/`: the Phoenix app: module map (`README.md`), conventions, data model (ER diagram, bump rules), sync sequence diagrams.
- `docs/your-claude.md`: your Claude as a list member (Settings ▸ Agents, a chat, a scheduled task, a Claude Code session watching with `wx watch`). `wx login --agent` (allowed in a browser) is there too; `bin/agent-sign-in-check` proves it end to end. The Chrome extension signs in as an assistant does, with OAuth approved in the browser (`extension/README.md`, `bin/extension-sign-in-check`).
- `docs/mcp-oauth.md`: how assistants connect (OAuth: act as me, or as an agent; permissions, old connector URLs). A new MCP tool needs a scope in `Wx.MCP.Scopes`.
- `docs/mcp-apps.md`: MCP Apps: the list and to-do views Claude draws in the chat (`Wx.MCP.Apps`), the spec, and how to try them.
- `docs/linux.md`: the Swift package on Linux (`bin/linux build|test`, in a container): what differs (Automerge vendored, SwiftNIO WebSocket, what's off).
- `docs/android.md`: the Android app (`android/`, SwiftUI drawn by Skip on WxCore compiled for Android; `bin/android deps|core|test|build|run`): SQLite and Automerge built for Android, what differs, releases (`bin/android-key`, `bin/android-release`).
- `docs/ui-state.md`: UI as a function of state on every client, and the "live equals fresh" oracles that prove it.
- `docs/load-testing.md`: `converge load`, what passing means, what limits a server. `docs/operations.md`: several machines, database connections, and how it's doing (`bin/production-status`, `/_alerts`, errors and metrics) without reading logs.
- `docs/limits.md`: how much of everything there can be. Nothing unbounded: a new kind of row needs a limit there.
- `docs/deleted-at-sweeping.md`: deleted_at sweeping: permanently deleting what was deleted long enough ago. A new table with people's data needs a place in `Wx.DeletedAtSweeper`.
- `docs/guests.md`: trying it without an account.
- `docs/diagnostics.md`: the diagnostic report people send (Help ▸ Send Diagnostic Report…, Settings on the iPhone): what's in it, what never is, where it goes (`SUPPORT_EMAIL`).
- `docs/mac-updates.md`: the Mac download and its updates.
- The colour system: what each colour is for is in `fixtures/color-system.json`, the rules in `WxCore/ColorSystem.swift`, `WxCore/ColorTemplate.swift` (how strong each surface and its text are, in OKLCH lightness) and `Wx.ColorSystem`. The eight built-in themes come from that JSON (`bin/gen-themes` writes the Swift copy); `appearance` (system, light, dark) picks a theme's set.
- `docs/push.md`: push notifications (APNs): who's told when, devices, the secrets.
- `docs/tip-jar.md`: Settings ▸ Support Us: tips and your other devices (Apple in-app purchase on the apps, Stripe links on the web; off unless the server turns it on).

## Layout

- `server/`: Phoenix app (`Wx`, `WxWeb`). Postgres, sync API over a channel, and the web app (LiveView).
- `core/`: Swift package. `WxCore` (no UI code), `wx` CLI, `converge` harness.
- `fixtures/`: JSON test vectors shared by Elixir and Swift tests. Both sides must pass the same cases.
- `site/`: the landing page at wxnderlist.app (plain files, Cloudflare Pages; see `site/README.md`).

## Commands

- `bin/setup-mac`: set up a Mac with Homebrew from scratch (non-interactive, safe to rerun; `--check` changes nothing). Needs Xcode and Homebrew already installed.
- `Signing.xcconfig` holds placeholders (no team, `com.example.wxnderlist`); a real team, bundle IDs and app group go in the gitignored `Signing.local.xcconfig` (copy the `.example`; worktrees link the main checkout's with `bin/link-signing`). Never hard-code `app.wxlist` or the app group in Swift or scripts: read `SharedInbox.appGroup` or the built app's Info.plist.
- `make server`: run Phoenix on :4000. It starts `bin/storage` (Garage on :3900, for attached files; every checkout and test server on this machine shares it).
- `make deploy-staging`, `make deploy-production`: deploy to Fly with the commit passed in, so `/_health` and Settings show it (docs/operations.md; the app names in `fly.toml` and `fly.production.toml` are the project's own).
- `make mac-run`: build and open the Mac app. Without a team in `Signing.local.xcconfig`, or a certificate for it, it's signed ad hoc (`SIGN=local`; `.wx-local.mk` from `bin/setup-mac`).
- `make test`: Elixir and Swift tests. `make mac-test`: the Mac app's unit tests (`mac/WxnderlistTests`: TextKit layout measured without a window, in seconds). `bin/ios-test`: the iPhone app's (`ios/WxnderlistTests`: the page editor measured inside the app, in seconds). `bin/ios-check` and `make mac-check` drive the apps against the test server (`bin/test-server start`: a free port it picks, a database and output folder per checkout or worktree, one shared "Wx Test iPhone" simulator taken in turns, a checkout pinned to your HEAD, so commit first; you can keep working on :4000 meanwhile); `bin/ios-touch` sends real taps and drags (XCUITest) for what launch-time automation can't show. `bin/ios-scroll-check` seeds a 40-list account and measures scrolling the home screen (how often it's made again, the store's statements). `make test-server`, `make test-core` separately.
- `make converge ARGS="--runs 100"`: convergence harness against a running dev server.
- `bin/full-run`: every test and check on one commit, with its own server (database `wx_full_run`); results in `~/.wxnderlist/full-runs/`. `bin/full-run install` runs it at 05:00 and 17:00 on origin/main (a LaunchAgent). Its slow checks keep the everyday suites fast.
- `wx watch [list] --only … --by … --json`: a line per event as it happens; with `--exit-on-event` in a background command, it exits (and wakes Claude) when something happens, and the next run starts where it stopped (`wx skill install` explains `wx` to Claude Code).
- `bin/security-review [area…]`: models read the code for security holes (docs/developing.md). Check every finding yourself. This repository is public: deploy a fix before pushing it, and never write an unfixed hole anywhere in it.
- `make reset-db`: drop, create, migrate, seed.

Swift: always use `bin/swift` (it runs `xcrun swift` in `core/`). Never call a bare `swift`: the one on PATH may be a swiftly toolchain that can't build against the Xcode SDK.

Postgres: local Homebrew, connecting as `$USER` with no password (override with `PGUSER` / `PGPASSWORD`).

## Rules

- Sync model: per-entity `revision`, parents bumped in the same transaction, clients walk down the tree. No change feed, no operation log. (History snapshots exist for people, never for sync: see architecture.md.)
- Keep it self-hostable: no feature may require our hosted service; outside services are optional (docs/self-hosting.md).
- Core sync never reads content: the server checks revisions and permissions, never what's in a row.
- Every write locks rows in the global order: tasks, a to-do's children (notes, comments, subtasks…), lists, private folders, shared_folders, list_memberships, folder_memberships, users, roots (each sorted by id), then writes, then bumps each affected row once. See `Wx.Sync.Tree`.
- The server never merges user data. Stale writes get a 409 with the current object; the client three-way merges ("mine wins" on same-property conflicts) and retries.
- `position` columns are fractional-index strings compared bytewise (`COLLATE "C"` in Postgres).
- IDs are UUIDv7, generated by clients.
- UI is a function of state: every screen shows exactly what a fresh launch would draw from the same data (docs/ui-state.md). Views draw from values computed from the store, explicit session state (selection, `PendingCompletions`) and the time; never from state a view keeps (SwiftUI keeps `@State` across moves, AppKit reuses cells). Rows use `TaskRowContent`/`CommentContent`; edit fields write only changes from where editing began; a failed write redraws from state. Prove new screens with the "live equals fresh" oracles: `make mac-check`, `bin/ios-check state_`, `bin/android-check`, `server/test/wx_web/state_oracle_test.exs`.
- Every test passes and means something: no flakes, no fake tests, no tests nobody cares about. A failing test (yours or one that "already failed on main") gets fixed, or deleted if what it checks no longer matters; a flaky one gets fixed, not rerun until it passes. Never report a known failure as normal.
- Prove behaviour with unit tests first, and be creative about making hard things unit-testable: move the logic out of views into WxCore (or plain functions) with fixtures shared by the clients, so keystrokes, drags and layout rules are tested in seconds. App checks (`mac-check`, `ios-check`, `ios-touch`) only prove the wiring. A full run of a suite around 5 minutes is the guide (not a hard target: say how long suites take, speed up what is clearly slow).
- `make mac-check` and `bin/ios-check` run the app as last built: `make mac` / `make ios` first, or they test old code.
- Never run parallel xcodebuild commands; capture build output to log files.
- Clean up after yourself, as soon as you're done and before you report: stop every server, simulator, browser, file watcher and load generator you started for development (`bin/test-server stop`), drop your test databases, and delete your temporary files. Delete a finished worktree once its work is on main or on a pushed branch (`git worktree remove`, without `--force`). Check with `ps` that none of it still runs. Never stop what you didn't start. Leave a `wx watch` that listens for work assigned to you (docs/your-claude.md) running: it isn't part of development, and it keeps going between tasks.
- Keep README.md's "Install" section current: how to get the Mac and iPhone apps and `wx`, and nothing else (no servers, no sign-in steps; the apps explain those). Using another server is in docs/self-hosting.md, "Connecting the apps". Change them in the same commit as whatever changes those steps.
