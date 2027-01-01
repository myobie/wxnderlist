#!/usr/bin/env python3
"""bin/self-host against stand-ins for docker, sudo, curl and tailscale. No Docker, no server; seconds."""
import io, os, pty, re, shutil, signal, socket, subprocess, sys, tarfile, tempfile, time, unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Each stand-in writes its arguments to $STATE/calls. Files in $STATE say how it behaves.
STAND_INS = {
    # $STATE/fail and $STATE/hang hold part of a command that fails, or never ends.
    "docker": r"""
case "$*" in
  *--volumes | *"-v" | *"volume rm"* | *"volume prune"* | *"system prune"*)
    [ ! -s "$STATE/volumes-before" ] || echo "$*" >> "$STATE/data-deleted" ;;
esac
if [ -s "$STATE/fail" ] && [[ "$*" == *"$(cat "$STATE/fail")"* ]]; then cat >/dev/null; echo "it failed" >&2; exit 1; fi
if [ -s "$STATE/hang" ] && [[ "$*" == *"$(cat "$STATE/hang")"* ]]; then touch "$STATE/hanging"; for i in 1 2 3 4 5 6 7 8; do sleep 0.25; done; fi
case "$*" in
  info) [ -f "$STATE/denied" ] && [ -z "${AS_ROOT:-}" ] && { echo "permission denied while trying to connect to the Docker daemon socket" >&2; exit 1; }
        [ -f "$STATE/stopped" ] && { echo "Cannot connect to the Docker daemon" >&2; exit 1; }; exit 0 ;;
  "compose version --short") cat "$STATE/compose-version" 2>/dev/null ;;
  "volume ls -q") cat "$STATE/volumes" 2>/dev/null; exit 0 ;;
  "compose ps --status running --services") cat "$STATE/running" 2>/dev/null ;;
  "compose port app 4000") cat "$STATE/app-port" 2>/dev/null ;;
  "compose ps "*) echo storage-1 ;;
  "compose stop app") grep -vx app "$STATE/running" > "$STATE/running.new"; mv "$STATE/running.new" "$STATE/running" ;;
  *"pg_restore --data-only"*) cat >/dev/null; cat "$STATE/rows" ;;
  *"psql "*) cat >/dev/null; cat "$STATE/rows-here" 2>/dev/null || cat "$STATE/rows" ;;
  *"check_files()") cat "$STATE/files-said" ;;
  "compose build"*) echo "a lot of output"; [ ! -f "$STATE/no-build" ] ;;
  "compose up"*) printf 'wxnderlist_db\nwxnderlist_storage\n' > "$STATE/volumes"; [[ "$*" == *"up -d --wait" ]] && printf 'db\nstorage\napp\n' > "$STATE/running"; exit 0 ;;
  "compose down"*) rm -f "$STATE/volumes" ;;
  *pg_dump*) [ ! -f "$STATE/no-dump" ] && echo "the database" ;;
  *"pg_restore --list"*) cat >/dev/null ;;
  *pg_restore*) cat > "$STATE/restored-database" ;;
  *save_files*) cat "$STATE/files-said" >&2; tar -cf - -T /dev/null ;;
  "run "*"tar xz") cat > "$STATE/restored-files" ;;
  "run "*) echo "the files" | gzip ;;
  *"/app/people remove"*--yes) echo "Removed." ;;
  *"/app/people remove"*) echo "This deletes the account. To do it, add --yes."; exit 1 ;;
  *"/app/people check") cat "$STATE/no-admin" 2>/dev/null; exit 0 ;;
  *"/app/people add"*) echo "Added. Send this link to $7" ;;
  *sign-in-link*) echo "Send this link to ${!#}" ;;
  *"last_backup()") cat "$STATE/last-backup" ;;
  *"backup_made("* | *"backup_forgotten()") [ ! -f "$STATE/no-record" ] ;;
  *rpc*) cat "$STATE/reply" ;;
esac""",
    "sudo": '[ "$1" = -n ] && { [ ! -f "$STATE/password" ] || exit 1; shift; }; AS_ROOT=1 "$@"',
    # Answers as the server or storage for the addresses in $STATE/up-at.
    "curl": r"""
for url; do :; done
case $url in *.tar.gz) [ -f "$STATE/new.tar.gz" ] && cp "$STATE/new.tar.gz" "$3"; exit ;; esac
while read -r what address; do
  [ "$url" != "$address/_health" ] || [ "$what" != server ] || echo "OK abc123"
  [ "$url" != "$address/" ] || [ "$what" != storage ] || echo "<Code>AccessDenied</Code>"
done < "$STATE/up-at" """,
    "uname": "echo Linux",
    "hostname": 'echo "192.0.2.20 172.17.0.1 2001:db8::1"',
    "git": "[ $1 != rev-parse ] || echo 1234abc",
    "crontab": 'case $1 in -l) cat "$STATE/cron" 2>/dev/null ;; -) cat > "$STATE/cron.new"; mv "$STATE/cron.new" "$STATE/cron" ;; esac',
    # What the real one prints (tailscale 1.9x), from the ports in $STATE/ports: port, target, public.
    "tailscale": r"""
verb=$1
case "$*" in
  "status --json"*) printf '{\n  "BackendState": "%s",\n  "Self": {\n    "DNSName": "box.tail1234.ts.net."\n  },\n  "CertDomains": %s\n}\n' "$(cat "$STATE/tailscale")" "$(cat "$STATE/certificates")" ;;
  "serve status --json")
    echo '{'; echo '  "Web": {'
    while read -r port target public; do printf '    "box.tail1234.ts.net:%s": {\n      "Handlers": {\n        "/": {\n          "Proxy": "http://%s"\n        }\n      }\n    },\n' "$port" "$target"; done < "$STATE/ports"
    echo '  },'; echo '  "AllowFunnel": {'
    while read -r port target public; do [ "$public" != yes ] || printf '    "box.tail1234.ts.net:%s": true,\n' "$port"; done < "$STATE/ports"
    echo '  }'; echo '}' ;;
  "debug prefs") echo '{}' ;;
  "funnel --bg"* | "serve --bg"*)
    [ ! -f "$STATE/no-funnel" ] || { echo "Funnel isn't allowed"; exit 1; }
    port=${3#--https=}; grep -v "^$port " "$STATE/ports" > "$STATE/ports.new"
    [ "$verb" = funnel ] && public=yes || public=no
    echo "$port $4 $public" >> "$STATE/ports.new"; mv "$STATE/ports.new" "$STATE/ports" ;;
  *" off") port=${2#--https=}; grep -v "^$port " "$STATE/ports" > "$STATE/ports.new"; mv "$STATE/ports.new" "$STATE/ports" ;;
esac""",
}


