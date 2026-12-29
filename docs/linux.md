# The Swift package on Linux

`wx` (with `wx mcp`), `converge` and WxCore build and run on Linux, pages included, and the Swift tests pass there.

## Building

```
bin/linux build    # wx, converge and the tests (release builds of wx and converge)
bin/linux test     # the Swift tests on Linux
bin/linux shell    # a shell in the same container
```

`bin/linux` runs in a container from the official `swift` image (Apple's `container` on the Mac). The whole repo is mounted, so the tests find `fixtures/` beside `core/`. Builds go in `core/.build-linux`, never mixing with the Mac's `core/.build`. On a Linux machine itself, `LINUX_NATIVE=1 bin/linux build` runs the same steps without a container (it needs Swift, `cargo` and `libsqlite3-dev`).

## Downloads

`bin/linux-release` makes a tarball for x86_64 and one for arm64, with `SHA256SUMS`, in `core/.release-linux/files`. It builds the last commit, on Ubuntu 22.04, with Swift's libraries, SQLite and Automerge inside `wx`, so the result needs only glibc 2.35 or newer. Each one is unpacked and started on plain Ubuntu, Debian and Fedora. `bin/linux-release --publish` then puts them on a GitHub release; it refuses a commit that isn't on `main`. `wx` on Linux doesn't update itself: download the new one over it.

## What's different on Linux

All behind `#if`, so the Mac and iPhone builds aren't affected.

- **Automerge (pages).** automerge-swift ships its Rust core only as an Apple framework. On Linux `Package.swift` uses the copy in `core/Vendor/automerge-swift` (0.7.2, with no framework and without `_AutomergeLinux.swift`, an `#error` that only says Linux isn't offered as a download), and links the Rust core that `bin/linux` builds with `cargo` (`libuniffi_automerge.a`, about 40 seconds the first time). When automerge-swift changes upstream, copy its `Sources`, `AutomergeUniffi` and `rust` folders again.
- **The WebSocket.** On Linux the connection is SwiftNIO's, because URLSession's WebSocket there sometimes loses a reply (websocket-kit, `NIOWebSocketConnector`; `defaultWebSocketConnector()` picks per platform). Its socket is handed over in the upgrade callback, which can come just after the connect future succeeds, so the connector waits for the socket itself.
- **Networking imports.** `URLSession` and `URLRequest` live in `FoundationNetworking` on Linux.
- **Off on Linux:** the share-sheet inbox and widgets (no app group: `SharedInbox.groupContainer` is nil), and Spotlight. With no `NSDataDetector`, `TextLinks.find` finds web and mail addresses only (no street addresses, phone numbers or flights).
- **Small stand-ins:** "5 minutes ago" built by hand in English (no `RelativeDateTimeFormatter`); `String(localized:)` is the English as written; `lineBufferStandardOutput()` (Swift 6 refuses glibc's global `stdout`); `wx mcp` reads its input a line at a time on a thread (no `FileHandle.bytes`).
