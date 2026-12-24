# Connecting an assistant to Wxnderlist

Copy the public URL from **Settings ▸ Agents ▸ Connect App** (with the steps for Claude, ChatGPT and other apps). Add it to the assistant as a remote MCP server with OAuth. Sign in using the usual Wxnderlist page. Check your account and the destination host before approving. The app supplies its own name. Use **Not you?** to sign in with another account.

The page asks how it should connect:

* **As me** starts selected: “It sees what you see. What it sends is from you, and says ‘via’ its name.” It can read everything you can, including private lists and your Inbox. Activity says “Ann via Claude”, for example.
* **As an agent**: “A member with its own name. People can mention it and send it work.” It always makes a new agent. Tick shared folders to add it as an editor; share lists with it later.
* One **Name** field, under the choice, for both: what the connection is called in your settings (As me), or the new agent's name (As an agent).
* **Signing in again as an agent you already have** is a separate screen, “Sign in as <Name>”: the app names the agent (`agent_hint`, as `wx login --agent <name>` does on its own page), and if it's one of yours, the page says what it signs in as and where, “Nothing new is made”, and asks only for permissions. It needs no name. A name that matches none of your agents opens the normal page on As an agent with that name filled in.

A chat app can't name an agent, so in a chat **As an agent** makes a new one; an agent you made in Settings signs in with `wx` (its **Setup prompt**).

The assistant is told to ask for all three permissions (Claude asks for exactly what the server's 401 names), so you can allow Sharing here. It starts unticked.

The permissions apply to either choice. A connection can only use permissions its member already has.

| Permission | What it allows |
| --- | --- |
| Read · `wx:read` | Read lists, tasks, files, pages, activity, invitations and the agent's work queue; as me, also your settings. Always included. |
| Write · `wx:write` | Add, edit and delete content, manage reminders, upload files, claim work and create lists or folders; as me, also change your settings. Includes Read. |
| Sharing · `wx:share` | Manage invitations, members and roles. Creating a list for someone else or moving a list into or out of a shared folder requires both Write and Sharing. |

## Your settings (As me only)

A connection acting as you can read and change your settings, so you can ask it to ("use the Mint theme", "hide the Completed list", "stop emailing me about comments"). An agent's connection never can: it doesn't see these tools, and calling them is refused.

* `settings` (Read) answers with every setting's value now (never-changed ones are the defaults; true/false ones as booleans), and the description tells the assistant what each means and allows.
* `update_settings` (Write) changes the ones given, all or none. It's only offered with Write: a read-only connection doesn't list it, and calling it anyway gets a 403 asking for Write, like any write.

The settings are the ones you pick in Settings (the keys and values of `fixtures/settings.json`): `theme` (the eight built-in themes; choosing one keeps the font on screen, as in the apps), `appearance`, `font`, `smart_list.today|tomorrow|starred|assigned|all|completed` (show, auto or hide), `new_todo_position`, `smart_dates`, `sounds`, `badge`, `start_week`, `email_notifications` and `notify_reminders|comments|activity`. `time_zone` is read only (the apps write it from the device). Internal and retired keys (`activity_read_at`, `background_photo`, `background`, `detail_style`, `new_lists_mixed`) aren't there, nor is anything about your account (name, emails, sign-in, devices, connections, agents, deleting it).

Changes go through `PUT /settings` like an app's, so the server checks the same values, the rows sync the normal way (your user is bumped) and your other devices update live. `wx mcp` doesn't have these tools (they're not in `fixtures/mcp_tools.json`). `Wx.MCP.Settings` has them; `Wx.MCP.Scopes` maps `settings` to Read and `update_settings` to Write.

## Changing access or reconnecting

Open **Settings ▸ Agents**: apps you connected are listed under **Apps acting as you**, with access to your whole account (Access: read and write or read only; Disconnect App); what's signed in as an agent is under **Sign-in methods** on that agent's page, each with Disconnect. Web, Mac and iPhone show the same. You can remove Write or Sharing separately. The change applies to the next request, including requests made with an existing token. To remove Read, disconnect the app. Disconnecting invalidates access and refresh tokens and keeps the member, assignments, folder access and other connections.

To add a permission, sign in again from the assistant. For the same client ID and identity, choose **Keep existing connections** or select the connection to replace. Match its date and six-character reference to Settings. Review the permission boxes before approving. If a client registers a new ID, the connection will be separate. Verify it works before disconnecting the old one.

A new agent, additional folder memberships and replacement of a connection take effect together when the client exchanges the authorization code. Closing the browser before exchange leaves the existing setup intact.

## Server setup

Set `PUBLIC_URL` to the stable public HTTPS origin, for example `https://wx.example.org`. It defaults to the origin configured by `PHX_HOST`, `PHX_SCHEME` and `PHX_URL_PORT`. The origin is the OAuth issuer and the exact URL ending in `/mcp` is the resource. Changing the origin invalidates outstanding authorizations. Route `/mcp`, `/.well-known/*`, `/oauth/*` and the normal Wx sign-in pages to the server.

The server publishes protected resource metadata at `/.well-known/oauth-protected-resource/mcp` and `/.well-known/oauth-protected-resource`. The authorization server metadata at `/.well-known/oauth-authorization-server` lists the endpoints. Clients register dynamically at `/oauth/register`. With `MCP_CLIENT_DOCUMENTS=on` the server also accepts an HTTPS client ID metadata document and says so (off, such a client ID is refused and nothing is fetched; connections made while it was on keep working). It's off by default: Claude uses the document whenever it's advertised, and sign-in fails if the server can't fetch it. To try it on a test server: turn it on, open `/oauth/authorize` with Claude's client ID and check that it reaches the sign-in page.

The authorization code is single-use, valid for five minutes and bound to the client, redirect URI, resource and S256 PKCE challenge. Access tokens last an hour. Every connection receives a rotating refresh token (its grant has `offline_access` whether or not the app asked for it: the challenge doesn't name it, as the MCP spec says, and some apps ask only for the challenge's scopes), which expires after 90 days of inactivity. Using the same refresh token again within a minute is a retry (its answer got lost) and gets the same tokens as the first time, so there's only ever one set in use; later than that, it disconnects the entire grant. Scopes named in a refresh are ignored: the answer says what the connection has now, so removing a permission in Settings never breaks it. The MCP endpoint returns a challenge with HTTP 401 for sign-in and HTTP 403 for missing permissions. It checks every call in a batch before executing any of them.

## Checking your server with an assistant

The server must be reachable over public HTTPS. With test accounts, in Claude or ChatGPT:

1. Connect as yourself, uncheck Write and open a list in the chat. Edits should be unavailable. Sign in again to allow Write, make a change, and see who it's from in another member's account.
2. Connect as an agent with one shared folder. It should see its assigned work, and not an unshared list.
3. Remove Write in Settings and try another edit. Disconnect it, and the assistant should ask you to sign in.

## Older connector URLs

Servers once issued long secret URLs (`/mcp/<secret>`), each acting as one agent. `MCP_LEGACY` says what happens to them:

| Value | What it does |
|---|---|
| `off` (the default) | Every link answers HTTP 401 with the public URL. |
| `read` | Existing links work, with their original permissions. New ones aren't made. |

They show in Settings ▸ Agents as **Legacy link**, with when each was last used. To replace one, connect the assistant again with the public URL. With `off`, `Wx.McpUrls.purge_retired_links()` in the release console deletes their hashes for good. Calendar and mail links are separate.

Device tokens and the local `wx mcp` command don't use any of this.
