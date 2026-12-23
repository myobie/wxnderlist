# Android

WxCore builds for Android with [Skip](https://skip.dev) in its native mode: the same Swift as the Mac and iPhone, compiled for Android. Its tests pass on an Android emulator. There is no Android app yet.

## Building

```
bin/android deps   # SQLite and Automerge's Rust core for Android, into core/.build-android
bin/android core   # WxCore, wx and converge for Android
bin/android test   # WxCore's tests on the running emulator or phone
```

It needs:

- Skip, with its Swift SDK for Android (`brew install skip`, then `skip android sdk install`). The SDK carries the Android NDK the other steps use.
- Android Studio's SDK, for the emulator and `adb`.
- rustup with the Android targets (`brew install rustup`, then `rustup toolchain install stable --target aarch64-linux-android --target x86_64-linux-android`).

To start an emulator without a window: `~/Library/Android/sdk/emulator/emulator -avd <name> -no-window -no-audio &`.

## What's different on Android

- **SQLite.** Android has no SQLite for native code, so `bin/android deps` builds it from sqlite.org's source (pinned, with its hash checked) with the options GRDB uses: FTS5, snapshots and column metadata. Swift's C importer doesn't read `CPATH`, so `bin/android` passes the paths as `-Xcc -I` and `-Xlinker -L`.
- **Automerge (pages).** The vendored copy in `core/Vendor/automerge-swift`, as on Linux (docs/linux.md), with its Rust core built by `cargo` for each Android architecture. `Package.swift` picks it when `WX_ANDROID` (set by `bin/android`) or Skip's `SKIP_BRIDGE` is set.
- **Foundation** is swift-corelibs-foundation, as on Linux, with a few more gaps:
  - no `ListFormatter`: `joinedList` writes "a, b and c" in English;
  - no `POSIXErrorCode`: use `POSIXError.Code`;
  - `uname` comes from the `Android` module;
  - an `NSError` in `NSURLErrorDomain` isn't bridged to `URLError`, so `withoutAddress` turns it into one itself.
- **The tests** find the repository through `Fixtures.repo`: `WX_REPO` when it's set, otherwise beside the test files. `bin/android test` copies what they read (`fixtures/`, `apple/`, one iPhone source file, the web's icons) to the device and sets `WX_REPO`.
