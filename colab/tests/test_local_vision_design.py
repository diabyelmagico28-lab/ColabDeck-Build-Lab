import base64
import io
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a  # noqa: E402


def _make_png_b64() -> str:
    img = Image.new("RGB", (64, 64), (15, 23, 42))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode("ascii")


class LocalVisionDesignTests(unittest.TestCase):
    def test_auto_selects_installed_vision_model_and_sanitizes_design(self):
        img_b64 = _make_png_b64()
        seen = []

        def fake_ollama(path, method="GET", payload=None, timeout=180.0):
            seen.append(payload)
            return {
                "message": {
                    "content": json.dumps({
                        "title": "My App\nTitle",
                        "subtitle": "Fast tasks\tview",
                        "background": "#0F172A",
                        "accent": "not-a-color",
                        "foreground": "#F8FAFC",
                        "items": ["Home", "Settings", "  "],
                        "layout": "grid",
                    })
                }
            }

        with mock.patch.object(a, "_unload_video_if_loaded"), \
             mock.patch.object(a, "fetch_ollama_tags", return_value=(True, ["qwen2.5-coder:7b", "gemma3:12b"], {})), \
             mock.patch.object(a, "probe_gpu", return_value={"vram_total_gb": 15.0}), \
             mock.patch.object(a, "ollama_request_json", side_effect=fake_ollama):
            res = a._analyze_screenshot_local(img_b64, model=None, app_name="Demo")

        self.assertEqual(res["model"], "gemma3:12b")
        self.assertEqual(seen[0]["format"], "json")
        self.assertEqual(seen[0]["messages"][0]["images"], [img_b64])
        design = res["design"]
        parsed = a.ScreenshotDesign(**design)
        self.assertEqual(parsed.title, "My App Title")
        self.assertEqual(parsed.subtitle, "Fast tasks view")
        self.assertEqual(parsed.background, "#0F172A")
        self.assertEqual(parsed.accent, "#06B6D4")
        self.assertEqual(parsed.foreground, "#F8FAFC")
        self.assertEqual(parsed.items, ["Home", "Settings"])
        self.assertEqual(parsed.layout, "grid")

    def test_rejects_when_no_local_vision_model_installed(self):
        img_b64 = _make_png_b64()
        with mock.patch.object(a, "fetch_ollama_tags", return_value=(True, ["qwen2.5-coder:7b"], {})):
            with self.assertRaises(ValueError) as ctx:
                a._analyze_screenshot_local(img_b64)
        self.assertIn("vision", str(ctx.exception).lower())

    def test_rejects_invalid_image_payload(self):
        with self.assertRaises(ValueError):
            a._analyze_screenshot_local("not-valid-base64!!!")


if __name__ == "__main__":
    unittest.main()
