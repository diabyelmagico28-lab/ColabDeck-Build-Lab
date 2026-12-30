import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a  # noqa: E402


class VerifyAnalyzersTests(unittest.TestCase):
    def _make_workspace(self):
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        ws = Path(td.name)
        return ws

    def test_flutter_analyze_failure_reported_in_issues(self):
        ws = self._make_workspace()
        app_dir = ws / "fl_app"
        (app_dir / "lib").mkdir(parents=True)
        (app_dir / ".dart_tool").mkdir(parents=True)
        (app_dir / ".dart_tool" / "package_config.json").write_text("{}", encoding="utf-8")
        (app_dir / "pubspec.yaml").write_text("name: fl_app\n", encoding="utf-8")
        (app_dir / "lib" / "main.dart").write_text("void main() {}\n", encoding="utf-8")

        def fake_which(cmd):
            return f"/usr/bin/{cmd}" if cmd == "flutter" else None

        fake_proc = subprocess.CompletedProcess(
            args=["flutter", "analyze", "--no-pub"],
            returncode=1,
            stdout="error • Undefined name 'foo' • lib/main.dart:1:1\n",
            stderr="",
        )
        with mock.patch.object(a, "WORKSPACE_DIR", ws), \
             mock.patch.object(a.shutil, "which", side_effect=fake_which), \
             mock.patch.object(a.subprocess, "run", return_value=fake_proc) as run_mock:
            res = a._verify_app_project("fl_app")

        self.assertFalse(res["checks_passed"])
        self.assertTrue(any("Undefined name 'foo'" in i for i in res["issues"]))
        self.assertEqual(res["analyzer_results"]["flutter"]["exit_code"], 1)
        run_mock.assert_called_once()
        self.assertEqual(run_mock.call_args.args[0], ["flutter", "analyze", "--no-pub"])

    def test_flutter_analyze_success_passes(self):
        ws = self._make_workspace()
        app_dir = ws / "fl_ok"
        (app_dir / "lib").mkdir(parents=True)
        (app_dir / ".dart_tool").mkdir(parents=True)
        (app_dir / ".dart_tool" / "package_config.json").write_text("{}", encoding="utf-8")
        (app_dir / "pubspec.yaml").write_text("name: fl_ok\n", encoding="utf-8")
        (app_dir / "lib" / "main.dart").write_text("void main() {}\n", encoding="utf-8")

        fake_proc = subprocess.CompletedProcess(
            args=["flutter", "analyze", "--no-pub"], returncode=0, stdout="No issues found!\n", stderr=""
        )
        with mock.patch.object(a, "WORKSPACE_DIR", ws), \
             mock.patch.object(a.shutil, "which", side_effect=lambda c: f"/usr/bin/{c}" if c == "flutter" else None), \
             mock.patch.object(a.subprocess, "run", return_value=fake_proc):
            res = a._verify_app_project("fl_ok")

        self.assertTrue(res["checks_passed"])
        self.assertEqual(res["analyzer_results"]["flutter"]["exit_code"], 0)

    def test_android_gradle_check_runs_when_toolchain_ready(self):
        ws = self._make_workspace()
        app_dir = ws / "and_app"
        app_dir.mkdir(parents=True)
        (app_dir / "AndroidManifest.xml").write_text("<manifest/>", encoding="utf-8")
        (app_dir / "gradle.properties").write_text("android.useAndroidX=true\n", encoding="utf-8")
        (app_dir / "settings.gradle.kts").write_text("rootProject.name = \"demo\"\n", encoding="utf-8")
        (app_dir / ".gradle").mkdir()

        def fake_which(cmd):
            return f"/usr/bin/{cmd}" if cmd in ("javac", "gradle", "sdkmanager") else None

        fake_proc = subprocess.CompletedProcess(
            args=["gradle", "--offline", "--no-daemon", "compileDebugKotlin"],
            returncode=1,
            stdout="",
            stderr="e: Unresolved reference: Text\n",
        )
        with mock.patch.object(a, "WORKSPACE_DIR", ws), \
             mock.patch.object(a.shutil, "which", side_effect=fake_which), \
             mock.patch.object(a.subprocess, "run", return_value=fake_proc) as run_mock:
            res = a._verify_app_project("and_app")

        self.assertFalse(res["checks_passed"])
        self.assertTrue(any("Unresolved reference: Text" in i for i in res["issues"]))
        self.assertEqual(res["analyzer_results"]["android"]["exit_code"], 1)
        self.assertEqual(run_mock.call_args.args[0], ["gradle", "--offline", "--no-daemon", "compileDebugKotlin"])


if __name__ == "__main__":
    unittest.main()
