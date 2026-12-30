import sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class Recovery(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "AGENT_RUNS_FILE", root / "runs.json"))
        self.enterContext(patch.object(a, "_prune_storage"))
        self.enterContext(patch.object(a.STATE, "agent_runs", {}))
        self.submit = self.enterContext(patch.object(a, "_submit_agent_workflow"))

    def start(self, goal="inspect", key="request-12345678"):
        return a.start_agent_run(a.AgentRunRequest(goal=goal, model="local", request_id=key))

    def test_concurrent_retry(self):
        with ThreadPoolExecutor(5) as pool:
            ids = list(pool.map(lambda _: self.start()["run_id"], range(5)))
        self.assertEqual(len(set(ids)), 1)
        self.submit.assert_called_once()
        with self.assertRaises(a.HTTPException) as conflict:
            self.start("changed")
        self.assertEqual(conflict.exception.status_code, 409)
        self.assertNotEqual(self.start(key="request-87654321")["run_id"], ids[0])

    def test_reopen(self):
        rid = self.start()["run_id"]
        a._update_agent_run(rid, status="completed", final_answer="done")
        a.STATE.agent_runs.clear()
        a.STATE._load_agent_runs()
        self.assertEqual(self.start()["run_id"], rid)
        self.submit.assert_called_once()

    def test_stop(self):
        for text in ("وقف متابعة البناء", "أوقف متابعة الـBuild", "وقف متابعة البيلد"):
            result = a.route_chat_message(a.ChatRouteRequest(message=text, local_only=True))
            self.assertEqual(result["suggested_action"], "stop_build_tracking")
            self.assertFalse(result["should_delegate"])
            self.assertFalse(result["recommended_tools"])


    def test_delayed_resume_cannot_restart_completed_run(self):
        rid = self.start()["run_id"]
        a._update_agent_run(rid, status="completed", final_answer="done")
        self.assertEqual(a.resume_agent_run(rid)["status"], "completed")
        self.submit.assert_called_once()

    def test_unpersisted_request_does_not_execute(self):
        with patch.object(a.STATE, "save_agent_runs", side_effect=OSError("disk full")):
            with self.assertRaises(a.HTTPException) as error:
                self.start()
        self.assertEqual(error.exception.status_code, 503)
        self.assertFalse(a.STATE.agent_runs)
        self.submit.assert_not_called()
