#!/usr/bin/env python3
"""bin/release-helpers/r2-upload with made-up keys and a stand-in for curl that keeps the "bucket" in a
folder: what goes where, and what it refuses. Run by `make test-bin`."""
import hashlib, json, os, re, subprocess, tempfile, unittest

HELPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "release-helpers/r2-upload")
CURL = r'''#!/usr/bin/env python3
import os, shutil, sys
args, bucket = sys.argv[1:], os.environ["BUCKET_FOLDER"]
assert sys.stdin.read() == 'user = "id:made-up-secret"\n' and "made-up-secret" not in " ".join(args)
path = os.path.join(bucket, args[-1].split("/wx-downloads/", 1)[1])
swap = os.environ.get("SWAP")
if swap and not os.path.islink(swap):  # someone swaps the file while it's being sent
    os.remove(swap); os.symlink(os.environ["SECRET"], swap)
code = 200
if "--head" in args:
    code = 200 if os.path.exists(path) else 404
elif "--upload-file" in args:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    shutil.copyfile(args[args.index("--upload-file") + 1], path)
else:
    source = next(a for a in args if a.startswith("x-amz-copy-source: ")).split("/wx-downloads/", 1)[1]
    shutil.copyfile(os.path.join(bucket, source), path)
print(code, end="")
'''


class R2Upload(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = os.path.realpath(folder.name)
        self.drop, self.bucket = self.at("drop"), self.at("bucket")
        os.mkdir(self.drop), os.mkdir(self.bucket)
        self.put(self.at("keys"), "R2_ACCESS_KEY_ID=id\nR2_SECRET_ACCESS_KEY=made-up-secret\nR2_ENDPOINT=https://r2.invalid\n")
        self.put(self.at("curl"), CURL)
        with open(HELPER) as f: script = f.read().replace("/usr/bin/curl", self.at("curl"))
        for name, value in [("KEYS", self.at("keys")), ("DROP", self.drop)]:
            script, n = re.subn(rf"(?m)^{name}=\S+", f"{name}={value}", script)
            self.assertEqual(n, 1)
        self.put(self.at("helper"), script)
        for f in ["curl", "helper"]:
            os.chmod(self.at(f), 0o755)

    def at(self, name): return os.path.join(self.dir, name)

    def put(self, path, text):
        with open(path, "w") as f: f.write(text)
        return path

    def run_it(self, path, owner=None, **env):
        # The helper sets its own PATH, which has python3 for the stand-in.
        env = {"BUCKET_FOLDER": self.bucket, "SECRET": self.at("keys"), "SUDO_UID": str(os.getuid() if owner is None else owner), **env}
        return subprocess.run([self.at("helper"), path], env=env, capture_output=True, text=True)

    def there(self):
        """What's in the bucket: each object's name and contents."""
        found = {}
        for folder, _, files in os.walk(self.bucket):
            for name in files:
                path = os.path.join(folder, name)
                with open(path) as f: found[os.path.relpath(path, self.bucket)] = f.read()
        return found

    def test_an_android_release(self):
        apk = self.put(os.path.join(self.drop, "Wxnderlist-1.0-1798447955.apk"), "the app")
        latest = json.dumps({"build": 1798447955, "url": "Wxnderlist-1.0-1798447955.apk", "sha256": hashlib.sha256(b"the app").hexdigest()})
        feed = self.put(os.path.join(self.drop, "android-1798447955.json"), latest)
        self.assertEqual(self.run_it(feed).returncode, 65)  # its APK isn't there yet
        self.assertEqual(self.there(), {})
        self.assertEqual(self.run_it(apk).stdout, "https://downloads.wxlist.app/android/Wxnderlist-1.0-1798447955.apk\n")
        self.assertEqual(self.run_it(apk).returncode, 73)   # never changed
        self.assertEqual(self.run_it(feed).returncode, 0)
        self.assertEqual(self.there(), {"android/Wxnderlist-1.0-1798447955.apk": "the app", "android/Wxnderlist.apk": "the app", "android/latest.json": latest})

    def test_a_mac_release(self):
        app = self.put(os.path.join(self.drop, "Wxnderlist-1.0-202612280900.zip"), "the app")
        text = '<enclosure url="https://downloads.wxlist.app/mac/Wxnderlist-1.0-202612280900.zip"/>'
        feed = self.put(os.path.join(self.drop, "appcast-202612280900.xml"), text)
        self.assertEqual(self.run_it(feed).returncode, 65)
        self.assertEqual([self.run_it(app).returncode, self.run_it(app).returncode, self.run_it(feed).returncode], [0, 73, 0])
        self.assertEqual(self.there(), {"mac/Wxnderlist-1.0-202612280900.zip": "the app", "mac/Wxnderlist.zip": "the app", "mac/appcast.xml": text})

    def test_only_a_plain_file_of_yours_from_the_drop_folder(self):
        name = "Wxnderlist-1.0-1798447955.apk"
        path = os.path.join(self.drop, name)
        self.assertEqual(self.run_it(self.put(self.at(name), "x")).returncode, 64)
        self.assertEqual(self.run_it(path).returncode, 66)
        os.symlink(self.at("keys"), path)
        self.assertEqual(self.run_it(path).returncode, 66)
        os.remove(path); os.mkfifo(path)
        self.assertEqual(self.run_it(path).returncode, 66)
        os.remove(path); self.put(path, "x")
        self.assertEqual(self.run_it(path, owner=os.getuid() + 1).returncode, 66)
        for odd in ["Wxnderlist-1 0-1798447955.apk", "Wxnderlist-{a,b}-1798447955.apk", "Wxnderlist-1.0-2612.apk", "notes.txt"]:
            self.assertEqual(self.run_it(self.put(os.path.join(self.drop, odd), "x")).returncode, 64, odd)
        self.assertEqual(self.there(), {})

    def test_a_file_swapped_while_its_sent_changes_nothing(self):
        path = self.put(os.path.join(self.drop, "Wxnderlist-1.0-1798447955.apk"), "the app")
        self.assertEqual(self.run_it(path, SWAP=path).returncode, 0)
        self.assertTrue(os.path.islink(path))
        self.assertEqual(self.there(), {"android/Wxnderlist-1.0-1798447955.apk": "the app"})


if __name__ == "__main__":
    unittest.main()