def free_ports(n):
    sockets = [socket.socket() for _ in range(n)]
    for s in sockets:
        s.bind(("127.0.0.1", 0))
    ports = [str(s.getsockname()[1]) for s in sockets]
    for s in sockets:
        s.close()
    return ports


class SelfHost(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo, self.state, tools = (os.path.join(os.path.realpath(tmp.name), d) for d in ("repo", "state", "tools"))
        for d in (self.repo + "/bin", self.state, tools):
            os.makedirs(d)
        shutil.copy(f"{REPO}/bin/self-host", f"{self.repo}/bin/self-host")
        shutil.copytree(f"{REPO}/bin/self-host.d", f"{self.repo}/bin/self-host.d")
        shutil.copy(f"{REPO}/compose.yaml", self.repo)
        os.makedirs(f"{self.repo}/.git")
        for name, body in STAND_INS.items():
            with open(f"{tools}/{name}", "w") as f:
                f.write(f'#!/bin/bash\necho "{name} $*" >> "$STATE/calls"\n{body}\n')
            os.chmod(f"{tools}/{name}", 0o755)
        self.env = {"PATH": f"{tools}:/usr/bin:/bin:/usr/sbin:/sbin", "STATE": self.state, "HOME": tmp.name, "LC_ALL": "en_US.UTF-8", "WX_WAIT": "0"}
        self.port, self.files = free_ports(2)
        self.ports = ["--port", self.port, "--storage-port", self.files]
        self.put("rows", "lists 3\ntasks 20\nusers 2\n")
        self.put("files-said", "files 4 missing 0\n")
        for name in ("calls", "ports"):
            self.put(name, "")
        self.put("last-backup", "2026-01-02 03:00 UTC, 5 MB\n")
        self.put("tailscale", "Running")
        self.put("certificates", '[\n    "box.tail1234.ts.net"\n  ]')
        self.up("http://192.0.2.20")

    # --- helpers

    def put(self, name, text=""):
        with open(f"{self.state}/{name}", "w") as f:
            f.write(text)

    def get(self, name):
        with open(f"{self.state}/{name}") as f:
            return f.read()

    def up(self, address, port=None, files=None):
        """The server and storage answer on this machine, and at this address."""
        self.put("running", "db\nstorage\napp\n")
        self.put("up-at", f"server http://127.0.0.1:{self.port}\nstorage http://127.0.0.1:{self.files}\n"
                          f"server {address}{port if port is not None else ':' + self.port}\nstorage {address}{files or ':' + self.files}\n")

    def run_it(self, *args, answers=None, kill=None):
        """Runs it without a terminal, or in one with these answers typed. `kill`: a signal it
        gets once docker hangs. No run may ever delete data that was there before it."""
        self.put("volumes-before", self.get("volumes") if os.path.exists(f"{self.state}/volumes") else "")
        stdin = subprocess.DEVNULL
        if answers is not None:
            master, stdin = pty.openpty()
            self.addCleanup(os.close, master)
            self.addCleanup(os.close, stdin)
            os.write(master, "".join(a + "\n" for a in answers).encode())
        with open(f"{self.state}/out", "w") as out:
            r = subprocess.Popen(["/bin/bash", f"{self.repo}/bin/self-host", *args], env=self.env, stdin=stdin, cwd=self.repo, stdout=out, stderr=subprocess.STDOUT, start_new_session=bool(kill))
            if kill:
                for _ in range(600):
                    if os.path.exists(f"{self.state}/hanging") or r.poll() is not None:
                        break
                    time.sleep(0.05)
                # Ctrl-C in a terminal reaches everything the script started; the others only the script.
                os.killpg(r.pid, kill) if kill == signal.SIGINT else r.send_signal(kill)
            r.wait(timeout=60)
        self.out = self.get("out")
        self.assertFalse(os.path.exists(f"{self.state}/data-deleted"), "deleted data that was there before")
        for secret in ("SECRET_KEY_BASE", "POSTGRES_PASSWORD", "STORAGE_ACCESS_KEY_ID", "STORAGE_SECRET_ACCESS_KEY"):
            value = self.env_file().get(secret)
            if value:
                self.assertNotIn(value, self.out + self.get("calls"), f"{secret} was shown")
        return r.returncode

    def ok(self, *args, **kw):
        self.assertEqual(self.run_it(*args, **kw), 0, self.out)

    def fails(self, *args, **kw):
        self.assertNotEqual(self.run_it(*args, **kw), 0, self.out)

    def env_file(self, name=".env"):
        try:
            with open(f"{self.repo}/{name}") as f:
                return dict(line.rstrip("\n").split("=", 1) for line in f if re.match(r"[A-Z_]+=", line))
        except FileNotFoundError:
            return {}

    def set_up(self):
        self.ok("setup", "--address", "192.0.2.20", *self.ports)

    # --- setup

    def test_setup_with_options(self):
        self.ok("setup", "--address", "192.0.2.20", *self.ports, "--email", "ann@example.com")
        env = self.env_file()
        self.assertEqual((env["WX_HOST"], env["WX_PORT"], env["WX_APP_PORT"], env["WX_STORAGE_PORT"]), ("192.0.2.20", self.port, self.port, self.files))
        self.assertRegex(env["STORAGE_ACCESS_KEY_ID"], r"^GK[0-9a-f]{24}$")
        self.assertRegex(env["STORAGE_SECRET_ACCESS_KEY"], r"^[0-9a-f]{64}$")
        self.assertRegex(env["POSTGRES_PASSWORD"], r"^[0-9a-f]{48}$")
        self.assertEqual(len(env["SECRET_KEY_BASE"]), 64)
        self.assertEqual(os.stat(f"{self.repo}/.env").st_mode & 0o777, 0o600)
        self.assertIn("$ docker compose build --build-arg GIT_SHA=1234abc (its output", self.out, "the version the admins' page shows")
        self.assertIn("$ docker compose up -d --wait (its output", self.out)
        self.assertIn("Send this link to ann@example.com", self.out)
        self.assertIn(f"Address: http://192.0.2.20:{self.port}\n", self.out)
        self.assertIn("docker compose exec -T app /app/people add ann@example.com --admin\n", self.get("calls"))
        self.assertTrue(self.out.index("Send this link") < self.out.index("Wxnderlist is running."))

    def test_setup_asks_and_suggests_this_machines_ip(self):
        self.ok("setup", *self.ports, answers=["5", "4", "http://wrong/", "", "ann@example.com"])
        self.assertIn('"http://wrong/" isn\'t an address', self.out)
        self.assertEqual(self.env_file()["WX_HOST"], "192.0.2.20")
        self.assertIn("Send this link to ann@example.com", self.out)

    def test_setup_without_a_terminal_names_the_missing_option(self):
        self.fails("setup", *self.ports)
        self.assertIn("Add --address, for example --address 192.0.2.20.", self.out)
        self.assertFalse(os.path.exists(f"{self.repo}/.env"))
        self.fails("setup", *self.ports, "--https", "cloudflare", "--address", "wx.example.com")
        self.assertIn("Add --storage-address", self.out)
        self.ok("setup", *self.ports, "--yes")

    def test_setup_again_keeps_the_secrets_and_every_other_line(self):
        self.set_up()
        before = self.env_file()
        with open(f"{self.repo}/.env", "a") as f:
            f.write('# mail\nMAIL_FROM=wx@example.com\nAPNS_KEY="-----BEGIN PRIVATE KEY-----\nabc=def\\n\n-----END PRIVATE KEY-----"\nWX_LISTEN=192.0.2.20')
        self.put("up-at", f"server http://192.0.2.21:{self.port}\nstorage http://192.0.2.21:{self.files}\n")
        self.ok("setup", "--address", "192.0.2.21")
        after = self.env_file()
        self.assertEqual({k: v for k, v in after.items() if k in before}, {**before, "WX_HOST": "192.0.2.21"})
        self.assertEqual(after["WX_LISTEN"], "192.0.2.20")
        with open(f"{self.repo}/.env") as f:
            self.assertIn('# mail\nMAIL_FROM=wx@example.com\nAPNS_KEY="-----BEGIN PRIVATE KEY-----\nabc=def\\n\n-----END PRIVATE KEY-----"\n', f.read())
        self.assertIn(f"The address was http://192.0.2.20:{self.port}. Now it's http://192.0.2.21:{self.port}.", self.out)

    def test_data_without_its_passwords_isnt_given_new_ones(self):
        self.put("volumes", "wxnderlist_db\n")
        self.fails("setup", "--address", "192.0.2.20", *self.ports)
        self.assertIn(".env with its passwords is missing", self.out)
        self.assertFalse(os.path.exists(f"{self.repo}/.env"))

    def test_a_port_in_use(self):
        with socket.create_server(("127.0.0.1", 0)) as taken:
            port = str(taken.getsockname()[1])
            self.fails("setup", "--address", "192.0.2.20", "--port", port, "--storage-port", self.files)
            self.assertRegex(self.out, rf"Port {port} is already in use on this machine\.\nTry --port \d+\.")
            # Our own server has it.
            self.put("app-port", f"0.0.0.0:{port}\n")
            self.port = port
            self.up("http://192.0.2.20")
            self.ok("setup", "--address", "192.0.2.20", "--port", port, "--storage-port", self.files)

    # --- Docker

    def test_docker_missing_stopped_or_needing_sudo(self):
        self.put("stopped")
        self.fails("setup", "--yes")
        self.assertIn("Docker isn't running.", self.out)
        os.remove(f"{self.state}/stopped")
        self.put("denied")
        self.set_up()
        self.assertIn("$ sudo docker compose up", self.out)
        self.put("password")
        self.fails("status")
        self.assertIn("sudo needs a password", self.out)
        os.remove(f"{os.path.dirname(self.state)}/tools/docker")
        self.env["PATH"] = self.env["PATH"].split(":")[0] + ":/usr/bin:/bin"
        if not shutil.which("docker", path=self.env["PATH"] + ":/usr/local/bin:/opt/homebrew/bin"):
            self.fails("status")
            self.assertIn("Docker isn't installed.", self.out)

    # --- status

    def test_status_says_what_isnt_working(self):
        self.fails("status")
        self.assertIn("isn't set up here yet", self.out)
        self.set_up()
        self.ok("status")
        self.assertTrue(self.out.startswith("Wxnderlist is running.\n  Server    OK\n  Storage   OK\n  Email     not set up\n  Push      not set up\n  Backup    2026-01-02 03:00 UTC, 5 MB\n\nAddress"), self.out)
        self.put("last-backup", "none yet\nThere's no backup yet.\n")
        self.ok("status")
        self.assertIn("  Backup    none yet\nThere's no backup yet.\n\nAddress", self.out)

        local = [f"server http://127.0.0.1:{self.port}\n", f"storage http://127.0.0.1:{self.files}\n"]
        public = [f"server http://192.0.2.20:{self.port}\n", f"storage http://192.0.2.20:{self.files}\n"]
        for up, running, first, hint in [
            (local, "db\nstorage\napp\n", "The server and storage aren't answering at their addresses.", "firewall"),
            (local + public[1:], "db\nstorage\napp\n", "The server isn't answering at its address.", "firewall"),
            (local + public[:1], "db\nstorage\napp\n", "Storage isn't answering at its address, so files don't work.", "firewall"),
            (local[1:] + public[1:], "db\nstorage\n", "The server isn't working.", "logs --tail 50 app"),
            (local[:1] + public[:1], "db\napp\n", "Storage isn't working, so files don't work.", "logs --tail 50 storage"),
            ([], "", "The database isn't running, so the server isn't working.", "logs --tail 50 db"),
        ]:
            self.put("up-at", "".join(up))
            self.put("running", running)
            self.fails("status")
            self.assertEqual(self.out.split("\n")[0], first)
            self.assertIn(hint, self.out)
            self.assertNotIn("iPhone", self.out)

    # --- people

    def test_people(self):
        self.fails("people")
        self.assertIn("isn't set up here yet", self.out)
        self.set_up()
        self.put("calls")
        for args, inside in [
            (["people"], "list "),
            (["people", "ann"], "list ann"),
            (["add", "ann@example.com"], "add ann@example.com"),
            (["add", "ann@example.com", "--name", "Ann Avery", "--admin"], "add ann@example.com --name Ann Avery --admin"),
            (["admin", "ann@example.com"], "admin ann@example.com"),
            (["member", "ann@example.com"], "member ann@example.com"),
            (["remove", "ann@example.com", "--yes"], "remove ann@example.com --yes"),
        ]:
            self.ok(*args)
            self.assertTrue(self.get("calls").endswith(f"docker compose exec -T app /app/people {inside}\n"), self.get("calls"))
        for command in ("add", "admin", "member", "remove"):
            self.fails(command, "ann")
            self.assertIn("Say whose email address", self.out)

    def test_removing_asks_first(self):
        self.set_up()
        self.fails("remove", "ann@example.com")
        self.assertIn("To do it, add --yes.", self.out)
        self.fails("remove", "ann@example.com", answers=["yes"])
        self.assertIn("Nobody was removed.", self.out)
        self.assertNotIn("--yes", self.get("calls"))
        self.ok("remove", "ann@example.com", answers=["ann@example.com"])
        self.assertIn("Removed.", self.out)

    def test_a_server_with_no_admin_says_so(self):
        self.put("no-admin", "This server has no admin yet.\n")
        self.set_up()
        self.assertTrue(self.out.endswith("This server has no admin yet.\n"), self.out)

    # --- https

    def test_funnel_on_and_off(self):
        # As for Cloudflare: it says the two Tailscale commands and the person runs them; it runs none.
        self.set_up()
        self.up("https://box.tail1234.ts.net", "", ":8443")
        self.fails("https", "funnel")
        self.assertIn("Add --yes to go ahead.", self.out)
        self.ok("https", "funnel", "--yes")
        env = self.env_file()
        self.assertEqual({k: env.get(k) for k in ("WX_HOST", "WX_SCHEME", "WX_PORT", "STORAGE_PUBLIC_URL", "WX_LISTEN", "CLIENT_IP_HEADER", "WX_APP_PORT")},
                         {"WX_HOST": "box.tail1234.ts.net", "WX_SCHEME": "https", "WX_PORT": "443", "STORAGE_PUBLIC_URL": "https://box.tail1234.ts.net:8443",
                          "WX_LISTEN": "127.0.0.1", "CLIENT_IP_HEADER": "x-forwarded-for", "WX_APP_PORT": self.port})
        self.assertIn(f"  tailscale funnel --bg --https=443 localhost:{self.port}\n  tailscale funnel --bg --https=8443 localhost:{self.files}\n", self.out)
        self.assertNotIn("--bg", self.get("calls"))
        self.assertIn("HTTPS     Tailscale Funnel", self.out)
        self.assertIn("Address: https://box.tail1234.ts.net\n", self.out)
        # Again, nothing changed: nothing to run.
        self.ok("setup")
        self.assertNotIn("tailscale funnel --bg", self.out)

        self.up("http://192.0.2.20")
        self.ok("https", "off", "--yes")
        self.assertIn("  tailscale funnel --https=443 off\n  tailscale funnel --https=8443 off\n", self.out)
        env = self.env_file()
        self.assertEqual((env["WX_HOST"], env["WX_PORT"]), ("192.0.2.20", self.port))
        for gone in ("WX_SCHEME", "STORAGE_PUBLIC_URL", "WX_LISTEN", "CLIENT_IP_HEADER", "WX_HTTPS", "WX_HOST_BEFORE_HTTPS"):
            self.assertNotIn(gone, env)

    def test_tailscale_not_ready(self):
        self.set_up()
        before = self.env_file()
        self.put("tailscale", "NeedsLogin")
        self.fails("https", "funnel", "--yes")
        self.assertIn("sudo tailscale up", self.out)
        self.assertEqual(self.env_file(), before)

    def test_only_on_the_tailscale_network(self):
        self.up("https://box.tail1234.ts.net", "", ":8443")
        self.put("certificates", "null")
        self.fails("setup", *self.ports, answers=["1", ""])
        self.assertIn("Turn on HTTPS Certificates", self.out)
        self.put("certificates", '["box.tail1234.ts.net"]')
        # Tailscale, then Return once its two commands are run.
        self.ok("setup", *self.ports, answers=["1", "", ""])
        self.assertIn(f"  tailscale serve --bg --https=443 localhost:{self.port}\n", self.out)
        self.assertIn("HTTPS     Only on your Tailscale network", self.out)
        self.assertIn("Turn it on on your phone too.", self.out)
        # To Funnel, then Cloudflare: the new commands, then how to close the old ones.
        self.ok("https", "funnel", "--yes")
        self.assertIn(f"  tailscale funnel --bg --https=443 localhost:{self.port}\n", self.out)
        self.put("up-at", "server https://wx.example.com\nstorage https://wx-files.example.com\n")
        self.ok("https", "cloudflare", "--address", "wx.example.com", "--storage-address", "wx-files.example.com", "--yes")
        self.assertIn("  tailscale funnel --https=443 off\n", self.out)

    def test_cloudflare(self):
        self.set_up()
        self.put("up-at", f"server http://127.0.0.1:{self.port}\nstorage http://127.0.0.1:{self.files}\nserver https://wx.example.com\nstorage https://wx-files.example.com\n")
        self.ok("https", "cloudflare", answers=["yes", "wx.example.com", "wx-files.example.com", ""])
        self.assertIn(f"  Hostname: wx.example.com\n  Service:  http://localhost:{self.port}\n", self.out)
        self.assertIn(f"  Hostname: wx-files.example.com\n  Service:  http://localhost:{self.files}\n", self.out)
        env = self.env_file()
        self.assertEqual((env["WX_HOST"], env["STORAGE_PUBLIC_URL"], env["CLIENT_IP_HEADER"], env["WX_LISTEN"]),
                         ("wx.example.com", "https://wx-files.example.com", "cf-connecting-ip", "127.0.0.1"))
        self.put("up-at", f"server http://127.0.0.1:{self.port}\nstorage http://127.0.0.1:{self.files}\nserver https://wx.example.com\n")
        self.fails("status")
        self.assertIn("not answering at https://wx-files.example.com", self.out)
        self.assertIn("cloudflared", self.out)

    # --- the image

    def test_docker_is_given_every_script_the_image_copies(self):
        with open(f"{REPO}/Dockerfile") as f:
            copied = re.findall(r"^COPY (bin/\S+)", f.read(), re.M)
        with open(f"{REPO}/.dockerignore") as f:
            allowed = f.read().split("\n")
        self.assertTrue(copied)
        for path in copied:
            self.assertIn(f"!{path}", allowed)

    # --- backups

    def backups(self, folder="backups"):
        return sorted(os.listdir(f"{self.repo}/{folder}"))

    def test_backup_and_restore(self):
        self.set_up()
        self.ok("backup")
        [name] = self.backups()
        folder = f"{self.repo}/backups/{name}"
        self.assertEqual(sorted(os.listdir(folder)), ["checksums", "database.dump", "env", "files.tgz"])
        for path in [folder] + [f"{folder}/{f}" for f in os.listdir(folder)]:
            self.assertEqual(os.stat(path).st_mode & 0o077, 0)
        self.assertNotIn("compose stop", self.get("calls"))
        size = sum(os.path.getsize(f"{folder}/{f}") for f in os.listdir(folder))
        self.assertIn(f"Wx.Release.backup_made({size})", self.get("calls"))
        saved = self.env_file()

        self.assertIn("Copy it to another machine.", self.out)
        self.new_machine("192.0.2.30")
        self.ok("restore", folder, "--address", "192.0.2.30")
        here = self.env_file()
        self.assertRegex(here.pop("WX_RESTORED"), "^[0-9a-f]{16}$")
        self.assertEqual(here, {**saved, "WX_HOST": "192.0.2.30"})
        self.assertIn("ask people to sign out and in again", self.out)
        self.assertEqual(self.get("restored-database"), "the database\n")
        self.assertIn("Wx.Release.backup_forgotten()", self.get("calls"))
        self.assertIn("2 people and agents, 3 lists, 20 to-dos", self.out)
        self.assertIn("All 4 files are here", self.out)
        self.assertIn("Look at its newest to-dos, and at who's on it.", self.out)
        self.assertIn("The address was http://192.0.2.20", self.out)
        self.assertFalse(os.path.exists(f"{self.repo}/.restoring"))

    def test_a_backup_cant_give_docker_compose_other_files_to_run(self):
        """Compose takes settings of its own from .env, in all of these ways (tried with 5.8)."""
        self.set_up()
        self.ok("backup")
        [name] = self.backups()
        folder, saved = f"{self.repo}/backups/{name}", self.env_file()
        with open(f"{folder}/env", "a") as f:
            f.write("MAIL_FROM=ann@example.com\nCOMPOSE_FILE=x.yaml\nexport COMPOSE_FILE=x.yaml\n  COMPOSE_FILE = x.yaml\nCOMPOSE_FILE: x.yaml\n"
                    "A=\"b\" COMPOSE_FILE=x.yaml\n\rCOMPOSE_FILE=x.yaml\n\u00a0COMPOSE_FILE=x.yaml\nCOMPOSE_PROFILES=x\nDOCKER_HOST=tcp://192.0.2.9\nCOMPOSE_PROJECT_NAME=other")
        sums = subprocess.run(["openssl", "dgst", "-r", "-sha256", "database.dump", "files.tgz", "env"], cwd=folder, capture_output=True, text=True, check=True).stdout
        with open(f"{folder}/checksums", "w") as f:
            f.write(sums)
        self.new_machine()
        self.ok("restore", folder)
        here = self.env_file()
        here.pop("WX_RESTORED")
        self.assertEqual(here, {**saved, "MAIL_FROM": "ann@example.com"})
        with open(f"{self.repo}/.env") as f:
            self.assertNotRegex(f.read(), "COMPOSE_|DOCKER_")
        self.assertIn("weren't taken over", self.out)

    def test_each_restore_is_new_to_the_apps_but_not_a_move(self):
        folder = self.a_backup()
        seen = set()
        for _ in range(2):
            self.new_machine()
            self.ok("restore", folder)
            seen.add(self.env_file()["WX_RESTORED"])
        self.assertEqual(len(seen), 2)
        # A move loses nothing, so the apps aren't told: theirs stays as it was.
        before = self.env_file()["WX_RESTORED"]
        self.ok("backup", f"{self.state}/last")
        [name] = os.listdir(f"{self.state}/last")
        self.new_machine()
        self.ok("restore", f"{self.state}/last/{name}", "--moving")
        self.assertEqual(self.env_file()["WX_RESTORED"], before)
        self.assertIn("nobody has to sign in again", self.out)

    def a_backup(self):
        """One made on a server, outside the repository."""
        self.set_up()
        self.ok("backup", f"{self.state}/saved")
        [name] = os.listdir(f"{self.state}/saved")
        return f"{self.state}/saved/{name}"

    def new_machine(self, address="192.0.2.20"):
        os.remove(f"{self.repo}/.env")
        os.remove(f"{self.state}/volumes")
        self.put("calls")
        self.up(f"http://{address}")

    def everything_here(self):
        here = {}
        for name in os.listdir(self.repo):
            if os.path.isfile(f"{self.repo}/{name}"):
                with open(f"{self.repo}/{name}") as f:
                    here[name] = f.read()
        return here

    def test_restore_never_touches_a_machine_with_wxnderlist(self):
        folder = self.a_backup()
        before = self.everything_here()
        env = f"{self.repo}/.env"
        for data, settings in [("wxnderlist_db\nwxnderlist_storage\n", True), ("wxnderlist_storage\n", False), ("", True)]:
            self.put("volumes", data)
            os.rename(env, env + ".away") if not settings and os.path.exists(env) else None
            os.rename(env + ".away", env) if settings and os.path.exists(env + ".away") else None
            for how in ([], ["--yes"], ["--address", "192.0.2.9", "--yes"], ["--https", "funnel", "--yes"]):
                self.put("calls")
                self.fails("restore", folder, *how, answers=None if how else ["yes", "yes"])
                self.assertIn("already on this machine, so nothing was restored and nothing was changed.", self.out)
                for call in self.get("calls").splitlines():
                    self.assertRegex(call, r"^(uname|docker (info|compose version|volume ls -q))", "it did more than look")
            self.assertEqual(self.get("volumes"), data)
        self.assertEqual(self.everything_here(), before)

    def test_restore_stops_when_docker_cant_say_what_is_here(self):
        folder = self.a_backup()
        self.new_machine()
        self.put("fail", "volume ls")
        self.fails("restore", folder)
        self.assertIn("Nothing was changed.", self.out)
        self.assertNotIn("compose up", self.get("calls"))

    def test_a_restore_that_fails_halfway_leaves_nothing_and_can_run_again(self):
        folder = self.a_backup()
        for step in ("compose build", "up -d db --wait", "pg_restore -U", "up --no-start storage", "tar xz", "up -d storage --wait", "compose up -d --wait"):
            with self.subTest(step):
                self.new_machine()
                self.put("fail", step)
                self.fails("restore", folder)
                self.assertIn("What it had made here is removed.", self.out)
                self.assertFalse(os.path.exists(f"{self.repo}/.env"))
                self.assertFalse(os.path.exists(f"{self.repo}/.restoring"))
                self.assertFalse(os.path.exists(f"{self.state}/volumes"), "its volumes are still there")
                self.put("fail")
                self.ok("restore", folder)

    def test_a_restore_that_is_stopped_cleans_up_unless_it_cant(self):
        folder = self.a_backup()
        for sign in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            with self.subTest(sign.name):
                self.new_machine()
                self.put("hang", "pg_restore -U")
                self.assertNotEqual(self.run_it("restore", folder, kill=sign), 0)
                os.remove(f"{self.state}/hanging")
                self.assertIn("What it had made here is removed.", self.out)
                self.assertFalse(os.path.exists(f"{self.state}/volumes"))
                self.put("hang")
                self.ok("restore", folder)
        # The docker command it was waiting for mustn't go on and make more after the cleanup.
        self.new_machine()
        self.put("hang", "up --no-start storage")
        self.assertNotEqual(self.run_it("restore", folder, kill=signal.SIGTERM), 0)
        time.sleep(2.5)
        self.assertFalse(os.path.exists(f"{self.state}/volumes"), "made after the cleanup")
        os.remove(f"{self.state}/hanging")
        self.put("hang")
        self.ok("restore", folder)
        # kill -9, or the power: nothing cleans up, so every command says so and deletes nothing.
        self.new_machine()
        self.put("hang", "pg_restore -U")
        self.assertNotEqual(self.run_it("restore", folder, kill=signal.SIGKILL), 0)
        self.put("hang")
        for command in (["restore", folder, "--yes"], ["setup", "--yes"], ["status"], ["backup"], ["update"], ["start"]):
            self.fails(*command)
            self.assertIn("cut off halfway", self.out)
        self.assertTrue(os.path.exists(f"{self.state}/volumes"))

    def test_a_restore_says_when_something_is_missing(self):
        folder = self.a_backup()
        for what, name, text in [("rows-here", "lists 3\ntasks 19\nusers 2\n", "> tasks 19"), ("files-said", "files 4 missing 1\n", "1 of 4 files aren't in this backup")]:
            self.new_machine()
            kept = self.get("files-said")
            self.put(what, name)
            self.fails("restore", folder)
            self.assertIn(text, self.out)
            self.assertIn("Don't send anyone here yet.", self.out)
            os.remove(f"{self.state}/rows-here") if what == "rows-here" else self.put("files-said", kept)

    def test_a_damaged_backup_changes_nothing(self):
        folder = self.a_backup()
        self.new_machine()
        with open(f"{folder}/database.dump", "a") as f:
            f.write("x")
        self.fails("restore", folder, "--yes")
        self.assertIn("damaged or not whole", self.out)
        self.assertFalse(os.path.exists(f"{self.repo}/.env"))

    def test_stopped_on_purpose(self):
        self.set_up()
        self.ok("stop")
        self.fails("status")
        self.assertTrue(self.out.startswith("Wxnderlist is stopped."), self.out)
        for command in (["setup", "--yes"], ["update"], ["https", "funnel", "--yes"]):
            self.fails(*command)
            self.assertIn("stopped on purpose", self.out)
        self.put("calls")
        self.ok("backup")
        self.assertNotIn("backup_made", self.get("calls"))
        self.assertNotIn("compose up", self.get("calls"))
        self.ok("start")
        self.assertIn("Wxnderlist is running.", self.out)
        self.ok("status")

    def test_an_update_that_doesnt_start_says_how_to_go_back(self):
        self.set_up()
        for step, text in [("compose build", "still running the old one"), ("compose up -d --wait", "The new version didn't start.")]:
            self.put("fail", step)
            self.fails("update")
            self.assertIn(text, self.out)
            self.assertIn("git checkout 1234abc\n  bin/self-host setup --yes", self.out)
            self.assertRegex(self.out, r"The backup from before the update is /.*/backups/wx-")

    def test_keep_deletes_only_its_own_oldest(self):
        self.set_up()
        folder = f"{self.repo}/nightly"
        for day in ("01", "02", "03"):
            os.makedirs(f"{folder}/wx-2026-01-{day}-030000")
            open(f"{folder}/wx-2026-01-{day}-030000/checksums", "w").close()
        for other in ("wx-2025-01-01-030000", "photos", "wx-notes"):
            os.makedirs(f"{folder}/{other}")
        self.put("no-dump")
        self.fails("backup", "nightly", "--keep", "2")
        self.assertIn("There's no new backup.", self.out)
        self.assertEqual(len(self.backups("nightly")), 6)
        os.remove(f"{self.state}/no-dump")
        self.ok("backup", "nightly", "--keep", "2")
        left = self.backups("nightly")
        self.assertEqual(left[:3], ["photos", "wx-2025-01-01-030000", "wx-2026-01-03-030000"])
        self.assertEqual(len(left), 5)
        self.fails("backup", "nightly", "--keep", "0")
        # The server not hearing of it doesn't make the backup fail.
        self.put("no-record")
        self.ok("backup", "nightly")
        self.assertIn("Couldn't tell the server", self.out)

    def test_nightly_backups_keep_the_lines_already_in_cron(self):
        self.set_up()
        self.put("cron", "5 4 * * * /usr/bin/other\n")
        self.ok("backup", "--nightly")
        self.ok("backup", "nightly", "--nightly", "--keep", "7")
        self.assertEqual(self.get("cron"), "5 4 * * * /usr/bin/other\n"
                         f"0 3 * * * '{self.repo}/bin/self-host' backup '{self.repo}/nightly' --keep 7 > '{self.repo}/backup.log' 2>&1\n")
        self.assertIn("your crontab", self.out)
        self.put("denied")
        self.ok("backup", "--nightly")
        self.assertIn("sudo crontab -", self.get("calls"))
        self.assertIn("root's crontab", self.out)

    def test_nightly_without_crontab_shows_the_command_for_another_scheduler(self):
        self.set_up()
        # Nowhere on this machine's PATH: only the stand-ins, and what the script itself needs.
        tools = self.env["PATH"].split(":")[0]
        os.remove(f"{tools}/crontab")
        for folder in ("/usr/bin", "/bin", "/usr/sbin", "/sbin"):
            for name in os.listdir(folder):
                if name != "crontab" and not os.path.exists(f"{tools}/{name}"):
                    os.symlink(f"{folder}/{name}", f"{tools}/{name}")
        self.env["PATH"] = tools
        self.put("denied")
        self.fails("backup", "--nightly", "--keep", "7")
        self.assertEqual(len(self.backups()), 1)
        self.assertIn("every night, as root:\n"
                      f"  '{self.repo}/bin/self-host' backup '{self.repo}/backups' --keep 7 > '{self.repo}/backup.log' 2>&1\n", self.out)

    def test_a_failed_build_shows_the_end_of_its_output(self):
        self.put("no-build")
        self.fails("setup", "--address", "192.0.2.20", *self.ports)
        self.assertIn("a lot of output\nCouldn't build the server.", self.out)
        os.remove(f"{self.state}/no-build")
        self.set_up()
        self.assertNotIn("a lot of output", self.out)

    def test_update_backs_up_first(self):
        self.set_up()
        self.put("calls")
        self.ok("update")
        calls = self.get("calls")
        self.assertTrue(calls.index("pg_dump") < calls.index("git pull --ff-only") < calls.index("compose build") < calls.index("compose up -d --wait"))
        self.assertEqual(len(self.backups()), 1)

    def newest(self, files):
        """What GitHub would send: these files in one folder, the commit in the header."""
        with tarfile.open(f"{self.state}/new.tar.gz", "w:gz", format=tarfile.PAX_FORMAT, pax_headers={"comment": "abcdef1234567890abcdef1234567890abcdef12"}) as tar:
            for path, text in files.items():
                info = tarfile.TarInfo("wxnderlist-main/" + path)
                info.size, info.mode = len(text.encode()), 0o755 if path.startswith("bin/") else 0o644
                tar.addfile(info, io.BytesIO(text.encode()))

    def without_git(self):
        """A server set up from a download, with the old version's files, and a new version to get."""
        os.rmdir(f"{self.repo}/.git")
        self.set_up()
        os.makedirs(f"{self.repo}/server")
        for path, text in {"server/old.ex": "old", "Dockerfile": "old", "mine.txt": "mine", "compose.override.yaml": "mine"}.items():
            with open(f"{self.repo}/{path}", "w") as f:
                f.write(text)
        self.newest({**self.whole, "server/new.ex": "new", "Dockerfile": "new", ".env": "not this one"})
        self.put("calls")

    @property
    def whole(self):
        """The real script and compose file, as a download has them."""
        paths = ["bin/self-host", "compose.yaml"] + [f"bin/self-host.d/{n}" for n in os.listdir(f"{REPO}/bin/self-host.d")]
        found = {}
        for path in paths:
            with open(f"{REPO}/{path}") as f:
                found[path] = f.read()
        return found

    def update_fails(self):
        shutil.rmtree(f"{self.repo}/backups", ignore_errors=True)
        self.fails("update")

    def tree(self):
        found = {}
        for path in ("server/old.ex", "server/new.ex", "Dockerfile", "mine.txt", "compose.override.yaml"):
            if os.path.exists(f"{self.repo}/{path}"):
                with open(f"{self.repo}/{path}") as f:
                    found[path] = f.read()
        return found

    OLD = {"server/old.ex": "old", "Dockerfile": "old", "mine.txt": "mine", "compose.override.yaml": "mine"}
    NEW = {"server/new.ex": "new", "Dockerfile": "new", "mine.txt": "mine", "compose.override.yaml": "mine"}

    def test_update_without_git_downloads_the_newest_version(self):
        self.without_git()
        settings = self.env_file()
        self.ok("update")
        calls = self.get("calls")
        self.assertNotIn("git ", calls)
        self.assertTrue(calls.index("pg_dump") < calls.index("main.tar.gz") < calls.index("compose build --build-arg GIT_SHA=abcdef1") < calls.index("compose up -d --wait"))
        # The old version's files are gone, people's own and the settings and backups aren't.
        self.assertEqual(self.tree(), self.NEW)
        self.assertEqual(self.env_file(), settings)
        self.assertEqual(len(self.backups()), 1)
        self.assertEqual(os.stat(f"{self.repo}/server/new.ex").st_mode & 0o777, 0o644)
        self.assertTrue(os.access(f"{self.repo}/bin/self-host", os.X_OK))
        # And again, from that version (a backup's name has its second).
        shutil.rmtree(f"{self.repo}/backups")
        self.ok("update")
        self.assertEqual(self.tree(), self.NEW)
        self.ok("update", "--undo")
        self.assertEqual((self.tree(), self.env_file()), (self.NEW, settings))

    def test_update_without_git_goes_back(self):
        self.without_git()
        # Nothing to get, or not Wxnderlist: nothing changes.
        os.rename(f"{self.state}/new.tar.gz", f"{self.state}/kept")
        self.update_fails()
        self.assertIn("still running the old one", self.out)
        self.newest({"index.html": "a page"})
        self.update_fails()
        self.assertEqual(self.tree(), self.OLD)
        self.assertNotIn("compose build", self.get("calls"))
        os.rename(f"{self.state}/kept", f"{self.state}/new.tar.gz")
        # It doesn't build: the old files are back by themselves.
        self.put("fail", "compose build")
        self.update_fails()
        self.assertIn("The old version's files are back", self.out)
        self.assertEqual(self.tree(), self.OLD)
        # It doesn't start: --undo puts them back.
        self.put("fail", "compose up -d --wait")
        self.update_fails()
        self.assertIn("bin/self-host update --undo", self.out)
        self.assertNotIn("git checkout", self.out)
        self.assertEqual(self.tree(), self.NEW)
        self.put("fail")
        self.put("calls")
        self.ok("update", "--undo")
        self.assertEqual(self.tree(), self.OLD)
        self.assertIn("compose build", self.get("calls"))
        self.fails("update", "--undo")
        self.assertIn("Nothing was changed.", self.out)

    def test_export_for_one_container(self):
        self.set_up()
        self.ok("export", "out")
        self.assertEqual(sorted(os.listdir(f"{self.repo}/out")), ["database.dump", "files.tar", "secret_key_base"])
        with open(f"{self.repo}/out/secret_key_base") as f:
            self.assertEqual(f.read().strip(), self.env_file()["SECRET_KEY_BASE"])
        self.assertEqual(os.stat(f"{self.repo}/out").st_mode & 0o777, 0o700)
        self.assertIn("still running", self.out)
        self.fails("export", "out")
        self.assertIn("already there", self.out)
        self.ok("stop")
        self.put("files-said", "files 4 missing 1\n")
        self.ok("export", "stopped")
        self.assertNotIn("still running", self.out)
        self.assertIn("1 of 4 files aren't in storage", self.out)
        self.put("fail", "pg_dump")
        self.fails("export", "none")
        self.assertFalse([n for n in os.listdir(self.repo) if n.startswith("none")])

    def test_undo_is_gits_where_there_is_git(self):
        self.set_up()
        self.fails("update", "--undo")
        self.assertIn("git checkout", self.out)

    def test_docker_compose_too_old(self):
        for version, works in [("2.17.3", False), ("v2.19.1", False), ("1.29.2", False), ("2.20.1-72806", True), ("v2.23.0", True), ("2.24.6+ds1-0ubuntu1", True), ("5.8.1", True), ("dev", True)]:
            with self.subTest(version):
                self.put("compose-version", version + "\n")
                self.put("calls")
                if works:
                    self.set_up()
                else:
                    self.fails("setup", "--address", "192.0.2.20", *self.ports)
                    self.assertRegex(self.out, r"version \d+\.\d+\. Wxnderlist needs 2\.20 or newer\. Nothing was changed\.")
                    self.assertNotRegex(self.get("calls"), "compose (build|up)")

    def test_the_compose_file_works_with_the_oldest_compose(self):
        """Settings written inside compose.yaml need Docker Compose 2.23.1; a file shared into the
        container doesn't work wherever Docker runs. So Garage's are in its image."""
        with open(f"{REPO}/compose.yaml") as f:
            compose = f.read()
        self.assertNotRegex(compose, r"(?m)^\s*(configs|content|dockerfile_inline):|^\s*- \.{1,2}/")
        self.assertIn("build: ./garage\n", compose)

    def test_no_container_fills_the_disk_with_its_log(self):
        with open(f"{REPO}/compose.yaml") as f:
            compose = f.read()
        self.assertRegex(compose, r"max-size: \d+m\n +max-file:")
        services = compose.split("\nservices:\n")[1].split("\nvolumes:\n")[0]
        names = re.findall(r"(?m)^  [a-z]+:$", services)
        self.assertEqual(services.count("    logging: *logging\n"), len(names), names)
        with open(f"{REPO}/docs/self-hosting.md") as f:
            guide = f.read()
        self.assertEqual(guide.count("docker run -d"), guide.count("--log-opt max-size="))

    # --- messages

    def test_email_addresses_reach_the_server_as_data(self):
        self.set_up()
        self.put("reply", "Sent a test email.\n")
        self.ok("test-email", 'ann"#{x}@example.com')
        self.assertIn('Wx.Release.send_test_email(Base.decode64!("YW5uIiN7eH1AZXhhbXBsZS5jb20="))', self.get("calls"))
        self.put("reply", "Push isn't set up, so nothing was sent.\n")
        self.fails("test-push", "ann@example.com")
        self.assertIn("Push isn't set up", self.out)

    # --- the docs

    def test_the_guide_and_the_skill_name_every_command(self):
        with open(f"{REPO}/bin/self-host") as f:
            commands = set(re.findall(r"^#   bin/self-host ([a-z-]+)", f.read(), re.M))
        self.assertGreaterEqual(len(commands), 9)
        skill = f"{REPO}/.claude/skills/self-host"
        for paths in (["docs/self-hosting.md"], [f"{skill}/{name}" for name in sorted(os.listdir(skill))]):
            text = ""
            for path in paths:
                with open(os.path.join(REPO, path)) as f:
                    text += f.read()
            for command in commands:
                self.assertTrue(re.search(rf"bin/self-host {command}\b", text), f"{paths[0]} doesn't mention bin/self-host {command}")
            for command in re.findall(r"bin/self-host ([a-z-]+)", text):
                self.assertIn(command, commands | {"help"}, f"{paths[0]} names a command that isn't there")


if __name__ == "__main__":
    unittest.main()
