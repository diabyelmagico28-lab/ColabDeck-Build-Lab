import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import agent_core as core
import colab_agent as agent


class ProjectIntelligenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "source"
        self.root.mkdir()

    def put(self, name, text):
        p = self.root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")
        return p

    def test_incremental_reload_detects_same_size_edit_and_removal(self):
        file = self.put("main.py", "def apple(): pass\n")
        self.put("other.py", "def other(): pass\n")
        first = core.Project(self.root)
        self.assertEqual(first.repository_index.refresh()["updated"], 2)
        second = core.Project(self.root)
        with patch.object(core, "outline", wraps=core.outline) as parser:
            self.assertEqual(second.repository_index.refresh()["reused"], 2)
            parser.assert_not_called()
            old = file.stat()
            self.put("main.py", "def berry(): pass\n")
            os.utime(file, ns=(old.st_atime_ns, old.st_mtime_ns))
            (self.root / "other.py").unlink()
            stats = second.repository_index.refresh()
            self.assertEqual((stats["updated"], stats["removed"]), (1, 1))
            self.assertEqual(parser.call_count, 1)
        self.assertIn("berry", second.index("main.py")["symbols"])
        self.assertNotIn("apple", second.index("main.py")["symbols"])

    def test_metadata_privacy_and_corrupt_cache(self):
        self.put("main.py", "# unique private sentence\ndef public_function(): pass\n")
        self.put("sensitive.py", "token = 'ghp_" + "A"*36 + "'\n")
        project = core.Project(self.root)
        stats = project.repository_index.refresh()
        self.assertEqual(stats["indexed"], 1)
        cache = project.repository_index.cache_path
        text = cache.read_text(encoding="utf-8")
        self.assertNotIn("unique private sentence", text)
        self.assertNotIn("sensitive.py", text)
        obj = json.loads(text)
        obj["entries"]["main.py"]["outline"] = {}
        cache.write_text(json.dumps(obj), encoding="utf-8")
        rebuilt = core.Project(self.root)
        self.assertEqual(rebuilt.repository_index.refresh()["updated"], 1)
        self.assertIn("public_function", rebuilt.index("main.py")["symbols"])

    def test_rank_dependencies_and_isolation(self):
        self.put("pkg/helpers.py", "def payment_total(): return 0\n")
        self.put("pkg/service.py", "from .helpers import payment_total\ndef checkout(): return payment_total()\n")
        self.put("UI.swift", "struct CheckoutScreen { let service: PaymentService }\n")
        self.put("Payment.swift", "struct PaymentService {}\n")
        for i in range(30):
            self.put(f"A{i:02d}.py", "def noise(): pass\n")
        project = core.Project(self.root)
        context = project.project_context("payment total checkout", 4)
        selected = [f["path"] for f in context["files"]]
        self.assertIn("pkg/helpers.py", selected)
        self.assertIn("pkg/service.py", selected)
        graph = project.repository_index.graph()
        self.assertIn("pkg/helpers.py", graph["pkg/service.py"])
        self.assertIn("Payment.swift", graph["UI.swift"])
        data = json.loads(project.tool("get_dependencies", {"path":"pkg/helpers.py"}, None)["content"])
        self.assertIn("pkg/service.py", data["dependents"])
        other = self.root.parent / "other"
        other.mkdir()
        (other / "different.py").write_text("def other(): pass", encoding="utf-8")
        isolated = core.Project(other)
        self.assertEqual(isolated.repository_index.refresh()["indexed"], 1)
        self.assertNotIn("pkg/helpers.py", isolated.repository_index.entries)

    def test_context_budget_and_pinned_content(self):
        messages = [{"role":"system","content":"Never build without approval."},
                    {"role":"user","content":"Fix checkout payment. Preserve previous changes."}]
        for i in range(15):
            messages += [{"role":"assistant","content":"Old irrelevant " * 90},
                         {"role":"user","content":"Old result " * 90}]
        messages += [{"role":"user","content":"LATEST evidence about payment."}]
        with patch.object(agent, "_recommended_num_ctx", return_value=4096), \
             patch.object(agent, "_detect_model_context", return_value=2048), \
             patch.object(agent, "_model_supports_tools", return_value=False):
            packed, tools, window, output, _, stats = agent._pack_local_context("test", messages)
        self.assertEqual(window, 2048)
        self.assertIsNone(tools)
        self.assertTrue(stats["compacted"])
        self.assertLessEqual(stats["input_estimate"]+output+96, window)
        self.assertEqual(packed[0], messages[0])
        self.assertEqual(packed[1], messages[1])
        self.assertEqual(packed[-1], messages[-1])
        self.assertGreater(core.estimate_context_tokens("\u0645"*100), core.estimate_context_tokens("m"*100))
        self.assertEqual(len(messages), 33)

    def test_detect_local_metadata_cached(self):
        response = {"model_info":{"general.architecture":"test","test.context_length":8192}}
        with patch.dict(agent._MODEL_CONTEXT_CACHE, {}, clear=True), \
             patch.object(agent, "load_catalog", return_value=[]), \
             patch.object(agent, "ollama_request_json", return_value=response) as request:
            self.assertEqual(agent._detect_model_context("example:7b"), 8192)
            self.assertEqual(agent._detect_model_context("example:7b"), 8192)
            request.assert_called_once()


if __name__ == "__main__":
    unittest.main()
