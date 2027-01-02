# Developing

How to build, run and test everything here. Commands run from the top of the repository.

## Getting started on a Mac

You need two things installed first: **Xcode 27** (open it once so it finishes installing) and **[Homebrew](https://brew.sh)**. Then:

```bash
git clone https://github.com/myobie/wxnderlist.git && cd wxnderlist
bin/setup-mac
```

`bin/setup-mac` installs what's missing with Homebrew: Elixir (with Erlang), Postgres 17 (started as a service), Garage (stores attached files), Node, Rust, XcodeGen and coreutils (`timeout`). It also creates and seeds the development database, builds the web assets and the `wx` CLI, and picks how to sign the Mac app. It never prompts, so an agent can run it, and it's safe to run again. `bin/setup-mac --check` reports what's missing without changing anything.

Then, in two terminals:

```bash
make server     # the server and web app at http://localhost:4000
make mac-run    # builds and opens the Mac app
```

Sign in with any email and name: the development server signs you in without a code. The seed data includes two accounts with shared lists, `ann@example.com` and `bob@example.com`, and the web app at http://localhost:4000 works the same way. For the iPhone app in the simulator, `make ios` builds it and `make ios-snapshot` runs it (see "The iPhone app" below).

If something fails, the build logs are in this checkout's `.build/logs/` (`mac-build.log`, `ios-build.log`, `swift-build.log`). `make test` runs the server and Swift tests.

**No Apple team needed.** The checked-in `Signing.xcconfig` sets no team and placeholder bundle IDs (`com.example.wxnderlist`), so `make mac` signs the Mac app ad hoc, to run on this Mac, and `make ios` builds for the simulator. Sign in with Apple, the widgets and the share extension need a team, so they don't work in that build; everything else does. To get those back, or to run on a real iPhone, sign with your own Apple team and bundle IDs (see "Your own bundle IDs").

**Swift: always use `bin/swift`.** It runs `xcrun swift` (Xcode's toolchain) inside `core/`. That's the only supported way to build the Swift code: other toolchains on your PATH, such as swiftly or swift.org downloads, may not match the Xcode SDK and fail with confusing errors. The Makefile already uses it.

## Try it from the CLI

With `make server` running, in another terminal, two "devices" for the same account:

```bash
export WX_HOME=$PWD/core/.build/wx-home WX=$PWD/core/.build/debug/wx
$WX login -p phone --dev --email ann@example.com --name Ann
$WX login -p laptop --dev --email ann@example.com
$WX list add -p phone Groceries
$WX add -p phone Groceries "Milk"
$WX offline -p phone on
$WX edit -p phone Milk --title "Oat milk"
$WX edit -p laptop Milk --star
$WX offline -p phone off
$WX tasks -p laptop Groceries
```

`wx watch -p laptop` prints live updates as they arrive; `wx walk -v` shows what the sync walk fetched; `wx show <id>` shows a row, its merge base and pending state.

Attached files are stored by [Garage](https://garagehq.deuxfleurs.fr) (`brew install garage`) on `127.0.0.1:3900`. `make server` and `bin/test-server start` start it, and they all share it; `bin/storage start|stop|status` does it by hand. The files are in `~/.wxnderlist/dev-storage`. Everything else works without it.

## The CLI

`make install-wx` puts `wx` from this checkout in `~/.local/bin` (add `PREFIX=/usr/local/bin` for another place). `wx --help` lists every command. Each command signs in as a profile (`-p`), syncs, acts, and syncs again (`--no-sync` skips that).

- **Lists and folders:** `lists`, `list add|rename|move|rm`, `folders`, `folder …`, `order`, `sort`, `reorder`
- **To-dos:** `add` reads quick-add text ("call mom tomorrow at 5pm #family", "pay rent every month on the 1st *"; `--literal` turns that off). Also `edit` (`--due`, `--star`, `--assign`, `--repeat week:2` or `week:mon,thu`, `--repeat-from completion`), and `complete`, `move` and `rm`, which take several to-dos. `undo` brings back the last deleted to-do.
- **Details:** `task`, `page show|write|edit|rm` (a to-do's writing; edits merge), `comment`, `chat` (a list's chat, on a server with `LIST_CHAT=on`), `activity`, `conversations`, `attach`, `files`, `download`
- **Smart lists and settings:** `today`, `tomorrow`, `starred`, `assigned`, `all`, `completed`, `settings`, `set`, `badge`
- **Sharing:** `share`, `invites`, `accept`, `leave`, `members`, `role`, `remove`, `me`
- **Reminders:** `remind <task> in 30m | tomorrow 9:00`, `reminders`; `watch` prints them when they fire
- **Find:** `search` (full text over titles, pages and comments, offline) and `tag`
- **Data:** `copy` (a list as text), `export --to file.json`, `account delete --yes`

## The web app

LiveView, served by `make server` at http://localhost:4000. Sign in with your email: in development the code is shown on the page (and every email the server sends is at http://localhost:4000/dev/mailbox). Notes are edited in the browser with Automerge (`server/assets/js/notes.js`), so they merge with edits from the apps.

The first time: `cd server/assets && npm install` (Automerge). If `mix assets.build` dies with exit 137 on macOS 27, the downloaded Tailwind binary needs an ad-hoc signature: `codesign --force --sign - server/_build/tailwind-macos-arm64-*`.

`node server/assets/scripts/shot.mjs <url> out.png [wait-ms] [js]` screenshots a page in headless Chrome (and evaluates JS), for checking the web app from scripts.

## The Mac app

AppKit, in `mac/`. Releases and their updates: [docs/mac-updates.md](mac-updates.md). The Xcode project is generated from `mac/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`); don't edit the `.xcodeproj`, it isn't checked in.

```bash
make mac-run
```

It signs in against `make server` (development sign-in: an email and a name). Development builds have a menu on the sign-in screen with This Mac and staging. On a Mac without the project's Apple team it's signed ad hoc (see "Signing and devices"). Its data lives in `~/Library/Application Support/Wxnderlist`; set `WX_APP_HOME` to use another folder. Unit tests (`make mac-test`) never use it: without a `WX_APP_HOME` they get a temporary folder. Only Debug builds have that protection, so a Release build quits at once when it's started to run tests. `make mac-snapshot OUT=/tmp/wx.png SELECT=today` renders the window to a PNG and quits, for checking the UI from a script (see `Snapshot` in `mac/Wxnderlist/Snapshot.swift` for `WX_SNAPSHOT_ACTIONS`).

## The iPhone app

SwiftUI, in `ios/`, generated from `ios/project.yml` like the Mac app. `make ios` builds it for the simulator SDK; open `ios/WxnderlistiOS.xcodeproj` after `make ios-project` to run it on a device (set your team).

`make ios-snapshot OUT=/tmp/ios.png ROUTE=list:Trip ACTIONS="add:milk tomorrow"` installs the build in a simulator, signs in (dev sign-in, `EMAIL=`), runs the actions, opens the route, and saves a screenshot, all through `simctl`. See `ios/Wxnderlist/Automation.swift` for the actions.

### App Store screenshots

`bin/app-store-screenshots` makes them for the sizes App Store Connect asks for: the 6.3-inch iPhone, the iPhone Duo and the 13-inch iPad. It seeds a made-up account on the test server, then opens each screen in its own simulator and saves it once it stops changing.

    bin/test-server start
    make ios
    bin/swift build --product wx
    bin/app-store-screenshots              # seed, then every size
    bin/app-store-screenshots shots duo    # one size again

They go to `.build/app-store-screenshots/<size>/`, named for the device and numbered in the order App Store Connect shows them (`iPad-13-01-todo-page.png`). The Duo's set has both: folded (1398×2034) and open (2853×2007, wider than tall). Only a UI test can move the Duo's hinge and take a picture of the open screen, so all the Duo's come from `ios/WxnderlistUITests/DuoShots.swift`, which the script runs.

## Icons

The icons are our own SVGs, drawn 20 by 20, some again at 16 for beside counts, dates and letters (a name ending in `.16`). The Mac and iPhone apps draw them from `apple/Icons.xcassets`, the web from `server/assets/icons` (the same files, with dashes for dots: `icon-chevron-down-16`).

The Swift code names SF Symbols. `WxIcon` (`core/Sources/WxCore/WxIcon.swift`) says which drawing stands for each; one without a drawing shows Apple's symbol. To add a drawing, put the SVG in both places and its name in `WxIcon.drawn` (`WxIconTests` checks they match). In Tailwind write the whole class name (`icon-trash`): a name put together at run time isn't in the CSS.

## Developing with your own iPhone

Your iPhone can use the development server on your Mac, over Tailscale or your Wi-Fi:

```bash
make server-lan HOST=your-mac.your-tailnet.ts.net     # listens on every interface; links and file URLs use HOST
make ios WX_SERVER_URL=http://your-mac.your-tailnet.ts.net:4000
```

The URL is baked in as the sign-in screen's default (and editable there). The app allows plain http for this. The phone must also reach port 3900, for attached files: `make server-lan` opens storage to your network too, and `bin/storage stop` closes it.

## Assistants (MCP)

Our server has a public MCP address, `https://app.wxnderlist.app/mcp`. Assistants add it as a remote MCP server and sign in with OAuth. In Claude Code:

```bash
claude mcp add --transport http --scope user wx https://app.wxnderlist.app/mcp
```

When you sign in, choose **As me** (default) or **As an agent**, which makes a new agent with the name you give it. Manage both in Settings ▸ Agents. Every server has the same thing at its own address, shown there too. See [Connecting an assistant](mcp-oauth.md).

The address also accepts a Wx device token as a bearer token. Remote edits to a to-do's page use Automerge through a Rust NIF (`server/native/wx_automerge`), so building the server needs a Rust toolchain.

### Run the MCP server on your own computer

`wx` has one too. `wx mcp -p <profile>` serves MCP over stdio and acts as that profile's user. It works from the copy of your lists on this computer. Its tools cover lists, to-dos (with quick add), search, pages, comments and activity, and they give the same answers as the remote ones (`fixtures/mcp_tools.json`). To add it to Claude Code:

```bash
claude mcp add wxnderlist -- wx mcp -p <profile>
```

With the profiles from "Try it from the CLI", say where they are: `claude mcp add wxnderlist -e WX_HOME=$WX_HOME -- $WX mcp -p laptop`.

## Agents as list members

An agent is an AI member you own; members see whose agent it is. Make one in Settings or with the CLI, add it to lists or a shared folder, then assign it to-dos or mention it ("@Helper plan the snacks" in the add field, or in a comment). It picks up work from you only, unless you say anyone in its lists (`wx agent pickup Helper anyone`).

```bash
$WX agent create -p laptop "Helper"           # saves a profile "helper" for it
$WX agent invite -p laptop helper Groceries
```

Every app's sharing sheet has Add an Agent. To sign `wx` in as an agent: `wx login -p helper --agent Helper --server <address>`, then allow it in your browser (`--no-browser` prints a link and code for another device).

## Signing and devices

The repository names no Apple team: `Signing.xcconfig` holds placeholders (no team, `com.example.wxnderlist`, app group `group.com.example.wxnderlist`). The project's own builds (the TestFlight and Mac download ones, `app.wxlist`) set their team and bundle IDs in a `Signing.local.xcconfig` on the Mac that releases them, as anyone's own builds do (next section). The release scripts (`bin/ios-release`, `bin/mac-release`) refuse to sign with the placeholders.

| Build | With your team (`Signing.local.xcconfig`) | Without one |
|---|---|---|
| `make mac` | Apple Development signing; everything works. Xcode needs that Apple ID in Settings ▸ Accounts. | Ad hoc (`SIGN=local`, automatic when no team is set). Runs locally; no Sign in with Apple, widgets or share extension. |
| `make ios` (simulator) | Ad hoc; no account needed. | Same. |
| `make ios-device DEVICE="<name>"` | Builds for a real iPhone and installs it (`xcrun devicectl list devices` names them). | Needs a team (next section). |

With a team set but no certificate for it on this Mac, `bin/setup-mac` writes `SIGN=local` to `.wx-local.mk`; delete that file to sign with the team again.

## Your own bundle IDs

To sign the apps with your own Apple team, so you get a real iPhone build, Sign in with Apple, widgets and the share extension, give them bundle IDs your team can register. That takes one file, and it's gitignored, so nothing you commit changes:

```bash
cp Signing.local.xcconfig.example Signing.local.xcconfig
```

```
DEVELOPMENT_TEAM = ABCDE12345                  // your team ID (Xcode ▸ Settings ▸ Accounts, or developer.apple.com ▸ Membership)
WX_BUNDLE_ID = com.yourname.wxnderlist         // the extensions become .share and .widget
WX_APP_GROUP = group.com.yourname.wxnderlist   // must start with "group." (left out: group.<WX_BUNDLE_ID>)
```

Then build as usual: `make mac`, `make ios`, or `make ios-device DEVICE="<name>"`. Xcode registers the App IDs and the app group under your team on the first signed build. Your Apple ID needs to be in Xcode ▸ Settings ▸ Accounts for that.

- **How it works:** both projects read `Signing.xcconfig`, which is checked in and holds the placeholders. It ends with `#include? "Signing.local.xcconfig"`, so your file overrides any of the three settings, and nothing else changes when it's absent. A git worktree has no gitignored files of its own, so `bin/link-signing` (run by the Makefile, `bin/setup-mac`, `bin/ios-touch` and the release scripts) links its main checkout's file in. The settings flow into the bundle IDs, the entitlements and a `WXAppGroup` Info.plist key, which the app and extensions read at runtime (`SharedInbox.appGroup`). `bin/ios-check` and `bin/ios-snapshot` read the IDs from the built app.
- **Back to ad hoc:** if you set your own team, delete `.wx-local.mk` if `bin/setup-mac` wrote one, so `make mac` signs with your team instead. `bin/setup-mac` reads `DEVELOPMENT_TEAM` from your file and only falls back to ad hoc when that team's certificate isn't in your keychain.
- **A free Apple ID** (Xcode calls it a "Personal Team") can't sign Sign in with Apple, so `make ios-device` fails with "Personal development teams … do not support the Sign In with Apple capability". Add `FREE_TEAM=1`: the build leaves that one entitlement out and puts it back afterwards (nothing to commit). Widgets, the share sheet and the app group still work; sign in with email instead. Apple lets a free team's builds open for 7 days, so rebuild weekly. To make it the default on your Mac, add `FREE_TEAM=1` and `DEVICE=<name or id>` to `.wx-local.mk`, then plain `make ios-device` does it all.
- **Sign in with Apple** also needs the server to accept your bundle ID: start it with `APPLE_AUDIENCES=com.yourname.wxnderlist make server`. The value is comma-separated, so it can list both IDs. It also needs the Sign in with Apple capability on your App ID, which Xcode adds from the entitlements.
- **In the simulator,** nothing to allow: the app asks for quiet notifications, which iOS grants without a prompt. After the simulator boots, iOS's notification service can be stuck for 10 minutes or more; `bin/ios-check`'s `reminders_ring` waits for it (up to 20) and says so.
- **Another default server:** release builds start on our server unless someone picks another at sign-in. To start yours elsewhere, change `productionURL` in `core/Sources/WxCore/ServerChoice.swift` (the Mac and iPhone apps) and `DEFAULT_SERVER` in `extension/auth.js` (the Chrome extension).
- **Your data is separate.** A different bundle ID is a different app to the system: it has its own app group container, and on iPhone its own app data. Signing in again is all it takes; the server data is the same.

## More ways in

- **Share sheet:** share a page, link or text to Wxnderlist on iPhone or Mac and pick the list (it's added when the app next runs). On the Mac, Services ▸ Add to Wxnderlist works on any selection too.
- **Shortcuts and Siri:** "Add a to-do in Wxnderlist" on Mac and iPhone. **Spotlight** finds open to-dos. **Widgets** (iPhone and Mac): Today with a box to complete each to-do, Lock Screen sizes, Add a To-Do, and a Control Center button.
- **Calendar:** `wx calendar-url` (or Settings ▸ Notifications on the web, Subscribe in Calendar in the apps) gives a private `.ics` feed of to-dos with due dates.
- **Mail:** `wx mail-url` gives a private URL that turns an email into a to-do: `curl -H 'content-type: message/rfc822' --data-binary @message.eml <url>`, or point an inbound-mail webhook at it.
- **Browser:** `extension/` is a Manifest V3 extension (load unpacked); see its README.
- **From other apps:** `wx import todoist *.csv`, `wx import ticktick backup.csv`, `wx import things export.json`, `wx import-wunderlist backup.json`, the upload in web Settings, or File ▸ Import on the Mac. File ▸ Import from Reminders brings in Apple Reminders.
- **Sign in with Apple** in the iPhone and Mac apps.
- **iPad:** lists, to-dos and the open to-do side by side (`PadPanes` in WxCore has the widths). `WX_SIMULATOR="Wx Test iPad" bin/ios-touch PadTests` checks them.
- **Duplicate a list** from any list menu or `wx list duplicate`.

## Tests

```bash
make test                                            # the server's and the Swift package's tests
WX_SERVER_URL=http://localhost:4000 make test-core   # the Swift tests, with the end-to-end ones
make converge ARGS="--runs 200 --users 3 --devices 2 --steps 120"   # the convergence harness (below)
```

**Known advisories.** `bin/osv-check` asks [OSV.dev](https://osv.dev) about every version pinned in the lock files (Hex, the Automerge NIF's crates, npm, Swift) and prints any advisory with its fixed version. It sends only package names and versions. Erlang/OTP, Elixir and the Docker base image aren't in the lock files, so check those by hand.

**Security review.** `bin/security-review` has language models read the code, one area at a time (`bin/security-reviews/*.md` says what each looks for), and writes what they suspect to `~/.wxnderlist/security-reviews/`. It needs [opencode](https://opencode.ai) and [Ollama](https://ollama.com), signed in. The code is sent to the model's servers. The model gets a clean copy of `origin/main` and can only read, search and list files in it; on a Mac a sandbox keeps the rest of the home folder shut. A report is a list of suspicions: check each in the code and prove it with a failing test. Nothing found goes in the repository before it's fixed.

The app checks run against a test server of their own: `bin/test-server start` serves the commit you're on (commit first) on a free port it picks, with its own database, so `make server` and your edits on :4000 don't touch a run (`bin/test-server stop` ends it; `bin/test-server url` says where it is). Every checkout and worktree has its own test server, database and output folder (`~/.wxnderlist/test-servers/<folder>/out`, which `bin/test-server out` prints), so runs in different worktrees never share one. The iPhone checks all use one simulator, "Wx Test iPhone" (made the first time, kept booted, so no run pays a new simulator's first boot), and take turns on it (`bin/with-simulator-lock`). `bin/ios-check` runs the iPhone app's scenarios in the simulator (needs the test server, `make ios` and the CLI built). `make mac-check` does the same for the Mac app: each scenario signs in a fresh account, clicks through the snapshot hooks, and checks what the views show (the real checkbox and title) against what the server stored. Both run the app as last built: `make mac` or `make ios` first.

**The iPhone app's unit tests.** `bin/ios-test` runs `ios/WxnderlistTests` inside the app on the shared simulator, with no server: the page editor is built off screen and measured, in seconds. `PageCaretTests` puts the caret at the end of every kind of line (writing, subtask, heading, list, quote), empty and with a letter, and checks it doesn't move when the first letter is typed and sits level with a subtask's box. `PageEditorTests` types on a to-do's page as the keyboard does (each key asks the editor first, as UIKit does; Backspace, the keyboard's bar, `/`), with an offline session whose store is a new file, and checks the lines and where the caret ends up for each editing rule. It also selects across blocks, copies, cuts and pastes (on a pasteboard of its own), and moves and deletes blocks. `bin/ios-touch` keeps a few of the rules, to prove real keys reach them.

**Screens are drawn from state only.** Every client has checks for this ("live equals fresh"):
- each scenario changes things while a screen is open, either on the device or from another device through the CLI or API;
- then it compares the screen with a fresh launch on the same data;
- the comparison uses a Mac window dump, iPhone screenshots or web HTML.

Run them with `make mac-check`, `bin/ios-check state_`, `bin/android-check` and `mix test test/wx_web/state_oracle_test.exs`. See [docs/ui-state.md](ui-state.md) for how it works.

**Rows are a function of state.** A to-do row draws from `TaskRowContent` in WxCore: the to-do, its comments, notes and list, the day, and `TaskRowState(task:pending:)`, which covers the to-dos ticked a moment ago and not yet written (`PendingCompletions`, held by the iPhone's `Session` and the Mac's `AppModel`). Rows keep no state of their own that affects how they look. SwiftUI keeps a row's `@State` when it moves between sections, so a row that kept its own tick could show the wrong one. `CompletionTests` pin down that function, `RowsKeepNoStateTests` fails if the iPhone's `TaskRow` gains such state, and both `complete_then_reopen` scenarios check it end to end. `server/test/wx_web/socket_test.exs` tests the sync socket over real WebSockets.

The convergence harness needs the test server (`bin/test-server start`) running. That server has chats in lists (`LIST_CHAT=on`), and the harness writes in them too; each run says how many times. It signs in fresh users with several devices each, performs seeded random edits (including going offline, moving to-dos between lists, and removing and re-inviting members), lets everyone sync, and checks that every device matches what the server says that user can see. A failure prints the seed to replay; `--trace u1d1` prints one device's sync log.

### A second Mac

A Mac that's always on can take the heavy work, so it isn't on the Mac you work on. It has to log in by itself, never sleep and not lock its screen: the app checks need a screen. `bin/setup-mac` sets it up.

| What | Where | Notes |
|---|---|---|
| The full run | The second Mac | `bin/full-run install`: 05:00 and 17:00, about 40 minutes. Results in `~/.wxnderlist/full-runs/`. Run nothing else with a simulator or Xcode then. |
| Long app checks | The second Mac | In a worktree of their own, with `bin/test-server start`. |
| A self-hosted server | The second Mac | In a clone of its own, so pulling in the checkout doesn't touch it. `brew services start colima` starts Docker at login. See [self-hosting](self-hosting.md). |
| Releases of the apps | The Mac with the signing certificates | `bin/ios-release`, `bin/mac-release`. |
