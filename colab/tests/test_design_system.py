"""Design system contracts, isolated drafts and offline contrast checks."""
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class DesignSystemTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "WORKSPACE_DIR", self.root))
        (self.root / "demo").mkdir()
        (self.root / "demo" / "existing.txt").write_text("unchanged")

    def request(self, **kwargs):
        return a.DesignSystemRequest(**dict(subdir="demo", platform="both", accent_color="#06B6D4",
                                            appearance="system", language="ar", **kwargs))

    def test_contrast(self):
        for brand in ("#FFFFFF", "#000000", "#777777", "#FFFF00", "#06B6D4", "#E91E63"):
            tokens = a._design_tokens(brand)
            for scheme in ("light", "dark"):
                palette = tokens[scheme]
                for background in ("background", "surface"):
                    for role in ("text", "muted", "accent"):
                        self.assertGreaterEqual(a._design_contrast(palette[role], palette[background]), 4.5)
                self.assertGreaterEqual(a._design_contrast(palette["on_accent"], palette["accent"]), 4.5)
            self.assertEqual(tokens["minimum_target"], 48)

    def test_draft_platforms_read_only(self):
        expected = {"both": ["ios/DesignSystem.swift", "android/DesignSystem.kt"],
                    "ios_ipa": ["ios/DesignSystem.swift"], "android_apk": ["android/DesignSystem.kt"],
                    "flutter": ["flutter/design_system.dart"]}
        for platform, sources in expected.items():
            request = a.DesignSystemRequest(subdir="demo", platform=platform, accent_color="#FFFFFF",
                                            appearance="dark", language="en")
            result = a.design_system_endpoint(request)
            self.assertEqual(result["status"], "draft")
            output = self.root / result["output_dir"]
            self.assertEqual(sorted(result["files"]), sorted(["tokens.json", "README.md", *sources]))
            tokens = json.loads((output/"tokens.json").read_text(encoding="utf-8"))
            self.assertEqual(tokens["appearance"], "dark")
            self.assertEqual(tokens["language"], "en")
            for source in sources:
                text = (output/source).read_text(encoding="utf-8")
                self.assertIsNone(a._check_code_brace_balance(text), source)
                self.assertNotIn("@LIGHT@", text)
                self.assertNotIn("@DARK@", text)
                self.assertIn("dark", text.lower())
                self.assertIn("light", text.lower())
                self.assertIn("48", text)
                self.assertIn("English", text)
                self.assertTrue(any(0x600 <= ord(c) <= 0x6ff for c in text))
            self.assertEqual(list((self.root/"demo").iterdir()), [self.root/"demo"/"existing.txt"])
            self.assertEqual((self.root/"demo"/"existing.txt").read_text(), "unchanged")

    def test_validation_and_auth(self):
        for bad in ({"accent_color": "#bad"}, {"language": "unknown"}, {"appearance": "invalid"},
                    {"platform": "windows"}):
            with self.assertRaises(ValueError):
                a.DesignSystemRequest(**{"subdir": "demo", "platform": "both", **bad})
        for subdir in ("../outside", "missing", "."):
            with self.assertRaises(a.HTTPException):
                a.design_system_endpoint(a.DesignSystemRequest(subdir=subdir, platform="both"))
        route = next(r for r in a.app.routes if r.path == "/api/app/design-system")
        self.assertIn(a.verify_token, [d.call for d in route.dependant.dependencies])
        schema = a.app.openapi()["components"]["schemas"]["DesignSystemRequest"]["properties"]
        self.assertEqual(set(schema), {"subdir", "platform", "accent_color", "appearance", "language"})


    def test_response_contract_and_file_read(self):
        payload = dict(subdir="demo", platform="flutter", accent_color="#123456",
                       appearance="light", language="ar")
        result = a.design_system_endpoint(a.DesignSystemRequest(**payload))
        self.assertEqual(set(result), {"status", "output_dir", "files", "platform", "tokens"})
        self.assertEqual(result["tokens"]["brand"], "#123456")
        file = a.read_workspace_file(result["output_dir"] + "/flutter/design_system.dart")
        self.assertFalse(file["truncated"])
        self.assertIn("Directionality", file["content"])

    def test_localization_and_swift_contract(self):
        root = Path(__file__).resolve().parents[2]
        ios = root/"ios"/"ColabDeck"
        catalog = json.loads((ios/"Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        # Ensure the new UI labels and native theme choices have both locale entries.
        for key in ("نظام التصميم", "المظهر الافتراضي", "تلقائي", "فاتح", "داكن",
                    "توليد Design System Kit", "لغة الواجهة والاتجاه"):
            self.assertIn("ar", catalog[key]["localizations"])
            self.assertIn("en", catalog[key]["localizations"])
        swift = (ios/"Services"/"ColabAPIClient.swift").read_text(encoding="utf-8")
        self.assertIn('let subdir, platform, accent_color, appearance, language: String', swift)
        self.assertIn('path: "/api/app/design-system"', swift)
        self.assertIn('JSONDecoder().decode(DesignSystemResult.self', swift)
        controls = (ios/"Views"/"Agent"/"DesignSystemKitSection.swift").read_text(encoding="utf-8")
        self.assertIsNone(a._check_code_brace_balance(controls))
        self.assertIn("minimum_contrast: Double", controls)
