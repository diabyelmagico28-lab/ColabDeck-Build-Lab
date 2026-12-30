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

    def test_pair(self):
        from concurrent.futures import ThreadPoolExecutor
        code=a.issue_pairing()["code"]
        def attempt(_):
            try:return a._claim_pair(code)==a.AUTH_TOKEN
            except a.HTTPException:return False
        with ThreadPoolExecutor(6) as pool:self.assertEqual(sum(pool.map(attempt,range(6))),1)
        code=a.issue_pairing()["code"]
        with patch.object(a.time,"monotonic",return_value=a.time.monotonic()+301):
            self.assertFalse(attempt(None))

    def test_read_only(self):
        for tool in ["patch_file","git_push","run_command","github_api","write_file"]:
            with self.assertRaises(ValueError):
                a.AgentRunRequest(goal="inspect",model="local",access_mode="plan",enabled_tools=[tool])
        req=a.AgentRunRequest(goal="inspect",model="local",access_mode="plan",enabled_tools=["read_file"])
        self.assertEqual(a.start_agent_run(req)["access_mode"],"plan")
