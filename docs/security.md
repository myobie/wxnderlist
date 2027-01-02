# Security

How people's data is protected. The connection to the server is encrypted when it's served over HTTPS. The data isn't end-to-end encrypted: whoever runs the server can read what's on it. To keep it on a machine of your own, [run your own server](self-hosting.md).

## Signing in

- There are no passwords: people sign in with email codes, sign-in links or Apple.
- On a self-hosted server (`SELF_HOSTED=on`, set by `compose.yaml`) only an admin makes accounts, and there's no Sign in with Apple and no guests. See [People on a self-hosted server](#people-on-a-self-hosted-server).
- Email codes come from a cryptographic random source. After 20 wrong codes for an address in a day, no code works for it until the day has passed. Its sign-in emails then have only the link, which can't be guessed, so nobody can lock someone else out. An address can be asked for five emails in ten minutes; after that it still gets a new one whenever the last one has stopped working.
- Links in emails (sign in, add an email) and invite links do nothing when opened: the page has a button, which sends that page's forgery token. So a mail scanner that opens links changes nothing, and another site can't sign a browser in or join someone to a list. Adding an email also needs you signed in as the account that asked.
- An invitation emailed to an address with no account makes that account when its page's button is pressed (signed out): the email shows the address is theirs, as a sign-in link does. It works once, for 30 days, only while nobody has that address, and never on a self-hosted server. An address that has an account by then signs in as usual.
- On an iPhone, iPad or Mac, a sign-in link's page first offers to open the app. The app gets a ticket, not the link's own token: it's signed, can be used once, expires after five minutes, and ends when the link is used either way. Making it writes nothing, so opening the page still changes nothing. The app shows the server and the email and asks before it signs in, and before it switches accounts.
- Another app on the device could register the same kind of link (`wxnderlist://`) and get the ticket. It would have to use it before you do, within the five minutes, and you'd get the email about a new device.
- Settings ▸ Account ▸ Add a Device shows a QR code and a link, with a code that does the same. They can be used once and expire after 15 minutes; using one ends all three. The QR code is made on the server or in the app, never by another service.
- Asking whose a link is (only its email is said) and signing in with it are [rate limited](limits.md#rate-limits) by network. Links, tickets and codes aren't written to the log.
- Device tokens expire after 90 days unused. Settings lists your devices and revokes any of them.
- Signing in again in the Mac or iPhone app replaces its last sign-in there, which stops working. The app recognises itself by a random id it made, not by anything about the hardware: the iPhone app keeps it in the Keychain (it outlasts deleting the app), the Mac app in its own folder. The id signs nobody in, and only replaces sign-ins of the account being signed in to. A sign-in without one (a browser, an older app, `wx`) stays until it's signed out or expires.
- The session cookie is `Secure`, and HSTS is sent, when the server's address is https (`PHX_SCHEME`).
- Each account has a security log in Settings: sign-ins, new devices, revoked tokens, emails and Apple IDs added or removed, agents, exports. A new device signing in also sends an email, and so does adding or removing an email or Apple ID (a removed address is told too).

## People on a self-hosted server

- `Wx.Accounts.create_user/2` makes every account. With the setting on, it refuses anything that isn't an admin adding someone, the server's command line, or a person making an agent.
- With `compose.yaml`, the server runs as an ordinary user with no extra rights, and can write nowhere but `/tmp`.
- Someone without an account hears the same thing everywhere: "Ask whoever runs this server to add you." Asking for a code looks the same for an address that's here and one that isn't. Only the one that's here gets an email.
- People on the server can tell whether an address is on it, by inviting it to a list. Invitations are [rate limited](limits.md#rate-limits).
- Managing people needs an admin signed in on the web. An app's token, an assistant or an agent can't do it, whoever it acts as. An admin's app can't make a code for another device either, because that code could sign in on the web.
- The server looks up whether someone is an admin again for every action. An agent is never an admin.
- An admin can make a sign-in link for anyone, and so can get into any account. Each link is in that person's security log, and so is being added, signed out, or made an admin or a member. What an admin does is in their own log.

### Signing in with OIDC

A self-hosted server can let people sign in with its own OIDC provider (beta; `Wx.OIDC`; [self-hosting.md](self-hosting.md#signing-in-with-oidc)).

- It uses the authorization code flow with a state, a nonce and, if the provider says it supports it, PKCE. The browser that started has to be the one that comes back, within ten minutes, once.
- The provider's token has to be signed by one of its keys, for this server only, not expired, and from the address in `OIDC_ISSUER`, which has to be https.
- An account is found by the provider's id for the person. The first time it's found by email, only if the provider says the email is verified, or `OIDC_TRUST_EMAIL` is on. Then the two are linked.
- An admin's account is never found by email. An admin links the provider in Settings, signed in.
- If the provider gives an email to someone else, they don't get the account that's linked already.
- A new account is only made for someone in `OIDC_ALLOWED_GROUP`, and is never an admin.
- Linking, unlinking and signing in are in the account's security log. Linking or unlinking in Settings also sends an email.
- Whoever runs the provider can sign in as anyone who's linked to it, so choose one you trust as much as the server.

## Tokens and links

- Device tokens, secret URLs (calendar, mail, old connector URLs) and an assistant's codes and tokens are stored only as SHA-256 hashes. An invite link is stored as a hash and encrypted, so it can be copied again.
- The server stores no other services' tokens, apart from Apple's for Sign in with Apple (below). Mail-in is a webhook, so it never connects to a mailbox.
- Attachment links are signed and short-lived. Upload URLs take exactly the declared size (Content-Length is signed) and last 15 minutes; profile pictures too (10 MB at most). A server that keeps files in a folder answers those addresses itself: each works for one file, and only to upload or only to download. Files are always sent as downloads, never shown as a page, because they come from people and the address is the app's own (`WxWeb.StoredFiles`).
- Files people attach are marked as downloaded on the Mac, so macOS checks them before they open.
- Apple's own sign-in button only shows for our servers. The token it gives carries the name of the server it was asked for, so it doesn't work at another one. Tokens from older apps have no name in them and are still taken.
- Signing in with Apple sends Apple's one-time code along. The server trades it for Apple's refresh token and keeps that encrypted on the account. Deleting the account, or unlinking the Apple ID in the web app's Settings, revokes it at Apple, so the app no longer shows as using that Apple ID (`Wx.AppleTokens`). Accounts that signed in before this have no token to revoke. It needs a Sign in with Apple key (`APPLE_SIGN_IN_KEY`, `APPLE_SIGN_IN_KEY_ID`, `APPLE_TEAM_ID`); without one nothing is kept or revoked.
- A push token is hex only and belongs to one sign-in. Registering it again moves it to the new sign-in, so when someone else signs in on the same phone, the last person's notifications stop there.

## Assistants and agents

- An assistant connects with OAuth ([mcp-oauth.md](mcp-oauth.md)): you sign in, choose "As me" or "As an agent", and allow Write and Sharing separately. Settings ▸ Agents shows each connection, and removing a permission or disconnecting it works at once. Access tokens last an hour.
- An assistant's refresh token works once. If it's sent again within a minute (the answer got lost), it gets the same tokens as before, so a stolen copy never gets tokens of its own. After that minute, the connection ends.
- The server fetches an assistant's published client document only with `MCP_CLIENT_DOCUMENTS=on`.
- `wx` signs in as an agent when its owner allows it on a web page that shows the same code ([your-claude.md](your-claude.md)). Its token is never printed or shown, and it can only be an agent, never you. A code is 8 random letters, works once and lasts 15 minutes; opening codes is rate limited. The page says when `wx` asked, and warns when that was from another network than the browser's (it may be someone else's request, sent to you). For this the server keeps a keyed hash of the network with the request, and deletes both the next night.
- An agent can't add an email, link an Apple ID or make a code for another device.
- An agent can be on a list or shared folder only while its person is, with no more access than they have. When someone leaves or is removed, their agents go too. One exception: an agent can make a list for someone else it shares a list with, and stays on it as an editor.
- Connector URLs from before OAuth work only where the server keeps them on (`MCP_LEGACY=read`); they're off by default. Each acts as one agent, only in the lists it's in, never as you. Disconnect one in Settings ▸ Agents.

## Sharing

- Every read and write checks the person's role (`Wx.Permissions`). A list you can't see answers like one that doesn't exist.
- Removing someone from a list or shared folder turns its invite link off: they may have it, and could join again. Making an owner or admin something less does too. A manager can then make a new link. The link stays when someone leaves, an invitation is cancelled or an agent is removed. A link also stops when whoever made it no longer manages the list or folder.
- Anyone who can edit in a shared folder can take a list out of it. The list is then theirs, and everyone else in the folder loses it ([architecture.md](architecture.md#sharing-rules)). Make someone a commenter or viewer if they shouldn't be able to.
- Inviting someone shows only the address you typed until they accept, even if their account has another main email.
- You can block a person, and report an invitation, a comment or a person ([features.md](features.md#report-and-block)).
- Every to-do and list has a history (who changed what, when) with restore. What was done to a to-do while it was in a list you can't see isn't shown to you. It's deleted with the data it describes.

## Limits

Sign-ins, invitations, comments, uploads and more are [rate limited](limits.md#rate-limits), and there's a limit on how much of everything there can be.

## Deleting

Deleted things are hidden at once and can be deleted permanently later ([deleted-at-sweeping.md](deleted-at-sweeping.md)). Until then they're in the Trash, for the people who could see them before; a deleted list or folder only for its owner. Only an owner can delete for good, and assistants can't.

## The project's own systems

Tests run on a developer's machine, not in CI. Nothing in the repository's automation holds credentials for the app, its data or its servers. Cloudflare Pages pulls the repository itself to publish `site/`.

## In the code

Older migrations mention encrypted lists. They were removed before anyone used them, and `20261206000000_remove_encrypted_lists` refuses to run on a database that still has one.
