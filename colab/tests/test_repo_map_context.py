import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a  # noqa: E402


class RepoMapContextTests(unittest.TestCase):
    def test_format_repo_map_compact_includes_types_funcs_and_main(self):
        with tempfile.TemporaryDirectory() as td:
            ws = Path(td)
            proj = ws / "demo"
            proj.mkdir()
            (proj / "App.swift").write_text(
                "@main\nstruct DemoApp {\n    func start() {}\n}\n", encoding="utf-8"
            )
            (proj / "Helper.py").write_text(
                "def compute_total():\n    return 1\n", encoding="utf-8"
            )
            with mock.patch.object(a, "WORKSPACE_DIR", ws):
                out = a._format_repo_map_compact("demo", max_files=10, max_chars=2000)

        self.assertIn("App.swift", out)
        self.assertIn("DemoApp", out)
        self.assertIn("main", out)
        self.assertIn("Helper.py", out)
        self.assertIn("compute_total", out)

    def test_format_repo_map_compact_respects_max_chars(self):
        with tempfile.TemporaryDirectory() as td:
            ws = Path(td)
            proj = ws / "big"
            proj.mkdir()
            for i in range(25):
                (proj / f"Module{i:02d}.py").write_text(
                    f"class Service{i:02d}:\n    def run_task_{i:02d}(self): pass\n",
                    encoding="utf-8",
                )
            with mock.patch.object(a, "WORKSPACE_DIR", ws):
                out = a._format_repo_map_compact("big", max_files=25, max_chars=400)

        self.assertLessEqual(len(out), 420)
        self.assertIn("...", out)

    def test_format_repo_map_compact_missing_subdir_returns_empty(self):
        with tempfile.TemporaryDirectory() as td:
            ws = Path(td)
            with mock.patch.object(a, "WORKSPACE_DIR", ws):
                out = a._format_repo_map_compact("missing_folder")
        self.assertEqual(out, "")


if __name__ == "__main__":
    unittest.main()
