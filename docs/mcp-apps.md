# MCP Apps: Wxnderlist in the chat

When an assistant reads a list, a to-do or an agent's work queue, the chat can show it as a small view with working checkboxes. It works in Claude and ChatGPT.

MCP Apps is an extension to MCP. It lets a server show its own HTML in the chat, in a sandboxed iframe. Claude supports it on the web, in Claude Desktop and in the iPhone app. Claude Code doesn't draw apps: it reads the tool's text.

The official pages:

- [The standard](https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx) (SEP-1865), and its [repository](https://github.com/modelcontextprotocol/ext-apps)
- [Which apps draw views](https://modelcontextprotocol.io/extensions/client-matrix)
- Claude's pages: [getting started](https://claude.com/docs/connectors/building/mcp-apps/getting-started), [display modes](https://claude.com/docs/connectors/building/mcp-apps/display-modes), [troubleshooting](https://claude.com/docs/connectors/building/mcp-apps/troubleshooting)

## How Wxnderlist does it

`Wx.MCP.Apps` (`server/lib/wx/mcp/apps.ex`) and one page, `server/priv/mcp/app.html` (`ui://wxnderlist/app.html`).

**Negotiation.** The server keeps no MCP sessions. So:
- A client that names the extension in `initialize` gets the extension and `resources` in the server's capabilities, and an `Mcp-Session-Id` header that starts with `wxui.`. Clients send it back on every request. Nothing is stored; the id itself says "this client draws apps".
- A request with per-request capabilities (2026-07-28) that name the extension counts too.
- A client that says in `initialize` that it doesn't draw them gets an id starting `wxno.`, and with it sees the server without them: no `_meta` on tools, no `resources` capability, and `resources/list` is empty. Per-request capabilities without the extension do the same.
- A client that sends back no session id and no per-request capabilities still gets the views. Hosts that don't draw apps ignore `_meta`; this way a host that draws them but doesn't say so (or drops the session id) still shows them.
- `resources/read` answers anyone: the page holds no data. `DELETE /mcp` (ending a session) is 405: there's nothing to end.
- Each `initialize` is logged with the client's name and version and whether it draws apps (`MCP initialize: client=… apps=true`). That shows what a client sends.

**Tools.** `tasks` (a list or smart list), `task` and `work_queue` link to the page. The page calls `task`, `update_task` and `update_subtask` through the host, with their default visibility (model and app).

`open` shows all of Wxnderlist: every list in the person's order beside the to-dos of one of them, Today first. It links to the same page at an address of its own, `ui://wxnderlist/home.html`, because how a page opens is set once per page: this one asks to open beside the chat (`preferredDisplayMode: "fullscreen"`). Clients that don't draw views aren't offered `open`, and `wx mcp` doesn't have it.

**Opening it.** People ask for it in a chat: "Open Wxnderlist" in Claude, or "@" and the connector's name in ChatGPT. It opens beside the conversation where the assistant has a side panel ([Claude's display modes](https://claude.com/docs/connectors/building/mcp-apps/display-modes)).

`open` also has `_meta["openai/ui"].entrypoints: [{"type": "thread"}]`. In [OpenAI's MCP extensions](https://github.com/openai/mcp-extensions/blob/main/docs/spec.md) that lets a person open it as a tab in a conversation without asking. ChatGPT on the web doesn't offer the tab for a connector added by its address. Claude's docs name only the `global` type, which lists an app in the assistant's own sidebar ([entry points](https://claude.com/docs/connectors/building/mcp-apps/entry-points)). Wxnderlist doesn't use it.

**The page** draws from the tool result:
- `tasks`: the list's title, open and done counts, and its to-dos. A checkbox completes or reopens one (`update_task`). Pages, links and files in the list show with an icon. A title opens the to-do in the same view, with a way back.
- `task`: a checkbox and a star, list, due date, repeat, assignee, agent status, subtasks with progress (each tickable, `update_subtask`), the page, links (opened through the host), files and the last three comments.
- `work_queue`: each waiting to-do with its list and the reason or comment, and each waiting chat message with its list and who wrote it.
- `open`: the smart lists and lists with their counts, and the open one's to-dos (up to 200). A list has a field to add a to-do (`add_task`). From Today, Tomorrow and Starred it goes in the Inbox with that day or a star. It asks for everything again when you come back to it, when its result is more than a minute old (a chat opened again later), and with the ↻ button. When the host gives it no result, it asks for one itself.

It also:
- Looks as Wx does for the person: their theme's colours and font, from `_meta.wxTheme` on the tool result (`Wx.MCP.Apps.theme/1`). It follows the chat's light or dark mode, unless they set Wx to always use one. When an agent asks, it's the agent's person's theme. Until the result arrives it uses the host's colours and font. Safe area and container size come from the host. The view reports its height.
- Declares `inline` and `fullscreen` and shows "Expand" when the host offers the side panel.
- Ticks at once and redraws from the server's answer; a failed write puts it back and shows the server's message.
- After each change, tells Claude what the person changed (`ui/update-model-context`), so Claude knows what the list looks like now.

**Safety.**
- The page is self-contained: inline script and style, no URLs, no network calls. A test checks it. It sets no `csp`, so the host's strictest default applies.
- Text is always set as text, never as HTML.
- Writes go through `tools/call`, so the server checks them like any MCP call. On a read-only connection the server refuses them, and the page (served with `data-read-only`) draws checkboxes that don't work and says why. Hosts without `serverTools` get the same.

## Tests

- `server/test/wx_web/mcp_apps_test.exs`: negotiation with and without the extension, by session id and per request, batches, `resources/list` and `resources/read`, the tools' `_meta`, the page having no outside URLs, a read-only URL, and `DELETE`.
- `server/test/wx/agent_work_test.exs`: the work queue's view.
- `tools/mcp-apps-host`: a headless host built on the official `AppBridge` from `@modelcontextprotocol/ext-apps`. It loads `app.html` in Chromium, sends a `tasks` result, ticks a to-do, opens one, ticks a subtask, goes back, and expands. It checks the exact `tools/call` arguments, the model-context update, the size reports, and that there are no errors. It also checks a read-only URL, a host without `serverTools`, and `open`: wide, narrow, with an old result and with none. Run it with `cd tools/mcp-apps-host && npm install && npm run check` (set `CHROME=` to a Chromium if Playwright's isn't installed). Screenshots go to `tools/mcp-apps-host/out/`.

The ext-apps repo's own `basic-host` example doesn't send the extension in `initialize`, so against this server it shows no views.

## Trying it in Claude

1. Copy the MCP URL from Settings ▸ Agents (Mac, iPhone or web). Claude’s hosted connector needs a publicly reachable server.
2. Add a custom connector in Claude, paste the URL and choose OAuth. Sign in to Wxnderlist, [choose how to connect](mcp-oauth.md) and review the permissions. For an agent, pick a folder containing a list to test.
3. In a chat with the connector on, ask "Show me my Groceries list in Wxnderlist". The list shows in the chat. If Claude asks to display the app, allow it.
4. Tick a to-do, open one, tick a subtask. The apps update live. Ask Claude what changed: it knows.
5. In Claude Desktop, Help ▸ Troubleshooting ▸ Enable Developer Mode, then Cmd-Option-I, inspects the view's iframe.

If nothing shows, look for `MCP initialize: … apps=false` in the server log: the client said it doesn't draw views (`Wx.MCP.Apps.supported?/1`).

## What the views don't do

- Views stay in the conversation until someone presses Expand, except `open`.
- `search` and `lists` have no view.
- The list view doesn't add or reorder to-dos, and doesn't show other people's changes until it's drawn again (`open` adds, and asks again).
- From MCP 2026-07-28, the server reads per-request capabilities only. It doesn't have `server/discover`.
