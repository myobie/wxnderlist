# Self-hosting: the details

`docker compose` below means what the script uses on that machine: `sudo docker compose` on most Linux machines, and `docker compose` or `docker-compose` on a Mac. The script shows the exact command when it runs one.

- [Setup options](#setup-options)
- [People](#people)
- [The apps, wx and agents](#the-apps-wx-and-agents)
- [HTTPS](#https)
- [Backups](#backups)
- [Restoring](#restoring)
- [Moving to another machine](#moving-to-another-machine)
- [Updating](#updating)
- [Email](#email)
- [Push notifications](#push-notifications)
- [Other settings](#other-settings)
- [When something goes wrong](#when-something-goes-wrong)

## Setup options

| Option | What |
|---|---|
| `--address` | the name or IP address people use, without `http://` or a port |
| `--port`, `--storage-port` | ports on this machine, 4000 and 9000 unless something else uses them |
| `--https tailscale`, `funnel`, `cloudflare` or `off` | how people reach it ([HTTPS](#https)) |
| `--storage-address` | the second name, for `--https cloudflare` |
| `--email` | make this person the server's admin, and print their sign-in link |
| `--yes` | take the suggestions and don't ask |

`localhost` as the address works only for a browser on the same machine.

## People

Nobody can sign up. An admin adds each person, on the web in Settings ▸ **People** or on the server:

| Command | What |
|---|---|
| `bin/self-host people` | who's on the server. Words after it search names and addresses |
| `bin/self-host add ann@example.com --name "Ann"` | adds someone and prints their sign-in link. `--admin` makes them an admin too |
| `bin/self-host sign-in-link ann@example.com` | a new link for someone who's on the server |
| `bin/self-host admin ann@example.com` | lets them manage people |
| `bin/self-host member ann@example.com` | stops that |
| `bin/self-host remove ann@example.com` | deletes their account and their own lists. It can't be undone. It asks first, and `--yes` skips that |

A sign-in link can be used once and expires after two days. Whoever opens it is signed in as that person. There is always at least one admin.

## The apps, wx and agents

`bin/self-host status` prints these with the real address.

- **Web:** open the address. Without email on the server, a sign-in link is the way in.
- **iPhone and Mac:** on the sign-in screen, **Use another server…**, then type the address. Without `http://` or `https://` the app tries https first, and http only for an address on a private network, so type the `http://` when a public name has no https. Then the email address and a code.
- **wx:** `wx login -p me --server <address> --email ann@example.com`. It asks for a code.
- **An agent:** `wx login -p helper --agent Helper --server <address>`. It prints a link that the person opens and allows in a browser signed in to the server.
- **An assistant that connects by URL (MCP):** copy the URL from Settings ▸ Agents on the web. The server must be reachable from the internet over https.

Codes come by email when it's set up. Otherwise the person signs in with a link first, then chooses Settings ▸ Account ▸ **Add a Device**. It shows a QR code and a code, which work for 15 minutes. An address can ask for five codes an hour.

## HTTPS

Changing the address means everyone signs in again on every device. Changes a device hasn't synced are lost then. Tell the person, and let them open their apps first so they sync. `bin/self-host https off` goes back to the address from before.

### Tailscale

`bin/self-host https tailscale` opens the server only to devices on the person's Tailscale network. `https funnel` opens it to the internet.

1. Tailscale must be installed (https://tailscale.com/download) and signed in. `sudo tailscale up` prints a link, and the person opens it and signs in.
2. For `tailscale`, the person turns on HTTPS Certificates at https://login.tailscale.com/admin/dns. Every phone and computer that uses the server needs Tailscale installed, signed in and on.
3. After the person says yes, run `bin/self-host https tailscale --yes` (or `funnel`). It prints two `tailscale serve` (or `tailscale funnel`) commands: one for port 443 to the server, one for 8443 to the files. It runs neither. Run them, or have the person run them (on Linux with `sudo`). The first time, Tailscale can print a link where the person allows it.
4. The script changes `.env`, restarts the server, waits for the https address to answer and prints the status.

If port 443 already leads somewhere else (`tailscale serve status` shows it), the first command replaces it. Ask the person first. Moving away from Tailscale prints the two commands that close it.

### Cloudflare

The person needs a domain on Cloudflare, and two names in it, such as `wx.example.com` and `wx-files.example.com`.

1. In Cloudflare's dashboard (Networking ▸ Tunnels), the person makes a tunnel and runs the install command it shows on the server. It contains a token, so they run it themselves.
2. They add two published applications to the tunnel. The first name goes to `http://localhost:4000` and the second to `http://localhost:9000` (or the ports this server uses).
3. Run `bin/self-host https cloudflare --address wx.example.com --storage-address wx-files.example.com --yes`. Without `--yes`, in a terminal, it shows what to enter and waits.

On Cloudflare's free plan, files can be up to 100 MB.

## Backups

`bin/self-host backup` makes a folder like `backups/wx-2026-01-31-030000` with the database, the files, `.env` and checksums. The server keeps running. `bin/self-host backup /mnt/disk/wx` puts it in another folder. `--keep 14` then deletes the oldest backups in that folder beyond 14. If the backup fails, nothing is deleted and the exit code isn't 0.

Backups hold everyone's data and the server's passwords. Keep them private, and keep a copy on another machine.

`--keep` counts every backup in that folder, also ones made by hand. Put one to keep for good in another folder: `bin/self-host backup /mnt/disk/keep`.

**Every night.** `bin/self-host backup --nightly` makes a backup now. Then it adds a line to cron for 3:00 every night, in the machine's time zone, and shows it. Other lines in cron stay. It keeps 14, or as many as `--keep` says. Run it again to change that. To stop, remove the line with `sudo crontab -e` (`crontab -e` when Docker doesn't need `sudo`).

Where there's no `crontab` command (a Synology), it makes the backup, exits with 1 and prints the command for the machine's own scheduler. Show that to the person. They add it themselves.

`backup.log` has the last night's output. `bin/self-host status` warns when the last backup is more than a week old. The backups belong to whoever owns `.env`.

**On another machine.** Run this there, so nothing on the server can delete the copies. It needs an SSH key that works without a password. In that machine's crontab it copies every night at 4:00:

```
0 4 * * * rsync -a --exclude '*.part' ann@server:wxnderlist/backups/ ~/wx-backups/
```

It never deletes old copies. Check the next day that the newest folder arrived.

**What can still be lost:** everything since the last backup that reached the other machine. The apps aren't a backup. They drop what an older server doesn't have (they ask first, and can export it).

## Restoring

Only on a machine without Wxnderlist. Where there's data or a `.env`, `restore` refuses and changes nothing, also with `--yes`.

1. On the new machine, install Docker, clone the repository and copy the backup's folder over. The version has to be the one the backup was made with, or a newer one.
2. `bin/self-host restore <backup> --https off --address <this machine's address>`. Run it like setup, in the background: it builds the server first.
3. Read its output. It compares every table with the backup and checks every file. Its exit code is 0 only when all of that and the status are right.
4. With the person: sign in (`bin/self-host sign-in-link ann@example.com`), open a shared list from the last few days and look at its newest to-dos and who's on it, and open an attached file.
5. Have the person tell everyone what's coming. When the Mac and iPhone apps connect, they say the server was restored, and sync nothing until each person chooses: export what's on that device, sign out, or keep going. Recommend exporting if they changed something after the backup, then signing out and in again, on every device. The guide says what each choice does ("If the machine breaks"). Older apps don't ask, so those people sign out and in by themselves.
6. Offer nightly backups for this machine.

When it fails, it removes what it made, and it can be run again. If it was killed or the power went, the next command says what to remove. That's for the person to agree to.

To only try a backup, do the same, then `bin/self-host stop`. A copy that sends email can send people their reminders too.

## Moving to another machine

1. Ask the person to have everyone open their apps and let them sync.
2. On the old machine: `bin/self-host stop`, then `bin/self-host backup`. Stopping first means nothing changes after the backup.
3. Restore that backup on the new machine with `--moving`, and do the checks ([Restoring](#restoring)). `--moving` keeps the apps from asking everyone to sign out. Use it only when nothing changed on the old server after that backup.
4. Move the old address to the new machine (the tunnel, the Tailscale name, the IP address). Then run `bin/self-host https <way>` there, or `bin/self-host setup --address <the old address>`.
5. Offer nightly backups on the new machine.

At the same address, everyone stays signed in, and the apps send what people changed meanwhile. At a new one, they sign in again, and what a device hadn't synced is lost.

The old machine stays stopped, also after a restart. Don't delete it until the person is sure. `bin/self-host start` there is only for going back before anyone used the new one.

## Updating

`bin/self-host update` makes a backup, gets the newest version (`git pull`, or a download when the folder has no `.git`), builds, starts and prints the status. If the new version doesn't build or start, it prints the commands to go back to the version from before. The data stays. If `git pull` fails because files were changed here, show the person `git status` and ask. Without git, a version that doesn't build is put back by itself, and `bin/self-host update --undo` goes back from one that doesn't start. Changes someone made to Wxnderlist's own files are replaced then: they're in `.before-update` until the next update. Old builds take disk space: `docker image prune` deletes them.

## Email

Without email, people sign in with links and codes, and nobody gets invitations or notifications by email. That's fine for a few people. For email, the person needs a mail server or an account at one service. If they already have email with a provider that allows SMTP, use that. Postmark is simple to set up. Cloudflare suits someone whose domain is already there. Add its lines to `.env`, then run `bin/self-host setup --yes`:

- **SMTP:** `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`, and `MAIL_FROM`, an address that mail server sends for. Some providers want an app password there, not the usual one. The port is 587; for 465, add `SMTP_TLS=tls`. All of the settings: docs/self-hosting.md, "Email".
- **Signing in with their own OIDC provider (beta):** `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`. The callback URL to give the provider is the server's address with `/auth/oidc/callback`. An admin links it in Settings ▸ Account before signing in with it. All of the settings: docs/self-hosting.md, "Signing in with OIDC".
- **Postmark:** `POSTMARK_API_KEY`, the server API token from postmarkapp.com (Servers ▸ the server ▸ API Tokens). `MAIL_FROM`, an address confirmed there as a sender signature or on a confirmed domain.
- **Cloudflare:** `CLOUDFLARE_ACCOUNT_ID`, and `CLOUDFLARE_EMAIL_TOKEN`, an API token allowed to edit Email Sending. `MAIL_FROM`, an address on a domain set up in Email Sending.

Let the person put the key or password in `.env` themselves, so it isn't in the conversation. Then run `bin/self-host test-email ann@example.com`. Before email is set up, it only says which settings to add. After that, it says whether the service accepted the email, or why not.

## Push notifications

Apple only lets the apps' own team send them, so this needs an Apple developer account and apps built with it. The App Store and TestFlight apps can't get notifications from another server. Reminders still notify, because each device rings its own.

1. At developer.apple.com, under Keys, make a key with Apple Push Notifications service, for Sandbox & Production. It downloads a `.p8` file once.
2. Add to `.env`: `APNS_KEY_ID` (the key's id), `APNS_TEAM_ID` (the team's id) and `APNS_TOPIC` (the apps' bundle id). Add the key without showing it:

   ```bash
   printf 'APNS_KEY="%s"\n' "$(cat AuthKey_ABC123.p8)" >> .env
   ```
3. `bin/self-host setup --yes`.
4. Sign in on the app, allow notifications, then run `bin/self-host test-push ann@example.com`. It says how many devices it was sent to, and Apple's reason for each one refused.

## Other settings

Add them to `.env`, then run `bin/self-host setup --yes`. `.env.example` describes more of them.

| Setting | What |
|---|---|
| `SUPPORT_EMAIL` | where reports of people, and diagnostic reports, are sent |
| `RATE_LIMITS` | other rate limits than the defaults, as JSON (docs/limits.md, "Rate limits") |
| `WX_OTHER_HOSTS` | other names people use for the server, with commas between them |
| `WX_LISTEN` | the one address of this machine to listen on, such as its Tailscale address |

## When something goes wrong

Start with `bin/self-host status`. Then look at the logs: `docker compose logs --tail 50 app` (or `storage`, `db`), and `docker compose ps`.

| It says | What to do |
|---|---|
| Docker isn't installed, Docker isn't running | Run the command it shows. On a Mac, `colima start` after every restart. |
| Docker needs sudo here, and sudo needs a password | You have no terminal to type it in. Ask the person to run the command themselves. |
| Port 4000 is already in use | Use the option it suggests, such as `--port 4001`. Don't stop the other program without asking. |
| This machine already has Wxnderlist's data, but .env with its passwords is missing | Find the old `.env`, or restore a backup. New passwords can't open the old database. Never delete the volumes to get past this without a yes. |
| It didn't start | Read `docker compose logs --tail 50 app`. "password authentication failed" means `.env` doesn't go with the database. |
| The build stops or is killed | Usually too little memory or disk. Check `free -h` and `df -h`. |
| The server isn't answering at its address, but works on this machine | The address isn't this machine's, or a firewall blocks the ports. On a rented server, open 4000 and 9000 at the provider, or better, use https. |
| Storage isn't answering at its address | Files use a second address. Check its port or its tunnel. |
| Over https, right after turning it on | A new address can take a few minutes. Try the status again. |
| The web app loads but says it's reconnecting | The browser uses a name the server doesn't know. Use the address from `status`, or add the name to `WX_OTHER_HOSTS`. |
| Wxnderlist is already on this machine, so nothing was restored | Restore on another machine. Don't delete anything to get past this. |
| A restore on this machine was cut off halfway | Check that no restore is running. Then ask the person before you run the two commands it prints. |
| The database isn't the same as in the backup, or files aren't in this backup | Don't send anyone to this server. Try an older or newer backup on another fresh machine, and compare. |
| Wxnderlist is stopped | Someone ran `bin/self-host stop`, perhaps because it moved. Ask before you start it. |
| The backup is damaged or not whole | It wasn't copied completely. Copy it again. |
| Too many codes | An address can ask for five codes an hour. Wait, or make a sign-in link. |
| Ask whoever runs this server to add you | The person isn't on the server. Run `bin/self-host add` with their address. |
| There's no backup yet, or the last one is more than a week old | Run `bin/self-host backup`, and offer to set up nightly ones. |
