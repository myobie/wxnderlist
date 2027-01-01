# Self-hosting

How to run Wxnderlist on your own server.

It runs as three containers: the server, a [Postgres](https://www.postgresql.org) database, and [Garage](https://garagehq.deuxfleurs.fr), which stores attached files. It can also run [in one container](#in-one-container).

[`bin/self-host`](../bin/self-host) sets it up and looks after it. `bin/self-host help` lists everything it does. A coding agent can do all of this for you: open the repository in it and ask it to set up a server ([the skill it follows](../.claude/skills/self-host/SKILL.md)).

## What you need

- A Linux machine or a Mac with 4 GB of memory and 10 GB of free disk.
- A way for people to reach it: [Tailscale](https://tailscale.com), a Cloudflare Tunnel, or your own network.
- Docker, with Docker Compose 2.20 or newer.

## Install Docker

On Ubuntu 24.04:

```bash
sudo apt update && sudo apt install -y git docker.io docker-compose-v2 docker-buildx
```

On a Mac, with [Homebrew](https://brew.sh), the containers run in [Colima](https://github.com/abiosoft/colima):

```bash
brew install colima docker docker-compose
colima start --cpu 4 --memory 4
```

After restarting the Mac, run `colima start` again. On Linux the server starts by itself.

On a Synology, see [On a Synology](#on-a-synology).

## Set it up

```bash
git clone https://github.com/myobie/wxnderlist.git && cd wxnderlist
bin/self-host setup
```

Without git, download it instead:

```bash
mkdir wxnderlist && cd wxnderlist
curl -L https://github.com/myobie/wxnderlist/archive/refs/heads/main.tar.gz | tar xz --strip-components 1
bin/self-host setup
```

It asks how people will reach the server ([the ways](#reaching-it-over-https)), writes the settings and new passwords to `.env`, builds the server and starts it. The first build takes about 10 minutes. At the end it shows the address.

Keep `.env` private. To change the address or the ports later, run `bin/self-host setup` again. It keeps the passwords.

We recommend using `bin/self-host` for everything here. When Wxnderlist changes, the script changes with it, so setting up, updating, backing up and restoring keep working together. Some sections also show how to do it yourself. Those steps are yours to keep up to date.

To do it by hand, copy [`.env.example`](../.env.example) to `.env` (`install -m 600 .env.example .env`, so the machine's other users can't read it), fill in what's required, and run `docker compose up -d --build --wait`.

## Is it working?

```bash
bin/self-host status
```

It checks the server and storage. It shows the address, and how to connect the web, the apps, `wx` and agents. When something isn't working, it says what to try.

## People

Nobody can sign up on your server. An admin adds each person. `setup` asks for your email address and makes you the first admin.

On the web, an admin opens Settings ▸ **People**. From there they add and remove people, make sign-in links, sign someone out everywhere, and make someone an admin or a member. New people are members, who can't manage people. The page never shows anyone's lists, to-dos or files. **This Server** shows the version, the last backup, and whether storage, email and push notifications work, and sends you a test email or notification.

You can do the same on the server:

```bash
bin/self-host people                                # who's here
bin/self-host add ann@example.com --name "Ann"      # add someone, and make their link
bin/self-host sign-in-link ann@example.com          # a new link
bin/self-host admin ann@example.com                 # make someone an admin
bin/self-host member ann@example.com                # make them a member again
bin/self-host remove ann@example.com                # delete their account
```

Adding someone makes a sign-in link. Send it to them. It can be used once and expires after two days. It signs them in on the web, or in the app on an iPhone, iPad or Mac. To sign in on another device, or with `wx`, they choose Settings ▸ Account ▸ **Add a Device**. It shows a QR code and a code to type. An admin gets that code only on the web.

- Anyone who opens a sign-in link is signed in as that person. An admin can make one for anyone here. The person sees that in Settings ▸ Account ▸ Recent Sign-ins.
- There is always an admin. To leave, the last one first makes someone else an admin.
- Removing someone deletes their account and their own lists. A list they share goes to whoever has been on it longest.
- To invite someone to a list, add them to the server first.
- There's no Sign in with Apple, and no trying it without an account.
- On a server from before there were admins, everyone keeps their account. Make yourself an admin with `bin/self-host add you@example.com --admin`.

An address can ask for five emails in ten minutes; after that it still gets a new one whenever the last one has stopped working.

## Connecting the apps

Get the apps at https://wxnderlist.app. A sign-in link is the easiest way: open it on the device, choose **Open in the Wxnderlist App**, and say yes.

Without a link, choose **Use another server…** on the sign-in screen and type your server's address. To move an app that's already signed in, choose Settings ▸ Account ▸ **Server** (**Change…** on the Mac, **Sign In to Another Server…** on the iPhone). That signs out first, and your lists stay on the server you leave.

For `wx`: `wx login --link "<sign-in link>"`.

## Reaching it over HTTPS

You may not need it. Plain `http` works for the web, the Mac and the iPhone:

- **Over Tailscale,** or another WireGuard network. It encrypts everything itself. In `setup`, choose 4 and give the machine's Tailscale IP address (`tailscale ip -4`).
- **On a home or office network you trust.** Nothing is encrypted there, so others on the network could read it. Reserve the machine's IP address in the router so it doesn't change.

If you type a name like `my-server.example.ts.net` in an app, start it with `http://`. Never open a plain `http` server to the internet. An assistant that connects by URL, like Claude on the web, needs `https` and a server it can reach from the internet.

These three ways give the server an `https` address, and you don't open any ports in your router. `setup` offers them, and you can change the way later. Each one also shows how to do it yourself.

Changing it changes the address. Everyone signs in again on each device, at the new one. Let the apps sync first.

### Only your own devices, with Tailscale

Nothing is open to the internet. Install [Tailscale](https://tailscale.com/download) on the server and on each phone and computer, and sign in. Turn on [HTTPS Certificates](https://login.tailscale.com/admin/dns). Then run this on the server:

```bash
bin/self-host https tailscale
```

It shows two commands to run, like these (on Linux, with `sudo`), and waits until you have:

```bash
tailscale serve --bg --https=443 localhost:4000     # the server
tailscale serve --bg --https=8443 localhost:9000    # files
```

### From anywhere, with Tailscale Funnel

Only the server needs Tailscale.

```bash
bin/self-host https funnel
```

It shows two commands to run, like these (on Linux, with `sudo`). If Tailscale shows a link, open it to allow Funnel.

```bash
tailscale funnel --bg --https=443 localhost:4000
tailscale funnel --bg --https=8443 localhost:9000
```

### From anywhere, with a Cloudflare Tunnel

You need a domain on Cloudflare. Files can be up to 100 MB on the free plan. The script asks for two names, one for the server and one for files, and says what to enter in Cloudflare's dashboard.

```bash
bin/self-host https cloudflare
```

Or do it yourself: make a tunnel in the dashboard (Networking ▸ Tunnels) and run the command it shows on the server. Add two published applications to it, then [change `.env`](#if-you-did-it-yourself):

```
wx.example.com         http://localhost:4000
wx-files.example.com   http://localhost:9000
```

### Your own reverse proxy

If you already run one, such as nginx, Caddy or Nginx Proxy Manager, give it two names: one for the server, and one for files. Each needs a certificate.

```
wx.example.com         http://<this machine>:4000
wx-files.example.com   http://<this machine>:9000
```

For both names, the proxy has to:

- Pass on the name people used, in the `Host` header. Files don't work without it.
- Say who's visiting, in one header that it always sets itself, such as `X-Real-IP`.

For the server's name, let WebSockets through. For the files' name, allow large uploads (a file can be up to 1 GB), and pass them on as they come.

In nginx, that's:

```nginx
# wx.example.com
location / {
  proxy_pass http://127.0.0.1:4000;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection "upgrade";
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $remote_addr;
  proxy_read_timeout 120s;
}

# wx-files.example.com
location / {
  proxy_pass http://127.0.0.1:9000;
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $remote_addr;
  client_max_body_size 0;
  proxy_request_buffering off;
}
```

Nginx Proxy Manager sets both headers itself. Turn on **Websockets Support** for the server's name. For the files' name, put the last two lines above in **Advanced**.

Then put this in `.env`, and run `bin/self-host setup --yes`:

```bash
WX_HOST=wx.example.com
WX_SCHEME=https
WX_PORT=443
STORAGE_PUBLIC_URL=https://wx-files.example.com
WX_LISTEN=127.0.0.1
CLIENT_IP_HEADER=x-real-ip
```

- `WX_LISTEN` is the address the two ports listen on. Without it, people on your network can go around the proxy. `127.0.0.1` is right when the proxy runs straight on this machine. When the proxy runs in a container, or on another machine, use this machine's own address on your network, in the proxy's settings too. Then let only the proxy reach the two ports, with your firewall.
- `CLIENT_IP_HEADER` names the header that says who's visiting. Without it, everyone seems to come from the proxy's address, and they share one set of [rate limits](limits.md#rate-limits).

### If you did it yourself

Put the addresses in `.env`:

```bash
WX_HOST=my-server.example.ts.net                             # or wx.example.com
WX_SCHEME=https
WX_PORT=443
STORAGE_PUBLIC_URL=https://my-server.example.ts.net:8443     # or https://wx-files.example.com
WX_LISTEN=127.0.0.1                                          # only the tunnel can reach the server
CLIENT_IP_HEADER=x-forwarded-for                             # cf-connecting-ip for Cloudflare
```

Then run `bin/self-host setup --yes`. It keeps these settings and starts the server with them.

To undo what the script did, run `bin/self-host https off`. It goes back to the address from before.

## How do I not lose my data?

Back it up every night, and keep the backups on another machine.

### Make a backup every night

```bash
bin/self-host backup --nightly
```

This makes a backup now, and one every night at 3:00. It keeps the last 14. The server keeps running.

A backup has everyone's lists and files, and the server's settings with its passwords. Anyone who has it can read all of it, so keep it private.

- Each backup is a folder in `backups/`. `bin/self-host backup` makes one more by hand.
- `--keep 30` keeps 30. That counts every backup in the folder. To keep one for good, put it in another folder: `bin/self-host backup ~/keep`.
- `bin/self-host status` says when the last backup was. It warns when that's more than a week ago. `backup.log` says what went wrong.
- It adds a line to cron (root's, when Docker needs `sudo`) and shows it. On a Mac, Colima must be running at that time.
- Where there's no `crontab` command, it makes one backup and shows the command to put in the machine's own scheduler.

Or do it yourself. `pg_dump` saves the lists, but attached files and passwords are kept outside the database, so save those too:

```bash
umask 077                       # only you can read what's saved
docker compose exec -T db pg_dump -U wx -Fc wxnderlist > database.dump
docker compose stop storage     # files can't be opened or added until it's started again
docker run --rm -v wxnderlist_storage:/storage:ro postgres:17 tar cz -C /storage . > files.tgz
docker compose start storage
cp .env env-backup
```

`bin/self-host restore` only takes backups that `bin/self-host backup` made. To put these back, use `pg_restore` and unpack the files into the same volume.

### Copy the backups to another machine

A backup on the same disk is gone when the disk is gone. Run this on another machine, with your server's name or address:

```bash
rsync -a --exclude '*.part' ann@server:wxnderlist/backups/ ~/wx-backups/
```

The other machine fetches the backups, so nothing on the server can delete the copies. It keeps all of them. Delete old ones yourself when they take too much space.

To do it every night at 4:00, add this line with `crontab -e` on the other machine. It needs an SSH key that works without a password.

```
0 4 * * * rsync -a --exclude '*.part' ann@server:wxnderlist/backups/ ~/wx-backups/
```

Look in `~/wx-backups` now and then. The newest folder should be from last night.

### What you can still lose

You can lose everything that changed since the last backup that reached the other machine. With nightly backups, that's about a day, with the files attached that day.

The apps aren't a backup. When a server comes back from an older backup, they drop what was added after it at their next sync. The Mac and iPhone apps ask first: see [If the machine breaks](#if-the-machine-breaks).

### Try a restore before you need one

Do it on a machine that has no Wxnderlist, such as a virtual machine. Install Docker and clone the repository there. Copy a backup over, then:

```bash
bin/self-host restore ~/wx-backups/wx-2026-01-31-030000 --https off --address 192.168.1.30
```

`--address` is the new machine's own address. `restore` never replaces anything: where there's already a Wxnderlist, it refuses and changes nothing. If it fails halfway, it removes what it made, and you can run it again.

Settings for Docker itself (`COMPOSE_…`, `DOCKER_…`) in the backup's `env` aren't taken over, since they could make Docker run something else. The rest of a backup is trusted: restore only your own.

It compares the number of rows in every table with the backup, and checks that every attached file is there. Then check it yourself:

1. Sign in. `bin/self-host sign-in-link you@example.com` makes a link.
2. Open a shared list. Look at its newest to-dos, and at who's on it.
3. Open an attached file.

Turn the copy off when you've checked it: `bin/self-host stop`. If the server sends email, the copy can send people their reminders too.

### Moving to another machine

1. Ask everyone to open their apps and let them sync.
2. On the old machine, stop the server and make the last backup:

   ```bash
   bin/self-host stop
   bin/self-host backup
   ```

   The apps still work while the server is stopped. They keep what people change.
3. Install Docker and clone the repository on the new machine. Use the same version as on the old one, or a newer one. Copy the new backup over, and restore it at the new machine's own address:

   ```bash
   bin/self-host restore <backup> --moving --https off --address 192.168.1.30
   ```

   `--moving` says nothing changed on the old server after this backup. Without it, the apps ask everyone to sign out and in again.

4. Check it yourself, as above.
5. Move the old address to the new machine: the domain's tunnel, the Tailscale name or the IP address. Then tell the server its address, with `bin/self-host https` or `bin/self-host setup --address`.
6. Turn on the nightly backups on the new machine: `bin/self-host backup --nightly`.

At the same address, nobody has to sign in again, and the apps send what people changed meanwhile. At a new address, everyone signs in again on each device. What a device hadn't synced is lost then, so step 1 matters.

Leave the old machine stopped, and keep it until you're sure. It stays stopped when it restarts. Never run both: people would change different copies, and nothing brings those together again.

To go back before anyone used the new one, stop the new one and run `bin/self-host start` on the old one.

### If the machine breaks

Restore the newest backup from the other machine on a new one, the same way. Then check it and send people there.

What changed after that backup is gone from the server, but people's devices may still have it. After a restore, the Mac and iPhone apps say so when they connect, and sync nothing until the person chooses:

- **Export First…** saves a copy of everything on that device as a SQLite file. Then it asks again. The apps can't import it, but any SQLite app can open it, to look up what was lost. Attached files aren't in it, only their names.
- **Sign Out** forgets what's on that device. After signing in again, it matches the server. This is what we recommend, on every device.
- **Keep Going** syncs without signing out. To-dos the server doesn't have go away on that device too. A to-do that was changed after the backup can look different from one device to the next, and a reminder can come twice.

Tell people about it before you send them there. Anyone who may have changed something after the backup should export first. Older apps and the `wx` command don't ask, so tell those people to sign out and in again.

The web app keeps nothing on the device, so it always shows what the server has.

## Updating

```bash
bin/self-host update
```

It makes a backup, gets the newest version, builds it and starts it. If the new version doesn't build or start, it says how to go back. Your data stays where it is. `docker image prune` deletes the old builds.

Without git, it downloads the newest version and replaces Wxnderlist's files in the folder. Your `.env`, the backups and files of your own stay. The files it replaced are in `.before-update` until the next update. `bin/self-host update --undo` goes back to them. If you changed one of Wxnderlist's own files, your version is in there too.

If the folder came from a download before Dec 19, 2026, its `update` still needs git. Make a backup, then run this in the folder once. After that, `bin/self-host update` works.

```bash
bin/self-host backup
curl -L https://github.com/myobie/wxnderlist/archive/refs/heads/main.tar.gz | tar xz --strip-components 1
```

## Optional extras

Put any of these in `.env`, then run `bin/self-host setup --yes`.

| What | Settings | Without it |
|---|---|---|
| Email | `MAIL_FROM` (an address your service sends for), and your mail server's settings ([Email](#email)), or `POSTMARK_API_KEY`, or `CLOUDFLARE_EMAIL_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` | sign-in links ([People](#people)) |
| Push notifications | an APNs key, and apps built with your team ([push.md](push.md)) | reminders still notify on the device |
| Signing in with OIDC (beta) | `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET` ([Signing in with OIDC](#signing-in-with-oidc)) | email codes and sign-in links |
| Reports | `SUPPORT_EMAIL`: where reports of people and diagnostic reports go | they're only logged |
| Importing from Microsoft To Do | `MICROSOFT_CLIENT_ID` and `MICROSOFT_CLIENT_SECRET`: an app you register with Microsoft (Entra ▸ App registrations), for any organization and personal accounts, with the delegated permission `Tasks.Read` and the web redirect address `https://wx.example.com/import/microsoft/callback` (your server's own) | the option isn't shown |
| A chat for each list | `LIST_CHAT=on` ([features.md](features.md)) | lists have no chat; to-dos still have comments |
| Other rate limits | `RATE_LIMITS` ([limits.md](limits.md#rate-limits)) | the defaults |
| More names | `WX_OTHER_HOSTS`: other names clients use, comma-separated | sockets from other names are refused |

To test email and push notifications:

```bash
bin/self-host test-email you@example.com
bin/self-host test-push you@example.com
```

The other settings are in `server/config/runtime.exs`.

### Email

Any mail server or email service that takes SMTP works:

```
MAIL_FROM=wx@example.com
SMTP_HOST=smtp.example.com
SMTP_USERNAME=wx@example.com
SMTP_PASSWORD=...
```

| Setting | What it is |
|---|---|
| `SMTP_HOST` | Your mail server's name. |
| `SMTP_PORT` | 587, unless you set it. 465 with `SMTP_TLS=tls`. |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | Leave both out if your mail server doesn't ask for them. |
| `SMTP_TLS` | `starttls` (the default), `tls` (encrypted from the start; the default on port 465) or `none`. With `none`, everything is sent unencrypted, the password too: use it only for a mail server on the same machine or your own network. |

The mail server's certificate must be valid for the name in `SMTP_HOST`. If it isn't, no email is sent.

### Signing in with OIDC

This is in beta.

If you run your own sign-in provider, such as [Pocket ID](https://pocket-id.org) or [Authelia](https://www.authelia.com), people can sign in to Wxnderlist with it. The web app shows a "Sign in with…" button.

At the provider, add a client:

- **Redirect address (callback URL):** `https://wx.example.com/auth/oidc/callback`, with your server's own name.
- **Kind:** confidential (it has a secret), with PKCE.
- **Scopes:** `openid`, `profile`, `email`, and `groups` if you use `OIDC_ALLOWED_GROUP`.

Then put these in `.env` and run `bin/self-host setup --yes`:

```
OIDC_ISSUER=https://id.example.com
OIDC_CLIENT_ID=...
OIDC_CLIENT_SECRET=...
OIDC_NAME=Pocket ID
```

| Setting | What it is |
|---|---|
| `OIDC_ISSUER` | The provider's address, exactly as it gives it. Its settings are at this address with `/.well-known/openid-configuration` after it, and `issuer` there has to be the same, also the `/` at the end. |
| `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET` | From the client you added. |
| `OIDC_NAME` | What the button calls it. "OIDC", unless you set it. |
| `OIDC_ALLOWED_GROUP` | People in this group at the provider get an account the first time they sign in. The provider has to send their groups in a claim named `groups`, or the one in `OIDC_GROUPS_CLAIM`. Without this setting, an admin adds people first ([People](#people)). |
| `OIDC_GROUPS_CLAIM` | The claim with a person's groups, if your provider doesn't call it `groups`: `roles`, or `https://example.com/groups`. It's the exact name, not a path to something inside another claim. Only use one that people can't change themselves at the provider: someone could put themselves in the group. |
| `OIDC_ONLY` | `on`: no codes are emailed, so the provider is the way in. Sign-in links from an admin and Add a Device still work. Without email set up, it's the same without this setting. |
| `OIDC_TRUST_EMAIL` | `on`: every email address from the provider counts as verified. Only turn it on if people can't change their own address at the provider: someone could enter another person's address and get into their account here. |

Settings ▸ People ▸ This Server shows whether the provider answers.

**Someone you've added** signs in with the same email address as here.

**Email addresses** have to be verified at the provider (the `email_verified` claim) the first time someone signs in. Microsoft Entra and authentik don't say so unless you set them up to. With those, turn on `OIDC_TRUST_EMAIL`, or each person first signs in with a sign-in link from an admin, then links the provider in Settings ▸ Account.

**An admin** links it first: sign in as usual, then choose Settings ▸ Account and **Link…** beside the provider's name.

**The apps and `wx`** don't show the button. After signing in on the web, choose **Sign in on your phone or computer** in the sidebar, or in Settings ▸ Account. It shows a QR code, a link and a code to type.

**Removing someone:** remove them at the provider and in Settings ▸ People. Removed only at the provider, they stay signed in where they are. Removed only here, someone in `OIDC_ALLOWED_GROUP` can sign in again, to a new, empty account.

## On a Synology

We haven't tested this ourselves. [Someone who runs it on a DS224+](https://github.com/4tegs/wxnderlist-on-synology) wrote down how. In short:

- Install **Container Manager** from the Package Center. Its own Docker Compose is new enough.
- Put the folder on a volume, such as `/volume1/docker/wxnderlist`. There's no git, so [download it](#set-it-up).
- Synology uses port 9000 itself. `setup` notices and suggests another one for files.
- Run the commands over SSH, or as root in Control Panel ▸ Task Scheduler. There they can't ask questions, so give the answers: `bin/self-host setup --https off --address 192.168.1.20 --storage-port 9939 --email you@example.com --yes`. The sign-in link is in the task's output.
- For nightly backups, run `bin/self-host backup --nightly` once. It shows the command to put in Task Scheduler.
- For https with Synology's own reverse proxy or another one, see [Your own reverse proxy](#your-own-reverse-proxy).

## In one container

The server, its database and the files can run together in one container, with everything they keep in one volume. `bin/self-host` doesn't work with it: you run it with Docker yourself. There's one port and one address, also for files.

Build it in a checkout of the repository (about 10 minutes the first time), then start it:

```bash
docker build -t wxnderlist --build-arg GIT_SHA=$(git rev-parse --short HEAD) .
docker build -t wxnderlist-all-in-one all-in-one
docker run -d --name wxnderlist --restart unless-stopped --stop-timeout 60 \
  --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
  -p 4000:4000 -v wxnderlist:/data -e WX_HOST=192.168.1.20 wxnderlist-all-in-one
```

`WX_HOST` is the address people use. Add yourself with `docker exec wxnderlist /app/people add you@example.com --admin`. It prints a link that signs you in. `/app/people list` and the other commands in [People](#people) work the same way.

**Settings.** Give them with `-e`. Put passwords and keys in a file only you can read, one `NAME=value` on each line, and add `--env-file` with its name: what's in the command can be seen by the machine's other users.

| Setting | What it is |
|---|---|
| `WX_PORT` | The port people use, when it isn't 4000 |
| `WX_SCHEME=https` | There's HTTPS in front of it, with your [own proxy](#your-own-reverse-proxy) or a tunnel. Only one name and port 4000, also for files: let uploads of 1 GB through. Use `-p 127.0.0.1:4000:4000`, so nobody goes around it. |
| `CLIENT_IP_HEADER` | The header your proxy puts the visitor's address in |
| `DATABASE_URL` | A Postgres database of your own, 17 or newer. Then the one inside doesn't run, and backups and updates of the database are up to you. |

The [optional extras](#optional-extras) work too.

**Backups.** `docker exec wxnderlist /app/backup` saves everything in a new folder in `/data/backups`, while the server runs, and keeps the newest 14. Run it every night from cron. To have them outside the volume, mount a folder (`-v /mnt/disk/wx:/backups`) and run `/app/backup /backups`. Copy them to another machine too.

**Restoring.** Start a container with an empty volume and the backup at `/import`: `-v wxnderlist-new:/data -v /mnt/disk/wx/wx-2026-01-31-030000:/import:ro`. It puts the backup back at its first start. The apps then ask people what to do, as in [If the machine breaks](#if-the-machine-breaks). With `-e WX_MOVING=1` they don't: use that only when nothing changed after the backup.

**Updating.** Get the newest version, build both images again, then `docker stop wxnderlist && docker rm wxnderlist` and the same `docker run`. Before a new version changes the database, it saves a copy of it in `/data/backups` (`before-update-…`, the newest three). If it can't, it doesn't start.

**What it won't do.** It doesn't start without a volume at `/data`. It never makes a new database when there are files but no database, and never opens one from another version of Postgres. It says so in `docker logs wxnderlist`.

**Moving from three containers.** Stop the server, so nothing changes any more, and save everything. Then start the container with an empty volume and that folder:

```bash
bin/self-host stop
bin/self-host export ../wxnderlist-export
docker run -d --name wxnderlist --restart unless-stopped --stop-timeout 60 \
  --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
  -p 4000:4000 -v wxnderlist:/data -v "$PWD/../wxnderlist-export:/import:ro" \
  -e WX_MOVING=1 -e WX_HOST=192.168.1.20 wxnderlist-all-in-one
```

At the same address, everyone stays signed in. Settings for email and the other extras are in the old `.env`: give them again (**Settings**, above). Don't start the old server again once people use the new one. An export can't be turned back into three containers.

## Without Docker

The server also runs straight on a machine. `bin/self-host` doesn't work there: starting it, backups and updates are up to you.

You need at least Postgres 17, and Elixir, Rust, Node and a C compiler to build the server.

1. **Build it** with the steps in the [`Dockerfile`](../Dockerfile): everything from `mix deps.get` to `mix release`, in `server/` of a checkout, with `MIX_ENV=prod`. The release is in `server/_build/prod/rel/wxnderlist`.
2. **Set the settings** as environment variables. They're in [`compose.yaml`](../compose.yaml), under `app`, with `STORAGE_ACCESS_KEY_ID` and `STORAGE_SECRET_ACCESS_KEY` beside them. Garage's configuration is in [`garage/garage.toml`](../garage/garage.toml). Also set `PHX_SERVER=true`, `PORT=4000`, and `WX_RELEASE` to the full path of the release's `bin/wxnderlist`. `SELF_HOSTED=on` keeps strangers from making accounts.
3. **Start it** with [`bin/container-entrypoint`](../bin/container-entrypoint). It updates the database, then runs the server.
4. **Add yourself** with the same settings: `bin/container-people add you@example.com --admin`. It prints a link that signs you in. `bin/container-sign-in-link you@example.com` makes another.

The server listens on all of the machine's addresses, on port 4000 (and on `METRICS_PORT`, when that's set). `WX_LISTEN` is for Docker and does nothing here. Let only the proxy reach those ports, with your firewall.

Files can be in a folder instead of Garage: set `FILES_DIR` to it, and leave out every setting that starts with `STORAGE_`. Then the server's address is the only one. It works for a server on one machine. Back up the folder with the database.

With Garage (2.6 or newer) or other S3-compatible storage, people's apps talk to the server and to storage, so both need an address they can reach, over HTTPS.

Back up the database and Garage's `meta` and `data` folders together. After putting back an older backup, set `WX_RESTORED` to something new, such as the output of `openssl rand -hex 8`. The apps then ask people what to do, as in [If the machine breaks](#if-the-machine-breaks).
