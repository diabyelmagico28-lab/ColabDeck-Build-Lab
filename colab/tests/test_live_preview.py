import base64
import io
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class LivePreviewTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.multiple(a, WORKSPACE_DIR=self.root, MEDIA_DIR=self.root))
        self.enterContext(patch.object(a.STATE, "media_index", {}))
        self.mid = "mobile_" + "a"*32
        self.archive = self.root / (self.mid + ".zip")
        with zipfile.ZipFile(self.archive, "w") as z:
            z.writestr("index.html", '<base href="/"><script src="main.dart.js"></script>')
            z.writestr("main.dart.js", "demo")
            z.writestr("canvaskit/canvaskit.wasm", b"wasm")
            z.writestr("../secret", "bad")
        a.STATE.register_media(self.mid, self.archive, "application/zip")

    def get(self, name, ticket):
        request = a.Request({"type": "http", "headers": [(b"cookie", ("deck_preview="+ticket).encode())]})
        return a.flutter_asset(self.mid, name, request)

    def test_live_assets(self):
        ticket = a.open_flutter_preview(self.mid)["ticket"]
        page = self.get("index.html", ticket)
        self.assertIn(b'<base href="./">', page.body)
        self.assertIn("frame-ancestors 'none'", page.headers["Content-Security-Policy"])
        self.assertEqual(self.get("main.dart.js", ticket).body, b"demo")
        self.assertEqual(self.get("canvaskit/canvaskit.wasm", ticket).media_type, "application/wasm")
        self.assertNotIn(ticket.encode(), page.body)

    def test_access_scope_and_expiry(self):
        ticket = a.open_flutter_preview(self.mid)["ticket"]
        for path in ("../secret", "/index.html", "missing", "x\\file", "x/../index.html"):
            with self.assertRaises(a.HTTPException):
                self.get(path, ticket)
        with self.assertRaises(a.HTTPException):
            self.get("index.html", "bad")
        with patch.object(a.time, "time", return_value=a.time.time()+3600):
            with self.assertRaises(a.HTTPException):
                self.get("index.html", ticket)
        with self.assertRaises(a.HTTPException):
            a.open_flutter_preview("../demo")

    def test_workflows(self):
        for platform, targets in [("both", ["ios", "android"]), ("flutter", ["ios", "android"]),
                                  ("ios_ipa", ["ios"]), ("android_apk", ["android"])]:
            with self.subTest(platform=platform):
                result = a._scaffold_app_project(platform, "Demo", "com.example.demo", platform)
                for target in ("ios", "android"):
                    path = f".github/workflows/screenshot-{target}.yml"
                    self.assertEqual(path in result["workflows"], target in targets)
                    if target in targets:
                        text = (self.root/platform/path).read_text()
                        self.assertIn("workflow_dispatch:", text)
                        self.assertNotIn("push:", text)
                        self.assertNotIn("secrets.", text)
                        self.assertIn("simctl io" if target == "ios" else "adb exec-out screencap", text)
                        self.assertIn(f"colabdeck-{target}-screenshot", text)
                        self.assertIn("flutter build" if platform == "flutter" else "Demo", text)
                        for line in text.splitlines():
                            if "uses:" in line:
                                self.assertRegex(line, r"@[0-9a-f]{40}$")

    def test_artifact_download(self):
        png = io.BytesIO()
        a.Image.new("RGB", (20, 30)).save(png, format="PNG")
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr("screen.png", png.getvalue())
        artifacts = [{"name": "unrelated", "id": 8},
                     {"name": "colabdeck-ios-screenshot", "id": 9},
                     {"name": "colabdeck-android-screenshot", "id": 10, "expired": True}]
        req = a.GitHubRunLogsRequest(owner="user", repo="demo", github_token="sample", run_id=4)
        with patch.object(a, "_github_api_request", return_value=(200, {"artifacts": artifacts})), \
             patch.object(a.urllib.request, "build_opener") as opener:
            opener.return_value.open.return_value = io.BytesIO(archive.getvalue())
            data = a.github_screenshots(req)
            self.assertEqual(opener.return_value.open.call_count, 1)
            self.assertTrue(opener.return_value.open.call_args.args[0].full_url.endswith("/artifacts/9/zip"))
            self.assertEqual(data["screenshots"][0]["platform"], "ios")
            self.assertTrue(base64.b64decode(data["screenshots"][0]["png_base64"]).startswith(b"\x89PNG"))

    def test_bad_screenshots(self):
        for name in ("../screen.png", "screen.png"):
            archive = io.BytesIO()
            with zipfile.ZipFile(archive, "w") as z:
                z.writestr(name, b"not an image")
            with self.assertRaises(ValueError):
                a._screen_png(archive.getvalue())

    def test_ticket_bound_to_one_build(self):
        ticket = a.open_flutter_preview(self.mid)["ticket"]
        other = "mobile_" + "b"*32
        path = self.root / (other + ".zip")
        path.write_bytes(self.archive.read_bytes())
        a.STATE.register_media(other, path, "application/zip")
        self.mid = other
        with self.assertRaises(a.HTTPException) as error:
            self.get("index.html", ticket)
        self.assertEqual(error.exception.status_code, 403)

    def test_preview_api_contract(self):
        routes = {r.path: r for r in a.app.routes}
        for name in ("/api/app/preview/flutter/{media_id}", "/api/github/screenshots"):
            self.assertEqual(routes[name].methods, {"POST"})
            self.assertIn(a.verify_token, [dep.call for dep in routes[name].dependant.dependencies])
        self.assertEqual(set(a.GitHubRunLogsRequest.model_fields), {"repo", "owner", "github_token", "run_id"})
        self.assertEqual(set(a.open_flutter_preview(self.mid)), {"ticket"})

    def test_screenshot_error_is_generic(self):
        req = a.GitHubRunLogsRequest(owner="user", repo="demo", github_token="marker", run_id=12)
        with patch.object(a, "_github_api_request", side_effect=RuntimeError("marker")):
            with self.assertRaises(a.HTTPException) as error:
                a.github_screenshots(req)
        self.assertEqual(error.exception.status_code, 502)
        self.assertNotIn("marker", str(error.exception))
