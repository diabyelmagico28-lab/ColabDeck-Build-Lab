import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as m  # noqa: E402


class QuantizeGGUFTests(unittest.TestCase):
    def test_rejects_bad_quant_and_traversal_and_missing_binary(self):
        with tempfile.TemporaryDirectory() as td:
            ws = Path(td)
            src = ws / "model.gguf"
            src.write_bytes(b"GGUF" + b"\x00" * 64)
            with mock.patch.object(m, "WORKSPACE_DIR", ws), mock.patch.object(m, "MODELS_CACHE_DIR", ws):
                with self.assertRaises(ValueError):
                    m._quantize_gguf_sync("model.gguf", "INVALID;rm")
                with self.assertRaises(ValueError):
                    m._quantize_gguf_sync("../outside.gguf", "Q4_K_M")
                with self.assertRaises(ValueError):
                    m._quantize_gguf_sync("notes.txt", "Q4_K_M")
                with mock.patch("shutil.which", return_value=None):
                    with self.assertRaises(RuntimeError):
                        m._quantize_gguf_sync("model.gguf", "Q4_K_M")

    def test_invokes_llama_quantize_with_list_args_and_returns_metadata(self):
        with tempfile.TemporaryDirectory() as td:
            ws = Path(td)
            src = ws / "big-fp16.gguf"
            src.write_bytes(b"GGUF" + b"\x00" * 1024)
            captured = {}

            def fake_run(cmd, capture_output=True, text=True, timeout=3600, check=False):
                captured["cmd"] = cmd
                Path(cmd[2]).write_bytes(b"GGUF" + b"\x01" * 256)
                return mock.Mock(returncode=0, stdout="quantized", stderr="")

            with (
                mock.patch.object(m, "WORKSPACE_DIR", ws),
                mock.patch.object(m, "MODELS_CACHE_DIR", ws),
                mock.patch("shutil.which", return_value="/usr/local/bin/llama-quantize"),
                mock.patch.object(m.subprocess, "run", side_effect=fake_run),
            ):
                res = m._quantize_gguf_sync("big-fp16.gguf", "Q4_K_M")

            self.assertIsInstance(captured["cmd"], list)
            self.assertEqual(captured["cmd"][0], "/usr/local/bin/llama-quantize")
            self.assertEqual(captured["cmd"][3], "Q4_K_M")
            self.assertEqual(res["quant_type"], "Q4_K_M")
            self.assertTrue(res["output_path"].endswith("big-fp16-q4_k_m.gguf"))
            self.assertGreater(res["size_bytes"], 0)

    def test_no_raw_threading_thread_in_agent(self):
        src = (Path(__file__).resolve().parents[1] / "colab_agent.py").read_text(encoding="utf-8")
        self.assertNotIn("threading.Thread(", src)


if __name__ == "__main__":
    unittest.main()
