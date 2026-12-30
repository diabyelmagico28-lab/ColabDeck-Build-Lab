import sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class Priority(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "MEDIA_DIR", root))
        self.enterContext(patch.object(a, "AGENT_RUNS_FILE", root / "runs.json"))
        self.enterContext(patch.object(a, "_prune_storage"))
        self.enterContext(patch.object(a.STATE, "agent_runs", {}))
        self.submit = self.enterContext(patch.object(a, "_submit_agent_workflow"))
        self.req = a.AgentRunRequest(goal="inspect", model="local")
        self.rid = a.start_agent_run(self.req)["run_id"]
        self.run = a.STATE.agent_runs[self.rid]
        self.assertEqual(self.run["workspace_id"], (root / "workspace-id.txt").read_text("ascii"))

    def test_push(self):
        with patch.object(a,"_PUSH_URL","https://example.invalid/push"), patch.object(a,"_PUSH_SECRET","x"*40), patch.object(a,"_push_device",None), patch.object(a._push_pool,"submit") as send:
            a.register_push(a.PushDevice(device="a"*64))
            a._update_agent_run(self.rid,status="awaiting_approval",pending_action={"action_id":"unique","tool":"read_file","args":{"text":"hidden"}})
            a.STATE.save_agent_runs()
            self.assertEqual(send.call_count,1)
            a._update_agent_run(self.rid,status="completed",pending_action=None,final_answer="hidden")
            self.assertEqual(send.call_count,2)
            self.assertNotIn("hidden",str(send.call_args_list))
            self.assertNotIn("a"*64,a.AGENT_RUNS_FILE.read_text("utf8"))
            a.register_push(a.PushDevice(device="a"*64,enabled=False))
            self.assertIsNone(a._push_device)

    def test_off(self):
        with patch.object(a,"_PUSH_URL",""):
            with self.assertRaises(a.HTTPException):a.register_push(a.PushDevice(device="a"*64))
        with self.assertRaises(ValueError):a.PushDevice(device="invalid")
