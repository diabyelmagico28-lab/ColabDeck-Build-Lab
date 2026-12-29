import base64
import io
import json
import plistlib
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class StoreDesignTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "WORKSPACE_DIR", self.root))

    def design(self):
        return a.ScreenshotDesign(title='A "title"', subtitle="Description", background="#121212",
                                  accent="#33AABB", foreground="#FFFFFF", items=["One", "Two"],
                                  layout="grid")

    def screenshot(self):
        data = io.BytesIO()
        a.Image.new("RGB", (360, 780), "white").save(data, "PNG")
        return base64.b64encode(data.getvalue()).decode()

    def test_design_scaffold_and_existing_files(self):
        for platform, path in (
            ("ios_ipa", "ios/Sources/Views/ScreenshotDesign.swift"),
            ("android_apk", "android/app/src/main/java/com/example/demo/ScreenshotDesign.kt"),
            ("flutter", "lib/screens/screenshot_design.dart"),
        ):
            req = a.ScreenshotAppRequest(platform=platform, app_name="Demo", bundle_id="com.example.demo",
                                         subdir=platform, design=self.design())
            result = a.screenshot_app_endpoint(req)
            self.assertIn(platform + "/" + path, result["files_created"])
            self.assertTrue((self.root / platform / path).is_file())
            self.assertTrue(a._verify_app_project(platform)["checks_passed"])
            with self.assertRaises(a.HTTPException):
                a.screenshot_app_endpoint(req)

    def test_store_package(self):
        a._scaffold_app_project("both", "Demo", "com.example.demo", "demo")
        req = a.StoreKitRequest(subdir="demo", app_name="Demo", description_en="A task app",
                                description_ar="Tasks in Arabic", keywords_en="tasks, planner",
                                keywords_ar="tasks", screenshot_b64=self.screenshot())
        result = a.store_kit_endpoint(req)
        path = self.root / result["output_dir"]
        self.assertEqual(result["status"], "draft")
        manifest = plistlib.loads((path / "PrivacyInfo.xcprivacy").read_bytes())
        self.assertIn("NSPrivacyAccessedAPITypes", manifest)
        with a.Image.open(path / "iphone-1290x2796.png") as image:
            self.assertEqual(image.size, (1290, 2796))
        with a.Image.open(path / "android-1080x1920.png") as image:
            self.assertEqual(image.size, (1080, 1920))
        self.assertEqual(json.loads((path / "metadata.json").read_text(encoding="utf-8"))["en"]["description"], "A task app")

    def test_invalid_inputs_and_auth(self):
        with self.assertRaises(ValueError):
            a.ScreenshotDesign(title="x", subtitle="", background="bad", accent="#123456",
                               foreground="#ffffff", items=["x"], layout="grid")
        for route in ("/api/app/screenshot-design", "/api/app/store-kit"):
            found = next(r for r in a.app.routes if r.path == route)
            self.assertIn(a.verify_token, [d.call for d in found.dependant.dependencies])

    def test_size_report(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w", compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr("classes.dex", b"a" * 100)
            z.writestr("assets/picture.png", b"b" * 400)
        result = a._artifact_size_report(data.getvalue())
        self.assertEqual(result["uncompressed_bytes"], 500)
        self.assertEqual(result["largest_entries"][0]["bytes"], 400)

    def test_mobsf_disabled(self):
        with patch.dict(a.os.environ, {}, clear=True):
            self.assertEqual(a._mobsf_report(b"sample", "app.apk")["status"], "not_configured")

    def test_mobsf_opt_in_mock(self):
        import httpx
        digest = "a" * 32
        calls = []
        def handler(request):
            calls.append(str(request.url))
            self.assertEqual(request.url.host, "127.0.0.1")
            self.assertEqual(request.headers["Authorization"], "test-value")
            replies = {"upload": {"hash": digest}, "scan": {"status": "success"},
                       "report_json": {"file_name": "app.apk", "security_score": 75}}
            return httpx.Response(200, json=replies[request.url.path.rsplit("/", 1)[-1]])
        original = httpx.Client
        with patch.dict(a.os.environ, {"COLABDECK_MOBSF_API_KEY": "test-value"}), patch.object(
                httpx, "Client", side_effect=lambda **kw: original(transport=httpx.MockTransport(handler), **kw)):
            self.assertEqual(a._mobsf_report(b"sample", "app.apk"),
                             {"status": "completed", "security_score": 75})
        self.assertEqual(len(calls), 3)

    def test_reject_unsafe_project_and_invalid_image(self):
        req = a.ScreenshotAppRequest(platform="ios_ipa", app_name="Demo", bundle_id="com.example.demo",
                                     subdir="../outside", design=self.design())
        with self.assertRaises(a.HTTPException):
            a.screenshot_app_endpoint(req)
        (self.root / "demo").mkdir()
        data = a.StoreKitRequest(subdir="demo", app_name="Demo", description_en="X", description_ar="X",
                                 keywords_en="", keywords_ar="", screenshot_b64="invalid")
        with self.assertRaises(a.HTTPException):
            a.store_kit_endpoint(data)

    def test_api_contract(self):
        contract = a.app.openapi()
        schemas = contract["components"]["schemas"]
        self.assertEqual(set(schemas["ScreenshotDesign"]["properties"]), {
            "title", "subtitle", "background", "accent", "foreground", "items", "layout"})
        self.assertEqual(set(schemas["StoreKitRequest"]["properties"]), {
            "subdir", "app_name", "description_en", "description_ar", "keywords_en", "keywords_ar", "screenshot_b64"})
        self.assertFalse(schemas["AppInspectRequest"]["properties"]["run_mobsf"]["default"])
