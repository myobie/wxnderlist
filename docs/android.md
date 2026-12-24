# Android

The Android app is SwiftUI that [Skip](https://skip.dev) draws with Compose, on WxCore compiled for Android (Skip's native mode): the same Swift as the Mac and iPhone. WxCore's tests pass on an Android emulator. The app signs in with an email code, a sign-in link, a code from Add a Device, or without an account (Keep Your Lists adds an email later); opens `wxnderlist://` and `wx://` links to to-dos; shows the Inbox, smart lists, lists and folders; a list's to-dos, grouped and sorted; a to-do's details, page, subtasks and comments; invitations (accept, decline, report or block), sharing lists and shared folders from WxCore's SharingSheet (roles, invite as a role, stop sharing, leave), files on a to-do (attach, open), who's here (people on a shared list, rows others have open), reordering (where the iPhone allows it), the sidebar's shared mark (WxCore ShareMark; one person here, two in the other apps), the + menu's New Shared Folder, Sort Lists A–Z and Join with Invite Link…, Move Up and Move Down in a subtask's, link's or file's menu on the page (WxCore PageText.step), Link an Item… and the items linked to a to-do under its page (open, Unlink, "Linked from …"), who created and who completed a to-do, Repeat ▸ Custom… (every N days, weeks, months or years, and a week's days), Turn Into Page and Turn Into To-Do, Copy Page as Markdown, editing your own comment, a page link's menu (Open, Copy Address, Edit Address…, Rename…), link previews (WxCore LinkPreviews: a link on a page shows its page's picture and title; a link item's row its picture), photos on a page drawn as tiles (other files are a row with their size), a file's Save to… (Android's Save dialog, one file at a time), profile pictures (Settings ▸ Change Picture; people's pictures wherever their initials were), the theme's completion sound (WxCore synthesizes it; a WAV file played by Android's MediaPlayer), who a row is assigned to (a person's initials, an agent's colour, and its Waiting or Working), new comments on rows ("2 comments, 1 new", read when the to-do opens), @mentions in comments (the people an "@…" at the end could be, to tap), Remind Me, as on the iPhone, and its notification (Reminders.swift works out every future reminder as the iPhone does; ReminderAlarms.kt keeps Android's alarms the same, shows the to-do's title and list when one goes off, opens the to-do from it, and sets them again after a restart; setting a reminder asks to show notifications; the alarm is exact only if the app is allowed Alarms & reminders in Android's settings, otherwise Android picks a moment within a few minutes after), Settings ▸ Agents (add one, its colour, whose work it takes, its folders, its setup prompt or a token, delete it), a Today widget, which its settings set to Tomorrow, a smart list or a list, as editing the iPhone's does (WidgetSetup.kt; TodayWidget.kt draws WxCore's WidgetSnapshot, which the app writes a second after changes settle, as the iPhone's: what's due by today, overdue in the theme's danger colour; drawn in the account's theme, which switches with the phone's dark mode by itself from Android 12; a row opens its to-do, over whatever is showing, and its circle completes it: with the app open as a tick there, otherwise through WxCore's WidgetActions as the iPhone's widget, which the app applies when it next opens), Android's share menu (text or a link shared from another app goes to the top of the Inbox, through WxCore's SharedInbox as on the iPhone; Main.kt turns the share into a `wxnderlist://share` link, and the one screen is `singleTask`, so a share reaches the running app), Import (from other apps or a backup), Download Backup (saved where you choose) and Send Diagnostic Report, filter pills (tags, or kinds of item), giving a to-do to someone, history (restore a change, or a list to a moment), search, tags, activity, Settings and devices (add one, sign one out); and syncs, with live updates. It isn't offered anywhere yet.

## Building

```
bin/android deps   # SQLite and Automerge's Rust core for Android, into core/.build-android
bin/android core   # WxCore, wx and converge for Android
bin/android test   # WxCore's tests on the running emulator or phone
WX_SERVER_URL=http://10.0.2.2:<port> bin/android test   # and the integration tests, against a test server
                                                         # started with S3_PUBLIC_HOST=10.0.2.2
bin/android build  # the app's debug APK
bin/android run    # build, install on the running emulator or phone, open
bin/android-check  # the app's "live equals fresh" checks (docs/ui-state.md), with a test server
```

The app is `android/`: `Sources/WxnderlistApp` (the screens and the signed-in session), `Android/` (Skip's Gradle project), `Skip.env` (its id is a placeholder, as in `Signing.xcconfig`).

The emulator reaches the Mac at 10.0.2.2. The tests run as Android's shell user, which `adb reverse` doesn't reach, so they use that address; the server signs file addresses for it with `S3_PUBLIC_HOST=10.0.2.2 bin/test-server start`.

To try it against a test server on the same Mac: `bin/test-server start`, then `adb reverse tcp:<port> tcp:<port>` and `http://localhost:<port>` as the server on the sign-in screen; for files, start that server without `S3_PUBLIC_HOST` and `adb reverse tcp:3900 tcp:3900` too, so the app reaches storage at the address the server signs. A development server fills in the code.

It needs:

- Skip, with its Swift SDK for Android (`brew install skip`, then `skip android sdk install`). The SDK carries the Android NDK the other steps use.
- Android Studio's SDK, for the emulator and `adb`.
- rustup with the Android targets (`brew install rustup`, then `rustup toolchain install stable --target aarch64-linux-android --target x86_64-linux-android`).

To start an emulator without a window: `~/Library/Android/sdk/emulator/emulator -avd <name> -no-window -no-audio &`.

## What's different on Android

- **SQLite.** Android has no SQLite for native code, so `bin/android deps` builds it from sqlite.org's source (pinned, with its hash checked) with the options GRDB uses: FTS5, snapshots and column metadata. Swift's C importer doesn't read `CPATH`, and Skip's Gradle build runs its steps in SwiftPM's sandbox, so `bin/android deps` gives the Swift Android SDK both folders as its own search paths (`swift sdk configure`, a setting for this user; the last checkout to run it is the one it names).
- **Automerge (pages).** The vendored copy in `core/Vendor/automerge-swift`, as on Linux (docs/linux.md), with its Rust core built by `cargo` for each Android architecture. `Package.swift` picks it when `WX_ANDROID` (set by `bin/android`) or Skip's `SKIP_BRIDGE` is set.
- **Foundation** is swift-corelibs-foundation, as on Linux, with a few more gaps:
  - no `ListFormatter`: `joinedList` writes "a, b and c" in English;
  - no `POSIXErrorCode`: use `POSIXError.Code`;
  - `uname` comes from the `Android` module;
  - an `NSError` in `NSURLErrorDomain` isn't bridged to `URLError`, so `withoutAddress` turns it into one itself.
- **The WebSocket** is SwiftNIO's (websocket-kit), as on Linux: Android's URLSession is Linux's, and with several sockets open it loses replies and then stops answering. swift-nio-ssl reads Android's certificate folders itself.
- **The tests** find the repository through `Fixtures.repo`: `WX_REPO` when it's set, otherwise beside the test files. `bin/android test` copies what they read (`fixtures/`, `apple/`, one iPhone source file, the web's icons) to the device and sets `WX_REPO`.
- **The icon** is Classic's, drawn from the same shapes as the Apple icons by `bin/gen-app-icons --android`: an adaptive icon of vector drawables (flat: no shading), with a monochrome layer for themed icons, and `ic_launcher.png` for Android before 8.
- **The app icon** stays Classic's: Android changes an app's icon only by turning one launcher entry off and another on, which closes the app and can take it off the Home Screen.
- **The app's screens.** `@State` can't be private (Skip's check), and some SF Symbols have no Android picture (the to-do's box is drawn with shapes; `androidSymbol` picks a near one for the rest).
- **The app's model** is one (`AppModel.shared`). `@State var model = AppModel()` would make a new one each time the root view is made again; SwiftUI keeps the first, but each new one opened its own store, sync engine and socket, and a change applied through another's store never reached the screen.
- **Redrawing.** Skip redraws a view when an observable value it read in its `body` changes, but doesn't see reads made inside a method the body calls. So every view that draws from the session reads `session.version` (it ticks on every store change, live updates included) at the top of its body.
- **Lists of rows.** In a `List`, Skip doesn't draw the rows of a `ForEach` inside another `ForEach`, or a `DisclosureGroup`'s. Rows that nest (folders and their lists, the activity feed's days, events and lines) are one flat array drawn by one `ForEach`. A `Section` with no rows still takes room, even one behind an `if`, so rows that may be missing go into a section that's always there (a list's people, pills and add field; a to-do's linked items, under its page).
- **Pickers.** Skip's document picker and Save dialog (`withDocumentPicker`, `withDocumentExporter`) hang on the button that opens them: on a section whose rows have sheets of their own, the picker stopped opening.
- **The account.** The sign-in token is in Android's Keystore (SkipKeychain: encrypted shared preferences whose key the Keystore holds); the server, email and user id are a file in the app's own folder. A token in that file from an older build moves to the Keystore on launch. Backups are off in the manifest.
- **The theme.** WxCore's `Appearance` gives the colours (the theme's light or dark set); `.themed` puts a screen on `bgBase` and `.themedRow` a row on `bgRaised`. Skip doesn't carry a list's `listRowBackground` down to its rows, so each row sets its own.
- **App and phone facts.** Android has no Info.plist and its kernel's version isn't Android's, so the diagnostic report takes the app's version, Android's version and the phone's model from skip-kit (`AppInfo`, `DeviceInfo`).
- **Reordering.** Skip starts a list's drag with a long press, which a row's menu also takes. So a list's Reorder button draws plain rows with ↑ and ↓ (WxCore `GroupReorder` places the row), with no menus; Done brings the rows back.
- **Who's here.** WxCore's `ListPresence` joins the open list's topic. Screens appear and disappear in either order when one is pushed, so each says what it shows and the session tells presence the last word a moment later. In the background the app is idle.
- **Files.** Fuse doesn't have SwiftUI's `fileImporter`, so Attach a File… uses skip-kit's `withDocumentPicker` (Android's own picker). It gives a copy of the file with its name and type; the app copies it under its real name and WxCore's `attachFile` uploads it. Tapping a file opens its download address. Some packages in skip-kit's graph look for the NDK themselves, so `bin/android` sets `ANDROID_NDK_HOME` to the Swift SDK's.
- **Redrawing the root.** `AppRoot` reads the session and the questions it shows at the top of its body, and gives the signed-in and signed-out screens their own `.id`: without it Compose keeps the old screen's navigation after signing out or switching accounts.

