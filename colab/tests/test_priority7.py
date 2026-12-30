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
        a._terminal_append(self.rid,"password=hidden\nAuthorization: Bearer hidden\n\x1b[31mred\x1b[0m\n"+a.AUTH_TOKEN)
        page=a.terminal_page(self.rid)
        self.assertNotIn("hidden",str(page))
        self.assertNotIn(a.AUTH_TOKEN,str(page))
        self.assertNotIn("\x1b",str(page["lines"]))
        self.assertEqual(a.terminal_page(self.rid,page["cursor"])["lines"],[])
        a._terminal_append(self.rid,"done")
        self.assertEqual(a.terminal_page(self.rid,page["cursor"])["lines"],["done"])
        with self.assertRaises(a.HTTPException):a.terminal_page("missing")

    def test_limit(self):
        for n in range(250):a._terminal_append(self.rid,str(n))
        page=a.terminal_page(self.rid,"lost")
        self.assertTrue(page["reset"])
        self.assertEqual(len(page["lines"]),200)
        self.assertEqual(page["lines"][-1],"249")
    def test_command_capture(self):
        import io
        from unittest.mock import MagicMock
        proc=MagicMock(stdout=io.BytesIO(b"first\nsecond\n"),returncode=0)
        with patch.object(a.subprocess,"Popen",return_value=proc):
            a._run_scoped_tool(self.rid,"run_command",{"command":"echo hello","cmd":"echo hello"},None)
        self.assertIn("second",a.terminal_page(self.rid)["lines"])
