import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import agent_core as core
import colab_agent as agent


class AgentProgressTests(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name)
        self.run=dict(run_id="agent_1234567890",goal="fix answer",mode="develop",status="running",steps=[])
        self.path=self.root/"development"/self.run["run_id"]/"task.json"
        self.path.parent.mkdir(parents=True)
        self.media=patch.object(agent,"MEDIA_DIR",self.root)
        self.media.start()
        self.addCleanup(self.media.stop)

    def write(self,**kwargs):
        state=dict(goal=self.run["goal"],repository=core.REPO,tasks=[],turn=0)
        state.update(kwargs)
        core.atomic(self.path,json.dumps(state).encode())

    def test_plan_progress_is_from_persisted_tasks_not_log_count(self):
        self.write(turn=17,tasks=[dict(id=1,title="inspect",status="done",files=["a.py","a.py"]),
                                  dict(id=2,title="repair",status="running",repair=True),
                                  dict(id=3,title="verify",status="pending")])
        progress=agent._agent_progress(self.run)
        self.assertEqual(progress["source"],"development_journal")
        self.assertEqual((progress["task_completed"],progress["task_total"],progress["turn"]),(1,3,17))
        self.assertEqual(progress["tasks"][0]["files_touched"],1)
        self.assertTrue(progress["tasks"][1]["repair"])
        self.assertEqual(progress["phase"],"executing")
        self.assertIsNone(progress["review_total"])

    def test_review_receipts_and_recovery(self):
        tasks=[dict(id=1,title="edit",status="done")]
        self.write(tasks=tasks,turn=11,review_total_sections=4,section_receipts=["a","b"])
        progress=agent._agent_progress(self.run)
        self.assertEqual(progress["phase"],"reviewing")
        self.assertEqual((progress["review_completed"],progress["review_total"]),(2,4))
        self.write(tasks=tasks,pending_tool={"tool":"patch_file"},review_total_sections=4,section_receipts=["a","b"])
        result=agent._agent_progress(dict(self.run,status="paused"))
        self.assertTrue(result["recovery_required"])
        self.assertEqual(result["active_tool"],"patch_file")

    def test_missing_or_mismatched_journal_never_fabricates_counts(self):
        progress=agent._agent_progress(self.run)
        self.assertIsNone(progress["task_total"])
        self.assertEqual(progress["phase"],"planning")
        self.write(goal="other task")
        progress=agent._agent_progress(self.run)
        self.assertFalse(progress["available"])
        self.assertIsNone(progress["task_total"])
        self.path.write_bytes(b"{broken")
        self.assertFalse(agent._agent_progress(self.run)["available"])

    def test_general_run_reports_checkpoint_not_a_completion_percent(self):
        run=dict(self.run,mode="team",checkpoint={"step_index":5,"phase":"worker"},
                 pending_action={"tool":"gemini_request","args":{"messages":"private"}})
        progress=agent._agent_progress(run)
        self.assertEqual(progress["batch_steps"],5)
        self.assertEqual(progress["active_tool"],"gemini_request")
        self.assertIsNone(progress["task_total"])
        self.assertNotIn("private",json.dumps(progress))
        self.assertEqual(agent._agent_progress(dict(run,status="completed"))["phase"],"completed")

    def test_get_and_list_project_same_progress_without_mutating_run(self):
        self.write(turn=2,tasks=[dict(id=1,title="check",status="running")])
        with patch.object(agent.STATE,"agent_runs",{self.run["run_id"]:self.run}):
            first=agent.get_agent_run(self.run["run_id"])
            listed=agent.list_agent_runs()["runs"][0]
        self.assertEqual(first["progress"],listed["progress"])
        self.assertNotIn("progress",self.run)


if __name__=="__main__":
    unittest.main()