## How it looks next to the iPhone

The screens follow the iPhone's: the same theme colours, the same parts in the same places. Where Android does something its own way, the app does it Android's way:

- **The font** is the phone's own, as the iPhone uses the system font.
- **Text fields** are plain, as on the iPhone (`.textFieldStyle(.plain)` and `tightTextFields()` on the root): no Material outline, and no Material inner padding, so a field's text starts where its row's text does.
- **Icons** are the ones Skip has (Material's). Sending a comment is a paper plane, Android's send icon, where the iPhone draws an up arrow.
- **Back** is the top bar's arrow and Android's back gesture. The iPhone's back button at the bottom isn't drawn.
- **Menus and sheets** are Material's (Skip's `Menu` and `.sheet`), not drawn to look like the iPhone's.
- **Home.** Your name is the title and your picture, at the top, opens Settings, as on the iPhone. Search stays at the top of the screen, where Android puts it, not in a bar at the bottom.
- **A list.** The add field is at the top of the list. Each row has the iPhone's square box, the due date at its right, and a star to tap. Reorder (top bar) moves rows with up and down arrows, not by dragging.
- **A to-do.** Under the title, its due date and who it's for are chips, as on the iPhone. Remind Me and Repeat show once it has a due date. Move to List, History, Copy Link, Turn Into and Delete are in the top bar's ⋯ menu. A page can't be one text view here: its blocks are rows, with Add a subtask, Write on the page, Link an Item… and Attach a File… under them.
- **A page's lists.** Each item of a bulleted, numbered or quoted block is a line of its own with its mark; Return starts the next one.
