import io
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class LocalBuildTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.multiple(a, WORKSPACE_DIR=root/"work", MEDIA_DIR=root/"media"))
        self.enterContext(patch.multiple(a.STATE, jobs={}, media_index={}))
        self.project = root / "work/demo"
        self.project.mkdir(parents=True)
        (self.project/"android/app").mkdir(parents=True)
        (self.project/"android/app/build.gradle.kts").write_text("android {}")
        (self.project/"pubspec.yaml").write_text("name: demo")
        (self.project/"lib").mkdir()
        (self.project/"lib/main.dart").write_text("void main() {}")
        self.args = dict(project_dir="demo", target="android_debug", approved=True, accept_android_licenses=True)

    def start(self, **kw):
        req = a.LocalBuildRequest(**(self.args | kw))
        with patch.object(a._BG_POOL, "submit") as submit:
            job = a.start_local_build(req)
        self.assertEqual(job["status"], "queued")
        fn, *args = submit.call_args.args
        fn(*args)
        return a.get_job_status(job["job_id"])

    def test_approval_and_paths(self):
        for opts in [dict(approved=False), dict(accept_android_licenses=False), dict(project_dir="../demo"),
                     dict(project_dir="/demo"), dict(project_dir=".")]:
            with self.assertRaises(a.HTTPException):
                self.start(**opts)
        with self.assertRaises(ValueError):
            a.LocalBuildRequest(**(self.args | dict(target="shell")))

    def test_build_outputs(self):
        for target in ("android_debug", "flutter_apk", "flutter_web"):
            with self.subTest(target=target):
                def stub(cmd, cwd, env, **kw):
                    self.assertNotEqual(cwd, self.project)
                    self.assertNotIn("GITHUB_TOKEN", env)
                    if "create" in cmd:
                        (Path(cmd[-1]) / "web").mkdir(parents=True)
                        return
                    if "assembleDebug" in cmd:
                        out = cwd / "app/build/outputs/apk/debug/app-debug.apk"
                    elif "apk" in cmd:
                        out = cwd / "build/app/outputs/flutter-apk/app-release.apk"
                    elif "build" in cmd and "web" in cmd:
                        out = cwd / "build/web"
                        out.mkdir(parents=True)
                        (out/"index.html").write_text("Demo")
                        return
                    else:
                        return
                    out.parent.mkdir(parents=True)
                    with zipfile.ZipFile(out, "w") as z:
                        z.writestr("AndroidManifest.xml", "stub")
                        z.writestr("classes.dex", "stub")

                with patch.object(a, "_prepare_build_tools", return_value=("gradle", "flutter")), \
                        patch.object(a, "_build_command", side_effect=stub):
                    job = self.start(target=target, accept_android_licenses=target != "flutter_web")
                self.assertEqual(job["status"], "completed", job)
                path, _ = a.STATE.resolve_media(job["media_id"])
                self.assertEqual(job["size_bytes"], path.stat().st_size)
                self.assertTrue(zipfile.is_zipfile(path))
                if target != "flutter_web":
                    self.assertEqual(job["inspection"]["size_bytes"], job["size_bytes"])
                else:
                    self.assertIsNone(job["inspection"])
                    self.assertIn("index.html", zipfile.ZipFile(path).namelist())
                self.assertFalse((self.project/"build").exists())

    def test_failure_cleanup(self):
        with patch.object(a, "_prepare_build_tools", side_effect=RuntimeError("sensitive-marker")):
            job = self.start()
        self.assertEqual(job["status"], "failed")
        self.assertNotIn("sensitive-marker", str(job))
        self.assertFalse(a.STATE.media_index)
        self.assertFalse(list(a.MEDIA_DIR.glob("build-*")))

    def test_cache_and_checksum(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("sdk/bin/tool", "test")
        data = buf.getvalue()
        cache = self.project / "sdk"
        with patch.object(a.urllib.request, "urlopen", side_effect=lambda *args, **kw: io.BytesIO(data)) as fetch:
            with self.assertRaises(ValueError):
                a._install_build_archive(cache, "https://example.org/sdk.zip", "0"*64, "sdk", "bin/tool")
            self.assertFalse(cache.exists())
            for _ in range(2):
                a._install_build_archive(cache, "https://example.org/sdk.zip",
                                         a.hashlib.sha256(data).hexdigest(), "sdk", "bin/tool")
            self.assertEqual(fetch.call_count, 2)
            self.assertTrue((cache/"bin/tool").is_file())

    def test_zip_fallback_and_unsafe_members(self):
        entries = [("../escape", None), ("/absolute", None), ("sdk\\escape", None),
                   ("sdk/link", 0o120777)]
        for name, mode in entries:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                archive = root / "archive.zip"
                with zipfile.ZipFile(archive, "w") as package:
                    info = zipfile.ZipInfo(name)
                    info.filename = name  # Preserve raw names even on Windows.
                    if mode is not None:
                        info.create_system = 3
                        info.external_attr = mode << 16
                    package.writestr(info, "unsafe")
                with self.assertRaisesRegex(ValueError, "Unsafe SDK ZIP"):
                    a._extract_sdk_zip(archive, root)
                self.assertEqual(list(root.iterdir()), [archive])
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as package:
            info = zipfile.ZipInfo("sdk/bin/tool")
            info.create_system = 3
            info.external_attr = 0o100755 << 16
            package.writestr(info, "tool")
        data = buf.getvalue()
        cache = self.project / "fallback"
        with patch.object(a.shutil, "which", return_value=None), patch.object(
                a.urllib.request, "urlopen", return_value=io.BytesIO(data)):
            a._install_build_archive(cache, "https://example.org/sdk.zip",
                                     a.hashlib.sha256(data).hexdigest(), "sdk", "bin/tool")
        tool = cache / "bin/tool"
        self.assertEqual(tool.read_text(), "tool")
        if a.os.name != "nt":
            self.assertTrue(tool.stat().st_mode & 0o111)

    def test_no_symlink_artifact(self):
        artifact = None
        target = self.project / "lib/main.dart"
        def stub(cmd, cwd, env, **kw):
            nonlocal artifact
            artifact = cwd / "app/build/outputs/apk/debug/app-debug.apk"
            artifact.parent.mkdir(parents=True)
            artifact.write_bytes(b"not published")
        original = Path.resolve
        def resolve(item, *args, **kwargs):
            return target if artifact is not None and item == artifact else original(item, *args, **kwargs)
        with patch.object(a, "_prepare_build_tools", return_value=("gradle", "flutter")), patch.object(
                a, "_build_command", side_effect=stub), patch.object(Path, "resolve", resolve), patch.object(
                a, "_inspect_mobile_artifact") as inspect:
            job = self.start()
            self.assertEqual((job["status"], job["progress"]), ("failed", 90))
            inspect.assert_not_called()
        self.assertFalse(a.STATE.media_index)

    def test_real_symlink_artifact(self):
        target = self.project / "lib/main.dart"
        probe = self.project / "symlink-probe"
        try:
            probe.symlink_to(target)
        except OSError as exc:
            if getattr(exc, "winerror", None) == 1314:
                self.skipTest("Windows does not grant real symlink creation")
            raise
        probe.unlink()
        def stub(cmd, cwd, env, **kw):
            out = cwd / "app/build/outputs/apk/debug/app-debug.apk"
            out.parent.mkdir(parents=True)
            out.symlink_to(target)
        with patch.object(a, "_prepare_build_tools", return_value=("gradle", "flutter")), patch.object(
                a, "_build_command", side_effect=stub):
            job = self.start()
            self.assertEqual((job["status"], job["progress"]), ("failed", 90))
        self.assertFalse(a.STATE.media_index)

    def test_tools_by_target(self):
        for target in ("android_debug", "flutter_apk", "flutter_web"):
            with patch.object(a, "_install_build_archive") as install, patch.object(a, "_build_command") as cmd:
                a._prepare_build_tools(target, self.project, {"PATH": "/empty"})
                urls = [call.args[1] for call in install.call_args_list]
                self.assertEqual(any("flutter_linux" in url for url in urls), target != "android_debug")
                self.assertEqual(any("gradle-8.7" in url for url in urls), target == "android_debug")
                self.assertEqual(any("commandlinetools" in url for url in urls), target != "flutter_web")
                self.assertEqual(cmd.called, target != "flutter_web")
                for call in install.call_args_list:
                    self.assertRegex(call.args[2], r"^[0-9a-f]{64}$")

    def test_build_route_and_single_slot(self):
        route = next(r for r in a.app.routes if r.path == "/api/app/build")
        self.assertIn(a.verify_token, [dep.call for dep in route.dependant.dependencies])
        self.assertEqual(route.status_code, 202)
        with a._BUILD_SLOT:
            with self.assertRaises(a.HTTPException) as err:
                self.start()
            self.assertEqual(err.exception.status_code, 409)
