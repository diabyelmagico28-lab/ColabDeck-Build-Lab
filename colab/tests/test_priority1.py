import sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class Priority(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "AGENT_RUNS_FILE", root / "runs.json"))
        self.enterContext(patch.object(a, "_prune_storage"))
        self.enterContext(patch.object(a.STATE, "agent_runs", {}))
        self.submit = self.enterContext(patch.object(a, "_submit_agent_workflow"))
        self.req = a.AgentRunRequest(goal="inspect", model="local")
        self.rid = a.start_agent_run(self.req)["run_id"]
        self.run = a.STATE.agent_runs[self.rid]

    def test_replay(self):
        cursor = a.get_agent_run(self.rid)["event_cursor"]
        a._update_agent_run(self.rid, status="awaiting_approval", pending_action={"action_id":"once","args":{"secret":"hidden"}})
        a._append_agent_step(self.rid,"worker","ok")
        a._update_agent_run(self.rid, status="completed", pending_action=None, final_answer="done")
        a.STATE._load_agent_runs()
        result = a.get_agent_run(self.rid, after_event=cursor)
        self.assertEqual([e["kind"] for e in result["events"]], ["approval","step","final"])
        self.assertNotIn("hidden",str(result["events"]))
        self.assertFalse(a.get_agent_run(self.rid,after_event=result["event_cursor"])["events"])
        self.submit.assert_called_once()

    def test_gap_forces_snapshot(self):
        a._append_agent_step(self.rid,"worker","ok")
        r = a.get_agent_run(self.rid,self.run["steps"][0]["id"],"invalid")
        self.assertTrue(r["event_reset"])
        self.assertEqual(len(r["steps"]),1)
        self.assertNotIn("after_step",r)
