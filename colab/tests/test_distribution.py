import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as agent


class DistributionTests(unittest.TestCase):
    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(temp)
        self.enterContext(patch.object(agent, "WORKSPACE_DIR", self.root))

    def generate(self, platform):
        result = agent._scaffold_app_project(platform, "Demo", "com.example.demo", platform)
        root = self.root / platform
        return {Path(p).name: (root / p).read_text() for p in result["workflows"]}

    def test_platform_selection(self):
        for platform, expected in (("ios_ipa", {"ios"}), ("android_apk", {"android"}),
                                   ("both", {"ios", "android"}), ("flutter", {"ios", "android"})):
            with self.subTest(platform=platform):
                files = self.generate(platform)
                self.assertEqual({f for f in files if f.startswith("release-")},
                                 {f"release-{os}.yml" for os in expected})
                for name, text in files.items():
                    if name.startswith("build-"):
                        self.assertNotIn("secrets.", text)
                self.assertTrue(agent._verify_app_project(platform)["checks_passed"])

    def test_release_controls(self):
        for os in ("android", "ios"):
            text = self.generate(os + ("_apk" if os == "android" else "_ipa"))[f"release-{os}.yml"]
            self.assertIn("workflow_dispatch:", text)
            self.assertNotRegex(text, r"(?m)^\s*(push|pull_request|schedule):")
            self.assertIn("default: false", text)
            self.assertIn("needs.check.outputs.ready == 'true'", text)
            self.assertIn("if: inputs.publish", text)
            self.assertIn("contents: read", text)
            self.assertIn("persist-credentials: false", text)
            self.assertNotIn("set -x", text)
            for ref in re.findall(r"uses:\s*(\S+)", text):
                self.assertRegex(ref, r"@[a-f0-9]{40}$")
            for script in re.findall(r"run: \|\n((?:          .*\n|\n)+)", text):
                self.assertNotIn("{{ secrets.", script)
                subprocess.run(["bash", "-n"], input="\n".join(s[10:] for s in script.splitlines()),
                               text=True, check=True)

    def test_ios_and_android(self):
        files = self.generate("both")
        ios = files["release-ios.yml"]
        android = files["release-android.yml"]
        for token in ("IOS_P12_BASE64", "IOS_P12_PASSWORD", "IOS_PROFILE_BASE64",
                      "ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_BASE64"):
            self.assertIn("secrets." + token + " != ''", ios)
        for token in ("ANDROID_KEYSTORE_BASE64", "ANDROID_STORE_PASSWORD", "ANDROID_KEY_ALIAS",
                      "ANDROID_KEY_PASSWORD", "PLAY_JSON_BASE64"):
            self.assertIn("secrets." + token + " != ''", android)
        self.assertIn("security delete-keychain", ios)
        self.assertIn("assembleRelease bundleRelease", android)
        self.assertIn("apksigner", android)
        self.assertIn("jarsigner", android)
        self.assertIn("--track internal", android)
        fastfile = (self.root / "both/fastlane/Fastfile").read_text()
        self.assertIn("upload_to_testflight", fastfile)
        self.assertIn("app_store_connect_api_key", fastfile)
        self.assertIn('settings["CODE_SIGNING_ALLOWED"] = "YES"', fastfile)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", files["build-ios-ipa.yml"])
        self.assertIn("assembleDebug bundleDebug", files["build-android-apk.yml"])

    def test_flutter_hosts_and_signing(self):
        files = self.generate("flutter")
        for os in ("ios", "android"):
            workflow = files[f"release-{os}.yml"]
            self.assertIn("flutter create", workflow)
            self.assertIn("com.example.demo", workflow)
        self.assertIn("flutter build appbundle", files["release-android.yml"])
        self.assertIn("Runner", files["release-ios.yml"])

    def test_failed_android_signing_cleans_secrets(self):
        import base64
        import os
        import uuid

        workflow = self.generate("android_apk")["release-android.yml"]
        shell = workflow.split("      - name: Sign APK and AAB", 1)[1].split("run: |\n", 1)[1]
        script = "\n".join(line[10:] for line in shell.split("\n      - uses:", 1)[0].splitlines())
        # A stub fails after the keystore is decoded, before Gradle or any build can run.
        stub = self.root / "gradle"
        stub.write_text('#!/bin/sh\ntest -s "$STORE_PATH" || exit 2\nexit 41\n')
        stub.chmod(0o700)
        marker = uuid.uuid4().hex
        folder = self.root / "android_apk"
        env = dict(os.environ, PATH=f"{self.root}:/usr/bin:/bin", RUNNER_TEMP=str(self.root),
                   STORE=base64.b64encode(marker.encode()).decode(), STORE_PASSWORD=marker,
                   KEY_ALIAS=marker, KEY_PASSWORD=marker)
        run = subprocess.run(["bash", "-c", script], cwd=folder, env=env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 41)
        self.assertFalse((self.root / "upload.jks").exists())
        self.assertNotIn(marker, run.stdout + run.stderr)
        self.assertNotIn(marker, (folder/"android/app/build.gradle.kts").read_text())
