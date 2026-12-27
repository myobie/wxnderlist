#!/usr/bin/env python3
"""bin/security-review: what the model may do, and telling a whole report from one cut off."""
import importlib.machinery, importlib.util, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("security_review", os.path.join(HERE, "security-review"))
review = importlib.util.module_from_spec(importlib.util.spec_from_loader("security_review", loader))
sys.dont_write_bytecode = True
loader.exec_module(review)


def finish(reason, read=10, cached=20, written=5):
    return {"part": {"type": "step-finish", "reason": reason, "tokens": {"input": read, "output": written, "reasoning": 0, "cache": {"read": cached, "write": 0}}}}


class SecurityReview(unittest.TestCase):
    def reading(self, *events):
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as f:
            f.write("not json\n" + "\n".join(json.dumps(e) for e in events))
            f.flush()
            return review.read(f.name)

    def test_only_reading_is_allowed(self):
        permission = review.config(["m"])["permission"]
        self.assertEqual(permission["*"], "deny")
        self.assertEqual({k for k, v in permission.items() if v != "deny"}, {"read", "grep", "glob", "list"})
        self.assertEqual(permission["read"]["*.env"], "deny")

    def test_a_report_that_was_cut_off_is_not_done(self):
        text = {"part": {"type": "text", "text": "Looking at the rest."}}
        self.assertTrue(self.reading(finish("tool-calls"), text, finish("stop"))["whole"])
        self.assertFalse(self.reading(text, finish("tool-calls"))["whole"])
        self.assertFalse(self.reading(text, finish("stop"), {"type": "error", "error": {"message": "usage limit"}})["whole"])
        self.assertIn("NOT FINISHED", review.line("sync-m", self.reading(text)))

    def test_the_report_is_kept_when_it_says_more_after_it(self):
        said = lambda t: {"part": {"type": "text", "text": t}}
        self.assertEqual(self.reading(said("# Findings"), said("Shall I fix them?"), finish("stop"))["text"], "# Findings\n\nShall I fix them?")

    def test_tokens_add_up(self):
        result = self.reading(finish("tool-calls"), finish("stop"))
        self.assertEqual(dict(result["tokens"]), {"read": 20, "cached": 40, "written": 10})
        self.assertAlmostEqual(review.cost("sync-glm-5.4-cloud", {"read": 1e6, "cached": 1e6, "written": 1e6}), 6.06)

    def test_every_area_has_a_prompt(self):
        self.assertGreaterEqual(len(review.areas()), 6)
        for area in review.areas():
            self.assertIn("Look for:", review.prompt(area, []))

    @unittest.skipUnless(sys.platform == "darwin", "a Mac's sandbox")
    def test_the_sandbox_shuts_the_home_folder_but_the_runs(self):
        with tempfile.TemporaryDirectory() as folder:
            home = os.path.realpath(folder)
            run = os.path.join(home, "run")
            os.makedirs(run)
            for path in [os.path.join(home, "key"), os.path.join(run, "code")]:
                open(path, "w").write("x")
            profile = os.path.join(run, "sandbox.sb")
            open(profile, "w").write(review.sandbox(home, run))
            ok = lambda *c: subprocess.run(["sandbox-exec", "-f", profile, *c], capture_output=True).returncode == 0
            self.assertTrue(ok("/bin/cat", os.path.join(run, "code")))
            self.assertTrue(ok("/usr/bin/touch", os.path.join(run, "report")))
            self.assertFalse(ok("/bin/cat", os.path.join(home, "key")))
            self.assertFalse(ok("/usr/bin/touch", os.path.join(home, "new")))


if __name__ == "__main__":
    unittest.main()
