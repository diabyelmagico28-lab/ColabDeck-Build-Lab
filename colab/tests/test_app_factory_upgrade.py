import io
import plistlib
import re
import sys
import tempfile
import unittest
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent  # noqa: E402


class AppFactoryUpgradeTests(unittest.TestCase):
    def test_scaffold_generates_hardened_workflows_and_security_ci(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp)
                res = colab_agent._scaffold_app_project(
                    platform="both",
                    app_name="NovaDeck",
                    bundle_id="com.example.novadeck",
                    subdir="novadeck",
                    description="Integrated mobile app",
                    primary_language="ar",
                )
                self.assertIn(".github/workflows/build-ios-ipa.yml", res["workflows"])
                self.assertIn(".github/workflows/build-android-apk.yml", res["workflows"])
                self.assertIn(".github/workflows/security-scan.yml", res["workflows"])

                proj_yml = (Path(tmp) / "novadeck" / "ios" / "project.yml").read_text(encoding="utf-8")
                self.assertIn("STRIP_INSTALLED_PRODUCT: \"YES\"", proj_yml)
                self.assertIn("DEPLOYMENT_POSTPROCESSING: \"YES\"", proj_yml)

                ios_wf = (Path(tmp) / "novadeck" / ".github" / "workflows" / "build-ios-ipa.yml").read_text(encoding="utf-8")
                self.assertIn("--proto '=https' --tlsv1.2", ios_wf)
                self.assertIn("shasum -a 256 -c -", ios_wf)
                self.assertNotRegex(ios_wf, r"uses:\s+[^\s]+@v\d+\s*$")

                android_wf = (Path(tmp) / "novadeck" / ".github" / "workflows" / "build-android-apk.yml").read_text(encoding="utf-8")
                self.assertIn("assembleDebug bundleDebug", android_wf)
                self.assertIn("Android-AAB", android_wf)
                self.assertNotRegex(android_wf, r"uses:\s+[^\s]+@v\d+\s*$")

                sec_wf = (Path(tmp) / "novadeck" / ".github" / "workflows" / "security-scan.yml").read_text(encoding="utf-8")
                self.assertIn("gitleaks", sec_wf)
                self.assertIn("semgrep", sec_wf)
                self.assertIn("--only-binary :all:", sec_wf)
            finally:
                colab_agent.WORKSPACE_DIR = old_ws

    def test_inspect_ipa_valid_and_detects_ats_and_secrets_without_leaking(self):
        buf = io.BytesIO()
        fake_secret = "".join(["ghp", "_", "A1b2", "C3d4", "E5f6", "G7h8", "I9j0", "K1l2", "M3n4", "O5p6", "Q7r8", "S9t0"])
        plist = {
            "CFBundleDisplayName": "TestIPA",
            "CFBundleIdentifier": "com.example.testipa",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "7",
            "MinimumOSVersion": "17.0",
            "NSCameraUsageDescription": "Scan QR",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["testipa"]}],
            "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True},
        }
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("Payload/TestIPA.app/Info.plist", plistlib.dumps(plist))
            zf.writestr("Payload/TestIPA.app/config.json", f'{{"token": "{fake_secret}"}}')
        res = colab_agent._inspect_mobile_artifact(buf.getvalue(), "TestIPA.ipa")
        self.assertEqual(res["platform"], "ios_ipa")
        self.assertEqual(res["metadata"]["bundle_id"], "com.example.testipa")
        self.assertEqual(res["metadata"]["permissions"], ["NSCameraUsageDescription"])
        self.assertEqual(res["metadata"]["url_schemes"], ["testipa"])
        self.assertTrue(any("NSAllowsArbitraryLoads" in i for i in res["issues"]))
        self.assertIn("Payload/TestIPA.app/config.json", res["metadata"]["secret_hit_files"])
        # Ensure the secret value itself is never leaked in output
        self.assertNotIn(fake_secret, str(res))
        self.assertLess(res["score"], 60)

    def test_inspect_apk_valid_and_detects_signature_and_abi(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("AndroidManifest.xml", b"<manifest/>")
            zf.writestr("classes.dex", b"dex")
            zf.writestr("resources.arsc", b"res")
            zf.writestr("lib/arm64-v8a/libapp.so", b"so")
            zf.writestr("META-INF/CERT.RSA", b"sig")
        res = colab_agent._inspect_mobile_artifact(buf.getvalue(), "TestApp.apk")
        self.assertEqual(res["platform"], "android_apk")
        self.assertEqual(res["score"], 100)
        self.assertEqual(res["issues"], [])
        self.assertEqual(res["warnings"], [])
        self.assertEqual(res["metadata"]["native_abis"], ["arm64-v8a"])
        self.assertTrue(res["metadata"]["has_signature"])

    def test_inspect_rejects_bad_extension(self):
        with self.assertRaises(ValueError):
            colab_agent._inspect_mobile_artifact(b"abc", "notes.txt")

    def test_github_log_redirect_handler_drops_auth_and_blocks_evil_host(self):
        handler = colab_agent._GitHubLogRedirectHandler()
        orig = urllib.request.Request(
            "https://api.github.com/repos/a/b/actions/jobs/1/logs",
            headers={"Authorization": "Bearer secret"},
        )
        new_req = handler.redirect_request(
            orig,
            None,
            302,
            "Found",
            {},
            "https://productionresultssa0.blob.core.windows.net/logs/1",
        )
        self.assertIsNotNone(new_req)
        self.assertFalse(new_req.has_header("Authorization"))
        with self.assertRaises(urllib.error.HTTPError):
            handler.redirect_request(orig, None, 302, "Found", {}, "https://evil.example/steal")
        with self.assertRaises(urllib.error.HTTPError):
            handler.redirect_request(orig, None, 302, "Found", {}, "http://github.com/insecure")

    def _init_run(self, run_id: str, req) -> None:
        now = 1700000000.0
        with colab_agent.STATE.lock:
            colab_agent.STATE.agent_runs[run_id] = {
                "run_id": run_id,
                "status": "queued",
                "mode": req.mode,
                "goal": req.goal,
                "model": req.model,
                "selected_agents": list(req.selected_agents),
                "active_agent": None,
                "paused": False,
                "pause_requested": False,
                "can_resume": False,
                "can_retry": False,
                "steps": [],
                "pending_action": None,
                "final_answer": None,
                "media_id": None,
                "media_url": None,
                "mime_type": None,
                "error": None,
                "cancelled": False,
                "checkpoint": {
                    "req_snapshot": colab_agent._req_snapshot_without_secret(req),
                    "history": [],
                    "step_index": 0,
                    "agent_index": 0,
                    "plan_text": "",
                    "final_answer": "",
                },
                "created_at": now,
                "updated_at": now,
            }

    def test_scaffold_all_four_platforms_mvvm_workflows_and_verify(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            old_snaps = colab_agent.SNAPSHOTS_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp) / "ws"
                colab_agent.SNAPSHOTS_DIR = Path(tmp) / "snaps"
                colab_agent.WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)

                for plat in ("ios_ipa", "android_apk", "flutter", "both"):
                    sub = f"app_{plat}"
                    res = colab_agent._scaffold_app_project(
                        platform=plat,
                        app_name=f"Nova{plat.title().replace('_', '')}",
                        bundle_id=f"com.example.{plat.replace('_', '')}",
                        subdir=sub,
                        description="Multi-platform MVVM app",
                        primary_language="ar",
                        template="ai_chat",
                        accent_color="#6366F1",
                    )
                    root = colab_agent.WORKSPACE_DIR / sub
                    self.assertEqual(res["platform"], plat)
                    self.assertEqual(res["template"], "ai_chat")
                    self.assertTrue((root / "preview" / "ui_preview.html").is_file())
                    self.assertIn(".github/workflows/security-scan.yml", res["workflows"])

                    if plat in ("ios_ipa", "both"):
                        for rel in (
                            "ios/Sources/Models/AppModels.swift",
                            "ios/Sources/ViewModels/AppStore.swift",
                            "ios/Sources/Views/HomeTabView.swift",
                            "ios/Sources/Views/WorkspaceTabView.swift",
                            "ios/Sources/Views/SettingsTabView.swift",
                            "ios/Sources/Resources/Localizable.xcstrings",
                        ):
                            self.assertTrue((root / rel).is_file(), f"Missing {rel}")

                    if plat in ("android_apk", "both"):
                        kt_files = list((root / "android").rglob("*.kt"))
                        kt_names = {p.name for p in kt_files}
                        self.assertIn("AppModels.kt", kt_names)
                        self.assertIn("AppViewModel.kt", kt_names)
                        self.assertIn("MainActivity.kt", kt_names)

                    if plat == "flutter":
                        for rel in (
                            "pubspec.yaml",
                            "lib/models/app_item.dart",
                            "lib/screens/home_screen.dart",
                            "lib/main.dart",
                            ".github/workflows/build-flutter-mobile.yml",
                        ):
                            self.assertTrue((root / rel).is_file(), f"Missing {rel}")
                        fl_wf = (root / ".github" / "workflows" / "build-flutter-mobile.yml").read_text(encoding="utf-8")
                        self.assertIn("zip -r -y", fl_wf)
                        self.assertNotRegex(fl_wf, r"uses:\s+[^\s]+@v\d+\s*$")

                    # Check workflow YAML validity (using PyYAML if present, plus indentation guard)
                    for wf_path in (root / ".github" / "workflows").glob("*.yml"):
                        wf_text = wf_path.read_text(encoding="utf-8")
                        self.assertNotRegex(wf_text, r"uses:\s+[^\s]+@v\d+\s*$")
                        try:
                            import yaml  # type: ignore
                            parsed = yaml.safe_load(wf_text)
                            self.assertIsInstance(parsed, dict)
                            self.assertIn("jobs", parsed)
                        except ImportError:
                            self.assertIn("on:", wf_text)
                            self.assertIn("jobs:", wf_text)

                verify_both = colab_agent._verify_app_project("app_both")
                self.assertTrue(verify_both["checks_passed"], verify_both["issues"])
                self.assertIn("ios_ipa", verify_both["detected_platforms"])
                self.assertIn("android_apk", verify_both["detected_platforms"])

                verify_fl = colab_agent._verify_app_project("app_flutter")
                self.assertTrue(verify_fl["checks_passed"], verify_fl["issues"])
                self.assertIn("flutter", verify_fl["detected_platforms"])

                # Corrupt pubspec.yaml + unbalanced Dart braces and ensure _verify_app_project catches both
                fl_root = colab_agent.WORKSPACE_DIR / "app_flutter"
                (fl_root / "pubspec.yaml").write_text("description: missing name\n", encoding="utf-8")
                (fl_root / "lib" / "broken.dart").write_text("void broken() {\n  print('x');\n", encoding="utf-8")
                verify_bad = colab_agent._verify_app_project("app_flutter")
                self.assertFalse(verify_bad["checks_passed"])
                self.assertTrue(any("pubspec.yaml" in i for i in verify_bad["issues"]))
                self.assertTrue(any("broken.dart" in i for i in verify_bad["issues"]))
            finally:
                colab_agent.WORKSPACE_DIR = old_ws
                colab_agent.SNAPSHOTS_DIR = old_snaps

    def test_app_icon_generation_dimensions_and_contents(self):
        import base64
        import json
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            old_snaps = colab_agent.SNAPSHOTS_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp) / "ws"
                colab_agent.SNAPSHOTS_DIR = Path(tmp) / "snaps"
                res_both = colab_agent._scaffold_app_project(
                    platform="both",
                    app_name="IconDeck",
                    bundle_id="com.example.icondeck",
                    subdir="icon_both",
                    accent_color="#10B981",
                )
                root = colab_agent.WORKSPACE_DIR / "icon_both"
                ios_png = root / "ios" / "Sources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
                raw_png = ios_png.read_bytes()
                self.assertTrue(raw_png.startswith(b"\x89PNG\r\n\x1a\n"))
                with Image.open(io.BytesIO(raw_png)) as im:
                    self.assertEqual(im.size, (1024, 1024))

                contents = json.loads((ios_png.parent / "Contents.json").read_text(encoding="utf-8"))
                self.assertEqual(contents["images"][0]["filename"], "AppIcon.png")

                android_png = root / "android" / "app" / "src" / "main" / "res" / "mipmap-xxxhdpi" / "ic_launcher.png"
                with Image.open(android_png) as aim:
                    self.assertEqual(aim.size, (192, 192))

                thumb_bytes = base64.b64decode(res_both["icon_b64"])
                with Image.open(io.BytesIO(thumb_bytes)) as tim:
                    self.assertEqual(tim.size, (128, 128))

                colab_agent._scaffold_app_project(
                    platform="flutter",
                    app_name="IconFlutter",
                    bundle_id="com.example.iconflutter",
                    subdir="icon_fl",
                    accent_color="#EC4899",
                )
                self.assertTrue((colab_agent.WORKSPACE_DIR / "icon_fl" / "assets" / "icon.png").is_file())
            finally:
                colab_agent.WORKSPACE_DIR = old_ws
                colab_agent.SNAPSHOTS_DIR = old_snaps

    def test_preview_html_escapes_xss_and_writes_workspace_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp)
                res = colab_agent._build_mobile_ui_preview_html(
                    app_name="<script>alert(1)</script>",
                    description='<img src=x onerror=alert(2)>',
                    template="tabs_mvvm",
                    primary_language="ar",
                    accent_hex="#06B6D4",
                    subdir="preview_app",
                )
                html = res["html"]
                self.assertNotIn("<script>alert(1)</script>", html)
                self.assertNotIn("<img src=x", html)
                self.assertIn("&lt;script&gt;alert(1)&lt;/script&gt;", html)
                self.assertIn("&lt;img src=x onerror=alert(2)&gt;", html)
                out_file = Path(tmp) / "preview_app" / "preview" / "ui_preview.html"
                self.assertTrue(out_file.is_file())
                self.assertEqual(res["preview_path"], "preview_app/preview/ui_preview.html")
            finally:
                colab_agent.WORKSPACE_DIR = old_ws

    def test_repo_map_extracts_swift_kotlin_dart_and_python_symbols(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            old_snaps = colab_agent.SNAPSHOTS_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp) / "ws"
                colab_agent.SNAPSHOTS_DIR = Path(tmp) / "snaps"
                colab_agent._scaffold_app_project(
                    platform="both",
                    app_name="MapApp",
                    bundle_id="com.example.mapapp",
                    subdir="map_proj",
                )
                colab_agent._scaffold_app_project(
                    platform="flutter",
                    app_name="MapFlutter",
                    bundle_id="com.example.mapflutter",
                    subdir="map_proj/flutter_mod",
                )
                py_file = colab_agent.WORKSPACE_DIR / "map_proj" / "helper.py"
                py_file.write_text(
                    'class SyncEngine:\n    def run_sync(self):\n        return True\n\nif __name__ == "__main__":\n    SyncEngine().run_sync()\n',
                    encoding="utf-8",
                )
                rmap = colab_agent._build_repo_map("map_proj", max_files=80)
                langs = {f["language"] for f in rmap["files"]}
                self.assertTrue({"swift", "kotlin", "dart", "python"}.issubset(langs), langs)
                py_entry = next(f for f in rmap["files"] if f["path"].endswith("helper.py"))
                self.assertIn("SyncEngine", py_entry["types"])
                self.assertIn("run_sync", py_entry["functions"])
                self.assertTrue(py_entry["has_main"])
            finally:
                colab_agent.WORKSPACE_DIR = old_ws
                colab_agent.SNAPSHOTS_DIR = old_snaps

    def test_workspace_snapshots_restore_and_reject_zip_slip(self):
        import json

        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            old_snaps = colab_agent.SNAPSHOTS_DIR
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp) / "ws"
                colab_agent.SNAPSHOTS_DIR = Path(tmp) / "snaps"
                proj = colab_agent.WORKSPACE_DIR / "demo"
                proj.mkdir(parents=True, exist_ok=True)
                target_file = proj / "hello.txt"
                target_file.write_text("v1-original", encoding="utf-8")

                snap = colab_agent._create_workspace_snapshot("demo", "before-edit")
                target_file.write_text("v2-modified", encoding="utf-8")
                listed = colab_agent._list_workspace_snapshots("demo")
                self.assertTrue(any(s["snapshot_id"] == snap["snapshot_id"] for s in listed))

                restored = colab_agent._restore_workspace_snapshot(snap["snapshot_id"])
                self.assertEqual(restored["restored_files"], 1)
                self.assertEqual(target_file.read_text(encoding="utf-8"), "v1-original")

                # Malicious zip-slip snapshot must be rejected
                evil_id = "snap_deadbeef0001"
                colab_agent.SNAPSHOTS_DIR.mkdir(parents=True, exist_ok=True)
                evil_zip = colab_agent.SNAPSHOTS_DIR / f"{evil_id}.zip"
                with zipfile.ZipFile(evil_zip, "w") as zf:
                    zf.writestr("../escape.txt", "pwned")
                (colab_agent.SNAPSHOTS_DIR / f"{evil_id}.json").write_text(
                    json.dumps({"snapshot_id": evil_id, "subdir": "demo", "label": "evil"}),
                    encoding="utf-8",
                )
                with self.assertRaises(ValueError):
                    colab_agent._restore_workspace_snapshot(evil_id)
                self.assertFalse((colab_agent.WORKSPACE_DIR / "escape.txt").exists())
            finally:
                colab_agent.WORKSPACE_DIR = old_ws
                colab_agent.SNAPSHOTS_DIR = old_snaps

    def test_agent_workflow_loop_guard_batched_budget_and_sandbox_auto_approve(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ws = colab_agent.WORKSPACE_DIR
            old_snaps = colab_agent.SNAPSHOTS_DIR
            old_test_mode = colab_agent.TEST_MODE
            old_infer = colab_agent._agent_inference
            old_approve = colab_agent._request_approval
            old_save = colab_agent.STATE.save_agent_runs
            created_runs = []
            try:
                colab_agent.WORKSPACE_DIR = Path(tmp) / "ws"
                colab_agent.SNAPSHOTS_DIR = Path(tmp) / "snaps"
                colab_agent.WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)
                colab_agent.TEST_MODE = False
                save_calls = []
                colab_agent.STATE.save_agent_runs = lambda *, strict=False: save_calls.append(strict)

                # 1) Loop stagnation guard (3 identical list_files calls -> loop_guard)
                loop_seq = iter([
                    '```json\n{"tool": "list_files", "args": {}}\n```',
                    '```json\n{"tool": "list_files", "args": {}}\n```',
                    '```json\n{"tool": "list_files", "args": {}}\n```',
                    "Stopped repeating and finished.",
                ])
                colab_agent._agent_inference = lambda *_a, **_kw: next(loop_seq)
                req_loop = colab_agent.AgentRunRequest(
                    goal="Check loop guard",
                    model="local-test",
                    mode="single",
                    enabled_tools=["list_files"],
                    auto_ecc_guardrails=False,
                    max_steps=5,
                )
                rid_loop = "agent_0000000001"
                created_runs.append(rid_loop)
                self._init_run(rid_loop, req_loop)
                colab_agent._run_agent_workflow(rid_loop, req_loop)
                run_loop = colab_agent.STATE.agent_runs[rid_loop]
                self.assertEqual(run_loop["status"], "completed")
                self.assertTrue(any(save_calls), "checkpoint must use strict persistence")
                self.assertTrue(any(s.get("status") == "loop_guard" for s in run_loop["steps"]))

                # 2) Batched budget (max_steps=2, auto_continue_batches=1 -> total budget 4)
                (colab_agent.WORKSPACE_DIR / "a.txt").write_text("alpha", encoding="utf-8")
                (colab_agent.WORKSPACE_DIR / "b.txt").write_text("beta", encoding="utf-8")
                batch_seq = iter([
                    '```json\n{"tool": "list_files", "args": {}}\n```',
                    '```json\n{"tool": "read_file", "args": {"path": "a.txt"}}\n```',
                    '```json\n{"tool": "read_file", "args": {"path": "b.txt"}}\n```',
                    "Completed all 3 reads.",
                ])
                colab_agent._agent_inference = lambda *_a, **_kw: next(batch_seq)
                req_batch = colab_agent.AgentRunRequest(
                    goal="Check batched budget",
                    model="local-test",
                    mode="single",
                    enabled_tools=["list_files", "read_file"],
                    auto_ecc_guardrails=False,
                    max_steps=2,
                    auto_continue_batches=1,
                )
                rid_batch = "agent_0000000002"
                created_runs.append(rid_batch)
                self._init_run(rid_batch, req_batch)
                colab_agent._run_agent_workflow(rid_batch, req_batch)
                run_batch = colab_agent.STATE.agent_runs[rid_batch]
                self.assertEqual(run_batch["status"], "completed")
                tool_steps = [s for s in run_batch["steps"] if s.get("tool") in ("list_files", "read_file")]
                self.assertEqual(len(tool_steps), 3)

                # 3) Sandbox auto-approve writes with snapshot, external git_push still requires approval
                approval_calls = []
                def fake_approve(_rid, tname, _args):
                    approval_calls.append(tname)
                    return False, "blocked in test"

                colab_agent._request_approval = fake_approve
                sb_seq = iter([
                    '```json\n{"tool": "write_file", "args": {"path": "note.txt", "content": "saved"}}\n```',
                    '```json\n{"tool": "git_push", "args": {"branch": "main"}}\n```',
                    "Done with sandbox test.",
                ])
                colab_agent._agent_inference = lambda *_a, **_kw: next(sb_seq)
                req_sb = colab_agent.AgentRunRequest(
                    goal="Check sandbox auto-approve",
                    model="local-test",
                    mode="single",
                    enabled_tools=["write_file", "git_push"],
                    require_approval=True,
                    sandbox_auto_approve=True,
                    auto_ecc_guardrails=False,
                    max_steps=5,
                )
                rid_sb = "agent_0000000003"
                created_runs.append(rid_sb)
                self._init_run(rid_sb, req_sb)
                colab_agent._run_agent_workflow(rid_sb, req_sb)
                self.assertEqual((colab_agent.WORKSPACE_DIR / "note.txt").read_text(encoding="utf-8"), "saved")
                self.assertNotIn("write_file", approval_calls)
                self.assertIn("git_push", approval_calls)
                snaps = colab_agent._list_workspace_snapshots()
                self.assertGreaterEqual(len(snaps), 1)
            finally:
                colab_agent.WORKSPACE_DIR = old_ws
                colab_agent.SNAPSHOTS_DIR = old_snaps
                colab_agent.TEST_MODE = old_test_mode
                colab_agent._agent_inference = old_infer
                colab_agent._request_approval = old_approve
                colab_agent.STATE.save_agent_runs = old_save
                with colab_agent.STATE.lock:
                    for rid in created_runs:
                        colab_agent.STATE.agent_runs.pop(rid, None)


if __name__ == "__main__":
    unittest.main()
