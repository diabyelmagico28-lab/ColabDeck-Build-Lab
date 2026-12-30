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

    def test_terminal(self):
        for status in ("completed","failed","cancelled"):
            self.run.update(status=status,cancelled=status=="cancelled")
            self.assertEqual(a.cancel_agent_run(self.rid)["status"],status)
            if status!="completed":
                with self.assertRaises(a.HTTPException):
                    a.resume_agent_run(self.rid)
        self.submit.assert_called_once()

    def test_context(self):
        self.req.goal="GitHub https://github.com/org/repo\nbranch: feature/stable\nبدون رفع أو بناء"
        history=[dict(role="system",content="rules"), dict(role="user",content="goal")]+[dict(role="assistant",content="x"*9000)]*12
        a._save_run_checkpoint(self.rid,self.req,history,2,0,"plan")
        ck=self.run["checkpoint"]
        self.assertLessEqual(sum(len(x["content"]) for x in ck["history"]),64000)
        self.assertTrue(ck["constraints"]["local_only"])
        self.assertIn("branch: feature/stable",ck["constraints"]["references"])
        self.assertFalse(ck["constraints"]["build_approved"])

    def test_decision(self):
        import threading
        event=threading.Event()
        self.enterContext(patch.dict(a.STATE.agent_events,{self.rid:event}))
        self.enterContext(patch.dict(a.STATE.agent_decisions,{}))
        self.run.update(status="awaiting_approval",pending_action={"action_id":"safe","tool":"write_file"})
        req=a.AgentApprovalRequest(action_id="safe",approved=True,note="private")
        a.approve_agent_action(self.rid,req)
        receipt=self.run["approval_receipt"]
        self.assertEqual(receipt["action_id"],"safe")
        self.assertNotIn("private",str(receipt))
        with self.assertRaises(a.HTTPException):a.approve_agent_action(self.rid,req)
        self.assertEqual(self.run["_events"][-1]["kind"],"decision")
