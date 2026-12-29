import base64
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class UIAutomationTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "WORKSPACE_DIR", self.root))

    def test_generated_tests(self):
        for platform, frameworks in (("both", ("ios", "android")), ("ios_ipa", ("ios",)),
                                     ("android_apk", ("android",)), ("flutter", ("flutter",))):
            result = a._scaffold_app_project(platform, "Demo", "com.example.demo", platform)
            root = self.root / platform
            expected = {f".github/workflows/ui-test-{f}.yml" for f in frameworks}
            self.assertEqual({p for p in result["workflows"] if "/ui-test-" in p}, expected)
            for path in expected:
                text = (root/path).read_text()
                self.assertIn("workflow_dispatch:", text)
                self.assertNotIn("push:", text)
                self.assertIn("colabdeck-ui-", text)
                self.assertIn("if: always()", text)
                self.assertNotIn("secrets.", text)
            if "ios" in frameworks:
                self.assertIn("type: bundle.ui-testing", (root/"ios/project.yml").read_text())
                self.assertIn("XCTAssertTrue", (root/"ios/UITests/FlowTests.swift").read_text())
            if "android" in frameworks:
                self.assertIn("AndroidJUnitRunner", (root/"android/app/build.gradle.kts").read_text())
                text = (root/"android/app/src/androidTest/java/com/example/demo/FlowTest.kt").read_text()
                self.assertIn("Espresso.onView", text)
                self.assertIn("performTextInput", text)
            if "flutter" in frameworks:
                self.assertIn("integration_test:", (root/"pubspec.yaml").read_text())
                self.assertIn("IntegrationTestWidgetsFlutterBinding", (root/"integration_test/flow_test.dart").read_text())
            self.assertTrue(a._verify_app_project(platform)["checks_passed"])

    def archive(self, report=None, screen=True, extra=None):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("report.json", json.dumps(report or {"exit_code": 1}))
            if screen:
                image = io.BytesIO()
                a.Image.new("RGB", (20, 30)).save(image, format="PNG")
                z.writestr("screen.png", image.getvalue())
            if extra:
                z.writestr(extra, b"unsafe")
        return buf.getvalue()

    def test_results_and_image(self):
        for code in (0, 1):
            result = a._ui_test_result(self.archive({"exit_code": code}), "flutter")
            self.assertEqual(result["status"], "passed" if code == 0 else "failed")
            self.assertEqual(result["exit_code"], code)
            self.assertTrue(base64.b64decode(result["png_base64"]).startswith(b"\x89PNG"))
        self.assertIsNone(a._ui_test_result(self.archive(screen=False), "ios")["png_base64"])

    def test_invalid_artifact(self):
        for raw in (self.archive(extra="../escape"), self.archive({"exit_code": True}),
                    self.archive({"exit_code": -1}), self.archive({"exit_code": "0"})):
            with self.assertRaises(ValueError):
                a._ui_test_result(raw, "ios")

    def test_github_run_scope(self):
        req = a.GitHubRunLogsRequest(owner="user", repo="sample", run_id=10, github_token="sample")
        listing = {"artifacts": [{"id": 2, "name": "colabdeck-ui-ios"},
                                {"id": 3, "name": "unrelated"},
                                {"id": 4, "name": "colabdeck-ui-android", "expired": True}]}
        with patch.object(a, "_github_api_request", return_value=(200, listing)), \
             patch.object(a.urllib.request, "build_opener") as opener:
            opener.return_value.open.return_value = io.BytesIO(self.archive())
            result = a.github_ui_tests(req)
            self.assertEqual(len(result["results"]), 1)
            self.assertEqual(result["results"][0]["framework"], "ios")
            self.assertTrue(opener.return_value.open.call_args.args[0].full_url.endswith("/artifacts/2/zip"))
        route = next(r for r in a.app.routes if r.path == "/api/github/ui-tests")
        self.assertIn(a.verify_token, [dep.call for dep in route.dependant.dependencies])
