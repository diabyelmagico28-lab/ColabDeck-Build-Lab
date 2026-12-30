import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class Adaptive(unittest.TestCase):
    def request(self, model="x:7b", goal="fix Swift", **kw):
        return a.AgentRunRequest(model=model, goal=goal, mode="single", **kw)

    def test_sizes(self):
        for tag, mode in [("x:7b", "quality"), ("qwen-14b-Q4_K", "quality"),
                          ("x:20b", "balanced"), ("x:32b", "balanced"), ("x:70b", "fast")]:
            self.assertEqual(a._coding_profile(self.request(tag)), mode)
        with patch.object(a, "load_catalog", return_value=[dict(id="alias", parameters_b=72)]):
            self.assertEqual(a._coding_profile(self.request("alias")), "fast")

    def test_overrides(self):
        for mode in ("quality", "balanced", "fast"):
            req = self.request(performance_mode=mode)
            saved = a.AgentRunRequest(**a._req_snapshot_without_secret(req))
            self.assertEqual(a._coding_profile(saved), mode)
        with self.assertRaises(ValueError):
            self.request(performance_mode="turbo")

    def test_other_tasks(self):
        for goal in ("hello friend", "اعمل فيديو عن تطبيق اندرويد", "generate video for iOS"):
            self.assertEqual(a._coding_profile(self.request(goal=goal)), "off")

    def test_retries(self):
        for mode, count in [("fast", 1), ("balanced", 2), ("quality", 3)]:
            pending = set()
            for i in range(count + 1):
                a._track_result(pending, "write_file", {"path":"A.swift"}, "Wrote A.swift\n" + "Static check FAILED")
                self.assertEqual(a._repair_exhausted(pending, mode), i == count)

    def test_review(self):
        evidence = [dict(role="user", content="Tool result (write_file):\nWrote A.swift\n" + "Static check FAILED")]
        with patch.object(a, "_agent_inference", return_value='{"accepted":true}') as ask:
            for req in (self.request("x:70b"), self.request(self_review=False)):
                a._self_review("run", req, evidence, "done")
            ask.assert_not_called()
            a._self_review("run", self.request(), evidence, "done")
            ask.assert_called_once()
