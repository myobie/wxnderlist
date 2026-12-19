#!/usr/bin/env python3
"""files-backup/copy, with the real rclone on folders of made-up files (make test-bin)."""
import http.server, os, shutil, subprocess, tempfile, threading, unittest

COPY = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "files-backup", "copy")


@unittest.skipUnless(shutil.which("rclone"), "needs rclone (bin/setup-mac)")
class FilesBackup(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.source, self.to = f"{self.dir}/from", f"{self.dir}/to"
        os.makedirs(self.source)
        os.makedirs(self.to)
        self.asked = asked = []

        class Heartbeat(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                asked.append(self.path)
                self.send_response(200)
                self.end_headers()

            def log_message(self, *_):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Heartbeat)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.heartbeat = f"http://127.0.0.1:{server.server_port}/beat"

    def put(self, name, text="made up"):
        os.makedirs(os.path.dirname(f"{self.source}/{name}"), exist_ok=True)
        with open(f"{self.source}/{name}", "w") as f:
            f.write(text)

    def copy(self, *args, **env):
        env = {**os.environ, "FROM": self.source, "TO": self.to, "HEARTBEAT_URL": self.heartbeat, "RCLONE_CONFIG": "/dev/null", **env}
        r = subprocess.run([COPY, *args], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.out = r.stdout
        return r.returncode

    def files(self, under):
        """Name (without the date, for deleted) → text."""
        found = {}
        for folder, _, names in os.walk(f"{self.to}/{under}"):
            for n in names:
                path = os.path.join(folder, n)
                key = os.path.relpath(path, f"{self.to}/{under}")
                with open(path) as f:
                    found[key.split("/", 1)[1] if under == "deleted" else key] = f.read()
        return found

    def test_new_files_are_copied_and_deleted_ones_kept_aside(self):
        self.put("files/a", "one")
        self.put("files/b", "two")
        self.put("avatars/with space", "face")
        self.assertEqual(self.copy(), 0, self.out)
        self.assertEqual(self.files("current"), {"files/a": "one", "files/b": "two", "avatars/with space": "face"})
        self.assertIn("OK: 3 files", self.out)
        os.remove(f"{self.source}/files/a")
        self.put("files/c", "three")
        self.assertEqual(self.copy(), 0, self.out)
        self.assertEqual(self.files("current"), {"files/b": "two", "files/c": "three", "avatars/with space": "face"})
        self.assertEqual(self.files("deleted"), {"files/a": "one"})
        self.assertIn("1 moved to deleted", self.out)
        self.assertEqual(self.asked, ["/beat", "/beat"])

    def test_nothing_yet_and_then_the_last_file_deleted_on_purpose(self):
        self.assertEqual(self.copy(), 0, self.out)
        self.put("files/a")
        self.assertEqual(self.copy(), 0, self.out)
        os.remove(f"{self.source}/files/a")
        self.assertEqual(self.copy(ALLOW_DELETIONS="yes"), 0, self.out)
        self.assertEqual((self.files("current"), self.files("deleted")), ({}, {"files/a": "made up"}))

    def test_an_emptied_bucket_changes_nothing_and_fails(self):
        self.put("files/a", "one")
        self.assertEqual(self.copy(), 0, self.out)
        shutil.rmtree(f"{self.source}/files")
        self.assertEqual(self.copy(), 1)
        self.assertIn("1 of the copy's 1 files are gone", self.out)
        self.assertEqual((self.files("current"), self.files("deleted")), ({"files/a": "one"}, {}))
        self.assertEqual(self.asked[-1], "/beat/fail")

    def test_many_gone_or_damaged_at_once_moves_nothing_but_copies_new_files(self):
        for i in range(300):
            self.put(f"files/{i}", "x" * 10)
        self.assertEqual(self.copy(), 0, self.out)
        for i in range(40):
            os.remove(f"{self.source}/files/{i}")
        for i in range(40, 60):
            self.put(f"files/{i}", "damaged")
        self.put("files/new")
        self.assertEqual(self.copy(), 1)
        current = self.files("current")
        self.assertEqual((len(current), current["files/0"], current["files/50"], current["files/new"]), (301, "x" * 10, "x" * 10, "made up"))
        self.assertEqual(self.files("deleted"), {})
        # It was meant.
        self.assertEqual(self.copy(ALLOW_DELETIONS="yes"), 0, self.out)
        self.assertEqual((len(self.files("current")), len(self.files("deleted"))), (261, 60))

    def test_an_ordinary_nights_deletions_go_through(self):
        for i in range(60):
            self.put(f"files/{i}")
        self.assertEqual(self.copy(), 0, self.out)
        for i in range(50):
            os.remove(f"{self.source}/files/{i}")
        self.assertEqual(self.copy(), 0, self.out)
        self.assertEqual((len(self.files("current")), len(self.files("deleted"))), (10, 50))

    def test_a_source_or_a_copy_it_cant_reach_fails(self):
        self.put("files/a")
        self.assertNotEqual(self.copy(FROM=f"{self.dir}/nowhere"), 0)
        self.assertNotEqual(self.copy(TO="nosuch:bucket"), 0)
        self.assertEqual(self.asked, ["/beat/fail", "/beat/fail"])

    def test_a_heartbeat_it_cant_reach_is_a_failure(self):
        self.put("files/a")
        self.assertEqual(self.copy(HEARTBEAT_URL="http://127.0.0.1:1/beat"), 1)
        self.assertEqual(self.copy(HEARTBEAT_URL=""), 0, self.out)

    def test_verify_reads_both_sides(self):
        self.put("files/a", "one")
        self.put("files/b", "two")
        self.assertEqual(self.copy(), 0, self.out)
        self.assertEqual(self.copy("verify"), 0, self.out)
        with open(f"{self.to}/current/files/b", "w") as f:
            f.write("tw0")
        self.assertNotEqual(self.copy("verify"), 0)
        self.assertEqual(self.asked, ["/beat"])


if __name__ == "__main__":
    unittest.main()
