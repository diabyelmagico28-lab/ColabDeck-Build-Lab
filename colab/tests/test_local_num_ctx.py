import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a  # noqa: E402


class DynamicNumCtxTests(unittest.TestCase):
    def test_recommended_num_ctx_by_vram_headroom(self):
        # T4 15GB + qwen2.5-coder:7b (min_vram 6GB -> 9GB headroom -> 16384)
        self.assertEqual(a._recommended_num_ctx("qwen2.5-coder:7b", {"vram_total_gb": 15.0}), 16384)
        # T4 15GB + qwen2.5:14b (min_vram 11GB -> 4GB headroom -> 8192)
        self.assertEqual(a._recommended_num_ctx("qwen2.5:14b", {"vram_total_gb": 15.0}), 8192)
        # T4x2 / 30GB + qwen2.5-coder:7b (min_vram 6GB -> 24GB headroom -> 32768)
        self.assertEqual(a._recommended_num_ctx("qwen2.5-coder:7b", {"vram_total_gb": 30.0}), 32768)
        # Tight VRAM: 22GB with qwen2.5-coder:32b (min_vram 21GB -> 1GB headroom -> 4096)
        self.assertEqual(a._recommended_num_ctx("qwen2.5-coder:32b", {"vram_total_gb": 22.0}), 4096)
        # CPU mode (0GB VRAM -> 4096)
        self.assertEqual(a._recommended_num_ctx("qwen2.5-coder:7b", {"vram_total_gb": 0.0}), 4096)

    def test_recommended_num_ctx_handles_multi_gpu_devices_sum(self):
        gpu = {"vram_total_gb": 29.5, "devices": [{"total": 14.75}, {"total": 14.75}]}
        self.assertEqual(a._recommended_num_ctx("qwen2.5-coder:7b", gpu), 32768)

    def test_agent_llm_call_includes_num_ctx_option(self):
        seen = []

        def fake_ollama(path, method="GET", payload=None, timeout=180.0):
            seen.append(payload)
            return {"message": {"content": "ok"}}

        with mock.patch.object(a, "_unload_video_if_loaded"), \
             mock.patch.object(a, "probe_gpu", return_value={"vram_total_gb": 15.0}), \
             mock.patch.object(a, "ollama_request_json", side_effect=fake_ollama):
            out = a._agent_llm_call("qwen2.5-coder:7b", [{"role": "user", "content": "hi"}])

        self.assertEqual(out, "ok")
        self.assertEqual(seen[0]["options"].get("num_ctx"), 16384)


if __name__ == "__main__":
    unittest.main()
