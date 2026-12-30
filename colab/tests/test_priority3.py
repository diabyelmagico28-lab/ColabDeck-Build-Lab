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

    def test_sdk_replay(self):
        a._append_agent_step(self.rid,"worker","read","read_file",status="ok")
        a._update_agent_run(self.rid,status="awaiting_approval",pending_action={"action_id":"x1","tool":"patch_file","args":{"token":"hidden"}})
        batch=a.acp_activity(self.rid)
        self.assertEqual(batch["messages"][0]["params"]["update"]["status"],"completed")
        self.assertNotIn("hidden",str(batch))
        self.assertEqual(batch["messages"][-1]["method"],"session/request_permission")
        self.assertFalse(a.acp_activity(self.rid,batch["cursor"])["messages"])
        a._update_agent_run(self.rid,status="completed",pending_action=None,final_answer="done")
        final=a.acp_activity(self.rid,batch["cursor"])
        self.assertEqual(len(final["messages"]),1)
        self.assertEqual(final["messages"][0]["params"]["update"]["content"]["text"],"done")
        self.submit.assert_called_once()

    def test_malformed(self):
        with self.assertRaises(ValueError):
            a._acp_params("session/update",{"sessionId":"x","update":{"sessionUpdate":"tool_call"}})
        with self.assertRaises(ValueError):
            a._acp_params("tools/execute",{})

    def test_shared_fixture(self):
        import json
        source=(Path(__file__).resolve().parents[2]/"ios/Tests/ColabDeckTests/ContractTests.swift").read_text("utf8")
        fixture=json.loads(source.split('let acpFixture = #"')[1].split('"#')[0])
        for msg in fixture["messages"]:
            self.assertEqual(a._acp_params(msg["method"],msg["params"]),msg["params"])


    def test_acp_consent_conflict(self):
        import threading
        event=threading.Event()
        self.enterContext(patch.dict(a.STATE.agent_events,{self.rid:event}))
        self.enterContext(patch.dict(a.STATE.agent_decisions,{}))
        self.run.update(status="awaiting_approval",pending_action={"tool":"write_file","action_id":"id1"})
        message={"jsonrpc":"2.0","id":"id1","result":{"outcome":{"outcome":"selected","optionId":"reject"}}}
        with self.assertRaises(a.HTTPException):
            a.approve_agent_action(self.rid,a.AgentApprovalRequest(approved=True,action_id="id1",acp_response=message))
        self.assertFalse(event.is_set())
        a.approve_agent_action(self.rid,a.AgentApprovalRequest(approved=False,action_id="id1",acp_response=message))
        self.assertFalse(a.STATE.agent_decisions[self.rid]["approved"])
