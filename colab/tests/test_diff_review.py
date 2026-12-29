"""Offline file review and PR approval tests."""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import agent_core as core
import colab_agent as a


class DiffReviewTests(unittest.TestCase):
    def setUp(self):
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = self.directory / "source"
        self.root.mkdir()
        self.project = core.Project(self.root)
        self.run = "agent_1234567890"
        for name, before, after in (("a.py", "a = 1\n", "a = 2\n"), ("b.py", "b = 1\n", "b = 2\n")):
            (self.root / name).write_bytes(before.encode())
            self.project.save(name, before, after)
        self.finalize()

    def finalize(self):
        (self.directory / "task.json").write_text(json.dumps({"review": "ok", "base": {
            "branch": "lab-phase-4", "sha": "a" * 40}}), encoding="utf-8")
        (self.directory / "ColabDeck.patch").write_bytes(self.project.diff().encode())

    def test_file_manifest_and_pagination(self):
        manifest = core.review_manifest(self.directory, self.run)
        self.assertEqual([x["path"] for x in manifest["files"]], ["a.py", "b.py"])
        self.assertEqual(manifest["files"][0]["additions"], 1)
        self.assertEqual(manifest["files"][0]["deletions"], 1)
        data = core.review_file(self.directory, self.run, manifest["digest"], "b.py", 0)
        self.assertIn("+b = 2", data["content"])
        self.assertNotIn("a = 2", data["content"])
        with self.assertRaises(ValueError):
            core.review_file(self.directory, self.run, "0" * 64, "b.py", 0)

    def test_selection_is_non_destructive_and_bound(self):
        manifest = core.review_manifest(self.directory, self.run)
        selected = core.selection_preview(self.directory, self.run, manifest["digest"], ["a.py"], ["b.py"],
                                          build_branch=False, create_pr=True)
        self.assertEqual(selected["branch"], "review/agent-1234567890")
        self.assertEqual(selected["files"], ["a.py"])
        self.assertEqual(selected["rejected_files"], ["b.py"])
        self.assertEqual(set(selected["changes"]), {"a.py"})
        self.assertEqual((self.root / "b.py").read_text(), "b = 2\n")
        self.assertNotEqual(selected["digest"], manifest["digest"])
        for accepted, rejected in (([], ["a.py", "b.py"]), (["a.py"], []),
                                   (["a.py", "a.py"], ["b.py"]), (["a.py"], ["a.py", "b.py"])):
            with self.assertRaises(ValueError):
                core.selection_preview(self.directory, self.run, manifest["digest"], accepted, rejected,
                                       build_branch=False, create_pr=True)

    def test_stale_patch_and_protected_target(self):
        manifest = core.review_manifest(self.directory, self.run)
        (self.root / "a.py").write_text("external")
        with self.assertRaises(ValueError):
            core.selection_preview(self.directory, self.run, manifest["digest"], ["a.py"], ["b.py"],
                                   build_branch=False, create_pr=True)

    def test_notebook_group_atomic(self):
        changes = {"colab/colab_agent.py": ("before", "after"),
                   "colab/ColabDeck_Launcher.ipynb": ("before", "after"),
                   "colab/Kaggle_Launcher.ipynb": ("before", "after"), "a.py": ("a", "b")}
        group = core.review_group(changes)
        self.assertEqual(set(group), set(changes) - {"a.py"})

    def test_pr_only_on_lab_and_draft(self):
        plan = {"repository": core.REPO, "source": "lab-phase-4", "branch": "review/agent-1234567890",
                "base": "a" * 40, "digest": "b" * 64, "create_pr": True}
        api = Mock(side_effect=[
            (200, {"object": {"sha": "a" * 40}}),
            (200, {"object": {"sha": "c" * 40}}),
            (201, {"number": 12, "draft": True, "base": {"ref": "lab-phase-4"},
                   "head": {"ref": plan["branch"], "sha": "c" * 40}}),
        ])
        result = core.create_review_pr(plan, "c" * 40, "sample", api)
        self.assertEqual(result, 12)
        payload = api.call_args.args[3]
        self.assertEqual(payload["base"], "lab-phase-4")
        self.assertTrue(payload["draft"])
        api.reset_mock()
        with self.assertRaises(ValueError):
            core.create_review_pr({**plan, "source": "main"}, "c" * 40, "sample", api)
        api.assert_not_called()

    def test_consent_endpoints_authenticated(self):
        for suffix in ("review-files", "review-file", "review-preview", "publish-review"):
            route = next(r for r in a.app.routes if r.path == "/api/agent/runs/{run_id}/" + suffix)
            self.assertIn(a.verify_token, [d.call for d in route.dependant.dependencies])


    def test_endpoints_require_explicit_single_use_consent(self):
        with patch.object(a, "_develop_directory", return_value=self.directory), \
             patch.dict(a.STATE.agent_runs, {self.run: {"mode": "develop", "status": "completed"}}), \
             patch.object(a, "_REVIEW_CONSENTS", {}), patch.object(a, "_PUBLISHING", set()), \
             patch.object(a, "_github_api_request") as api, \
             patch.object(core, "publish", return_value={"branch": "review/agent-1234567890", "commit": "c"*40}) as publish, \
             patch.object(core, "create_review_pr", return_value=12) as pr:
            manifest = a.review_files(self.run)
            self.assertIn("+a = 2", a.review_file(self.run, manifest["digest"], "a.py")["content"])
            selection = a.ReviewSelection(digest=manifest["digest"], accepted_files=["a.py"],
                                          rejected_files=["b.py"], create_pr=True)
            plan = a.review_preview(self.run, selection)
            self.assertNotIn("changes", plan)
            api.assert_not_called()
            publish.assert_not_called()
            pr.assert_not_called()
            data = dict(nonce=plan["nonce"], digest=plan["digest"], github_token="test-only",
                        approve_push=True, approve_build=True, approve_pr=True)
            for denied in ("approve_pr", "approve_push", "approve_build"):
                with self.assertRaises(a.HTTPException) as caught:
                    a.publish_review(self.run, a.ReviewConsent(**{**data, denied: False}))
                self.assertEqual(caught.exception.status_code, 403)
            publish.assert_not_called()
            pr.assert_not_called()
            result = a.publish_review(self.run, a.ReviewConsent(**data))
            self.assertEqual(result["pr_number"], 12)
            self.assertEqual(result["pr_status"], "created")
            self.assertEqual(set(publish.call_args.args[0]["changes"]), {"a.py"})
            pr.assert_called_once()
            self.assertEqual(json.loads((self.directory/"published.json").read_text()), result)
            with self.assertRaises(a.HTTPException) as caught:
                a.publish_review(self.run, a.ReviewConsent(**data))
            self.assertEqual(caught.exception.status_code, 409)
            publish.assert_called_once()

    def test_stale_approval_and_pr_failure(self):
        with patch.object(a, "_develop_directory", return_value=self.directory), \
             patch.dict(a.STATE.agent_runs, {self.run: {"mode": "develop", "status": "completed"}}), \
             patch.object(a, "_REVIEW_CONSENTS", {}), patch.object(a, "_PUBLISHING", set()), \
             patch.object(core, "publish", return_value={"branch": "review/agent-1234567890", "commit": "c"*40}) as publish, \
             patch.object(core, "create_review_pr", side_effect=ValueError("network")):
            selection = a.ReviewSelection(digest=a.review_files(self.run)["digest"],
                                          accepted_files=["a.py"], rejected_files=["b.py"], create_pr=True)
            old = a.review_preview(self.run, selection)
            current = a.review_preview(self.run, selection)
            def consent(plan):
                return a.ReviewConsent(digest=plan["digest"], nonce=plan["nonce"], github_token="test-only",
                                       approve_push=True, approve_build=True, approve_pr=True)
            with self.assertRaises(a.HTTPException):
                a.publish_review(self.run, consent(old))
            publish.assert_not_called()
            result = a.publish_review(self.run, consent(current))
            self.assertEqual(result["pr_status"], "unconfirmed")
            self.assertNotIn("pr_number", result)
            self.assertTrue((self.directory/"published.json").is_file())

    def test_publish_uploads_only_accepted_file(self):
        manifest = core.review_manifest(self.directory, self.run)
        plan = core.selection_preview(self.directory, self.run, manifest["digest"], ["a.py"], ["b.py"],
                                      build_branch=False, create_pr=False)
        api = Mock(side_effect=[
            (200, {"object": {"sha": plan["base"]}}),
            (200, {"tree": {"sha": "b"*40}}),
            (201, {"sha": "c"*40}),
            (201, {"sha": "d"*40}),
            (201, {"sha": "e"*40}),
            (201, {"ref": "refs/heads/"+plan["branch"], "object": {"sha": "e"*40}}),
        ])
        core.publish(plan, "test-only", api, review_branch=True)
        self.assertEqual(api.call_args_list[2].args[3]["content"], "a = 2\n")
        self.assertEqual([item["path"] for item in api.call_args_list[3].args[3]["tree"]], ["a.py"])
        self.assertEqual(api.call_args_list[-1].args[0], "POST")


    def test_group_cannot_be_split(self):
        changes = {"colab/colab_agent.py": ("before", "after"),
                   "colab/ColabDeck_Launcher.ipynb": ("before", "after"),
                   "colab/Kaggle_Launcher.ipynb": ("before", "after"),
                   "a.py": ("a", "b")}
        reviewed = dict(repository=core.REPO, source="lab-phase-4", base="a"*40,
                        digest="b"*64, changes=changes)
        with self.assertRaisesRegex(ValueError, "notebook payload group"):
            core.selection_preview(self.directory, self.run, reviewed["digest"],
                                   ["a.py", "colab/colab_agent.py"], list(core.NOTEBOOKS),
                                   build_branch=False, create_pr=False, reviewed=reviewed)
        plan = core.selection_preview(self.directory, self.run, reviewed["digest"],
                                     ["a.py"], core.review_group(changes), build_branch=False,
                                     create_pr=False, reviewed=reviewed)
        self.assertEqual(plan["files"], ["a.py"])

    def test_utf8_pages_and_unknown_path(self):
        raw = ("a"*16360 + "\u0639"*20480 + "\\n")
        changes = {"large.py": ("", raw)}
        reviewed = dict(repository=core.REPO, source="lab-phase-4", base="a"*40,
                        digest="b"*64, changes=changes)
        parts, offset = [], 0
        while offset is not None:
            page = core.review_file(self.directory, self.run, reviewed["digest"], "large.py",
                                    offset, reviewed=reviewed)
            parts.append(page["content"])
            offset = page["next_offset"]
        self.assertGreater(len(parts), 1)
        self.assertEqual("".join(parts), core._file_patch("large.py", changes["large.py"]))
        with self.assertRaises(ValueError):
            core.review_file(self.directory, self.run, reviewed["digest"], "../outside", 0, reviewed=reviewed)


    def test_embedded_payload_secret_scanning(self):
        import base64
        import zlib
        def notebook(content, extra=""):
            packed = base64.b64encode(zlib.compress(content.encode())).decode()
            return json.dumps({"cells": [{}, {"source": ['CORE_B64 = "' + packed + '"', "\n" + extra]}]})
        name = core.NOTEBOOKS[0]
        safe = notebook("x = 1")
        self.assertFalse(core.contains_secret(name, safe))
        credential = "AI" + "za" + "x"*36
        self.assertTrue(core.contains_secret(name, notebook(credential)))
        self.assertTrue(core.contains_secret(name, notebook("x = 1", credential)))
        with self.assertRaises(ValueError):
            core._file_patch(name, (safe, notebook(credential)))
