import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class AutoHealTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.file = self.root / "app/Main.swift"
        self.file.parent.mkdir()
        self.file.write_text("func bad() {}\n")
        self.enterContext(patch.multiple(a, WORKSPACE_DIR=self.root, SNAPSHOTS_DIR=self.root / "snaps",
                                         _HEAL_REVIEWS={}))
        self.logs = self.enterContext(patch.object(a, "_fetch_github_run_failure_logs", return_value={
            "failed_jobs": [{"log_tail": "/home/runner/work/demo/demo/Main.swift:1:6: error: bad"}]}))
        self.enterContext(patch.object(a, "fetch_ollama_tags", return_value=(True, ["coder"], {})))
        self.model = self.enterContext(patch.object(a, "_agent_llm_call", return_value=self.reply()))
        self.args = dict(repo="user/demo", run_id=12, project_dir="app", github_token="example-value")

    def reply(self, new="good", path="Main.swift"):
        return json.dumps(dict(tool="patch_file", args=dict(path=path, old_text="bad", new_text=new)))

    def heal(self, **kw):
        return a.autoheal(a.AutoHealRequest(**(self.args | kw)))

    def test_parsing(self):
        for log, name in [
            ("A.swift:7:3: error: invalid", "A.swift"),
            ("e: file:///tmp/B.kt:7:2 Unresolved reference", "/tmp/B.kt"),
            ("e: C.kt: (7, 1): syntax", "C.kt"),
            ("Build file '/tmp/build.gradle' line: 7", "/tmp/build.gradle"),
            ("build.gradle.kts:7:1: error: invalid", "build.gradle.kts"),
            ("lib/main.dart:7:4: Error: undefined", "lib/main.dart"),
            ("[flutter] Error: lib/ui.dart:7:2: Error: invalid", "lib/ui.dart"),
            ("##[error]file=ios/A.swift,line=7,col=2::invalid", "ios/A.swift"),
        ]:
            with self.subTest(log=log):
                d = a._heal_error("A.swift:1:2: warning: skip\n" + log + "\nZ.swift:9:1: error: last")
                self.assertEqual((d["file"], d["line"]), (name, 7))

    def test_latest_then_approve_once(self):
        with patch.object(a, "_github_api_request", return_value=(200, {"workflow_runs": [{"id": 55}]})) as api:
            r = self.heal(run_id=None)
        self.assertIn("status=failure", api.call_args.args[1])
        self.assertEqual(r["run_id"], 55)
        self.assertEqual(r["status"], "pending_review")
        self.assertIn("+func good()", r["diffs"][0]["diff"])
        self.assertIn("bad", self.file.read_text())
        review = a.AutoHealReview(review_id=r["review_id"])
        a.autoheal_approve(review)
        self.assertIn("good", self.file.read_text())
        with self.assertRaises(a.HTTPException):
            a.autoheal_approve(review)

    def test_retry_and_reject(self):
        self.model.side_effect = [self.reply("{"), self.reply()]
        r = self.heal(max_attempts=2)
        self.assertEqual(r["attempts"], 2)
        a.autoheal_reject(a.AutoHealReview(review_id=r["review_id"]))
        self.assertEqual(self.file.read_text(), "func bad() {}\n")

    def test_exhaustion_and_bounds(self):
        for n in (0, 4):
            with self.assertRaises(ValueError):
                self.heal(max_attempts=n)
        self.model.return_value = self.reply("{")
        with self.assertRaises(a.HTTPException):
            self.heal(max_attempts=3)
        self.assertEqual(self.model.call_count, 3)
        self.assertFalse(a._HEAL_REVIEWS)
        self.assertEqual(self.file.read_text(), "func bad() {}\n")

    def test_conflict(self):
        r = self.heal()
        self.file.write_text("edited")
        with self.assertRaises(a.HTTPException) as err:
            a.autoheal_approve(a.AutoHealReview(review_id=r["review_id"]))
        self.assertEqual(err.exception.status_code, 409)
        self.assertEqual(self.file.read_text(), "edited")

    def test_boundaries(self):
        for path in ("../app", "/app", "."):
            with self.assertRaises(a.HTTPException):
                self.heal(project_dir=path)
        for reply in (self.reply(path="../Main.swift"), self.reply("a"*33000), self.reply(path="/Main.swift")):
            self.model.return_value = reply
            with self.assertRaises(a.HTTPException):
                self.heal(max_attempts=1)
        self.model.return_value = self.reply()
        original = Path.is_symlink
        with patch.object(Path, "is_symlink", lambda item: item == self.file or original(item)):
            with self.assertRaisesRegex(ValueError, "Symlink"):
                a._heal_path("app/Main.swift")
            with self.assertRaises(a.HTTPException):
                self.heal(max_attempts=1)
        self.assertIn("bad", self.file.read_text())

    def test_real_symlink_boundary(self):
        target = self.root / "other"
        self.file.rename(target)
        try:
            self.file.symlink_to(target)
        except OSError as exc:
            if getattr(exc, "winerror", None) == 1314:
                self.skipTest("Windows does not grant real symlink creation")
            raise
        with self.assertRaisesRegex(ValueError, "Symlink"):
            a._heal_path("app/Main.swift")
        with self.assertRaises(a.HTTPException):
            self.heal(max_attempts=1)
        self.assertIn("bad", target.read_text())

    def test_zip_slip(self):
        snap = a._create_workspace_snapshot("app")
        with zipfile.ZipFile(self.root / "snaps" / (snap["snapshot_id"] + ".zip"), "a") as z:
            z.writestr("../escape", "unsafe")
        with patch.object(a, "_create_workspace_snapshot", return_value=snap):
            with self.assertRaises(a.HTTPException):
                self.heal()
        self.assertFalse((self.root / "escape").exists())
        self.model.assert_not_called()

    def test_redaction(self):
        self.logs.return_value["failed_jobs"][0]["log_tail"] += " example-value Bearer private-marker"
        r = self.heal()
        for value in ("example-value", "private-marker"):
            self.assertNotIn(value, str(r) + str(self.model.call_args))

    def test_incomplete_snapshot(self):
        with patch.object(a, "_MAX_SNAPSHOT_FILES", 0):
            with self.assertRaises(a.HTTPException) as error:
                self.heal()
        self.assertEqual(error.exception.status_code, 413)
        self.model.assert_not_called()

    def test_preserve_crlf(self):
        self.file.write_bytes(b"func bad() {}\r\n")
        result = self.heal()
        a.autoheal_approve(a.AutoHealReview(review_id=result["review_id"]))
        self.assertEqual(self.file.read_bytes(), b"func good() {}\r\n")

    def test_routes_and_contract(self):
        routes = {route.path: route for route in a.app.routes if route.path.startswith("/api/app/autoheal")}
        self.assertEqual(set(routes), {"/api/app/autoheal" + suffix for suffix in ("", "/approve", "/reject")})
        for route in routes.values():
            self.assertEqual(route.methods, {"POST"})
            self.assertIn(a.verify_token, [dep.call for dep in route.dependant.dependencies])
        self.assertEqual(set(a.AutoHealRequest.model_fields),
                         {"repo", "run_id", "project_dir", "github_token", "max_attempts"})
        self.assertEqual(set(a.AutoHealReview.model_fields), {"review_id"})
        result = self.heal()
        self.assertEqual(set(result), {"run_id", "status", "attempts", "review_id", "snapshot_id", "diagnosis", "diffs"})
        self.assertEqual(set(result["diagnosis"]), {"file", "line", "message"})
        self.assertEqual(set(result["diffs"][0]), {"path", "diff"})
