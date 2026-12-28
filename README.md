# Wxnderlist

A list app for you and the people you share lists with. There are apps for the iPhone, iPad, Mac and Android, a web app, a command line (`wx`), and agents: your AI assistant can be a member of a list, pick up to-dos and comment.

Wxnderlist is in beta: it works, but expect some bugs and changes.

Wxnderlist is free, open source, and run by volunteers. Use it at https://wxnderlist.app or self-host your own server.

## Install

- **iPhone and iPad:** on the App Store, https://apps.apple.com/app/wxnderlist/id6844573358. The beta, with new versions sooner: https://wxnderlist.app/beta.
- **Android:** the beta, for Android 9 or later: https://wxnderlist.app/android. It tells you when there's a new version.
- **Mac:** get the beta at https://wxnderlist.app. Drag Wxnderlist to Applications and open it; it updates itself.
- **Web:** nothing to install. Open https://app.wxnderlist.app.
- **Command line (`wx`):** in the Mac app, choose Wxnderlist ▸ Install Command Line Tool… and run the command it shows. `wx` then updates with the app. Then sign in: `wx login -p me --server default --email you@example.com`.
- **`wx` on Linux** (Ubuntu 22.04, Debian 12, Fedora 36 or newer), for x86_64; on ARM, write `arm64` instead:

  ```
  curl -LO https://github.com/myobie/wxnderlist/releases/latest/download/wx-linux-x86_64.tar.gz
  tar -xzf wx-linux-x86_64.tar.gz wx
  sudo install wx /usr/local/bin/wx
  ```

Without the Mac app, `make install-wx` builds `wx` from a checkout. To build the apps too, see [docs/developing.md](docs/developing.md).

## Use it with your AI assistant

Claude, ChatGPT and other assistants can read and change your lists. Add this address to yours as a connector (a remote MCP server), then sign in:

```
https://app.wxnderlist.app/mcp
```

You choose whether it acts as you or as an agent with its own name, and what it may do. See [docs/mcp-oauth.md](docs/mcp-oauth.md).

## Self-hosting

Run your own server on Linux or a Mac, with Docker: `bin/self-host setup`. The guide is [docs/self-hosting.md](docs/self-hosting.md). `bin/self-host status` shows your server's address and how to connect the apps.

## What's where

| Folder | What's in it |
|---|---|
| `server/` | The server and the web app: Elixir, Phoenix and LiveView, with Postgres. |
| `core/` | The Swift code the apps share (storage, sync, dates, quick add) and the `wx` command line. |
| `mac/` | The Mac app, in AppKit. |
| `ios/` | The iPhone and iPad app, in SwiftUI. |
| `extension/`, `safari-extension/` | "Add to Wxnderlist" for Chrome and Safari. |
| `fixtures/` | Test cases the Swift and Elixir code both have to pass. |
| `site/` | The website. |
| `docs/` | How it works. |
| `bin/` | Scripts for setting up, testing and releasing. |

Good places to start reading:

- [How it's built](docs/architecture.md), and how sync works
- [What it does](docs/features.md), and where
- [What protects people's data](docs/security.md)
- [Your Claude as a member of a list](docs/your-claude.md)
- [Building and testing it](docs/developing.md)

## Our opinions

- **The apps work offline.** Everything is on your device. Changes are sent when there's a connection.
- **Screens are drawn from state only.** A screen that has been open all day looks exactly like one just opened. Our tests compare the two ([docs/ui-state.md](docs/ui-state.md)).
- **The server stays simple.** It stores things, checks who may see them, and says what changed. The apps do the merging ([docs/architecture.md](docs/architecture.md)).
- **Changes arrive by themselves.** The server tells the apps when something changes, so they don't have to keep asking.
- **Almost everything has a limit,** and the limits are written down ([docs/limits.md](docs/limits.md)).
- **You can run all of it yourself.** No feature needs our server.
- **A test that fails gets fixed or deleted.** We don't run it again and hope.

## Contributing

This project's source is open; however, it is not open contribution. You can email feedback and/or feature requests to support@wxnderlist.app. You can also fork and change it however you like. MIT FTW.

## License

MIT ([LICENSE](LICENSE)).
