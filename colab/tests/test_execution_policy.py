"""Offline regression checks for shared execution policy and resumable limits."""
import unittest
from unittest.mock import patch

from pydantic import ValidationError
import colab_agent as agent


class ExecutionPolicyTests(unittest.TestCase):
    def test_presets_explicit_limits_and_invalid_values(self):
        for mode, steps in (("quick", 6), ("standard", 16), ("deep", 40), ("long_running", 80)):
            req = agent.AgentRunRequest(goal="check", model="local", execution_mode=mode)
            self.assertEqual(req.max_steps, steps)
        self.assertEqual(agent.AgentRunRequest(goal="check", model="local").max_steps, 6)
        req = agent.AgentRunRequest(goal="check", model="local", execution_mode="deep", max_steps=12)
        self.assertEqual(req.max_steps, 12)
        for kwargs in ({"max_steps": 81}, {"time_budget_seconds": 29}, {"execution_mode": []}):
            with self.assertRaises(ValidationError):
                agent.AgentRunRequest(goal="check", model="local", **kwargs)

    def test_resume_preserves_new_budget_and_original_checkpoint(self):
        for mode in ("team", "orchestrator", "develop"):
            with self.subTest(mode=mode):
                req = agent.AgentRunRequest(goal="check", model="local", mode=mode, max_steps=6)
                run_id = "agent_1234567890"
                checkpoint = dict(req_snapshot=agent._req_snapshot_without_secret(req),
                                  history=[{"role": "user", "content": "prior evidence"}],
                                  step_index=6, agent_index=2)
                runs = {run_id: dict(status="paused", mode=mode, checkpoint=checkpoint,
                                     token_budget=128000)}
                with patch.object(agent.STATE, "agent_runs", runs), \
                     patch.object(agent.STATE, "save_agent_runs"), \
                     patch.object(agent, "_submit_agent_workflow") as submit:
                    agent.resume_agent_run(run_id, agent.AgentResumeRequest(extra_steps=40))
                    submitted_req = submit.call_args.args[1]
                    self.assertEqual(submitted_req.max_steps, 40)
                    self.assertEqual(runs[run_id]["checkpoint"]["req_snapshot"]["max_steps"], 40)
                    self.assertEqual(runs[run_id]["checkpoint"]["history"], checkpoint["history"])
                    self.assertEqual(runs[run_id]["checkpoint"]["agent_index"], 2)
                    self.assertNotIn("github_token", runs[run_id]["checkpoint"]["req_snapshot"])


    def _run_fixture(self, req, **fields):
        run_id = "agent_1234567890"
        run = dict(status="running", mode=req.mode, steps=[], checkpoint={},
                   token_budget=req.token_budget, **fields)
        return run_id, {run_id: run}

    def test_checkpoint_excludes_exact_credential(self):
        req = agent.AgentRunRequest(goal="test", model="local", github_token="test-token-not-real")
        rid, runs = self._run_fixture(req)
        with patch.object(agent.STATE, "agent_runs", runs), patch.object(agent.STATE, "save_agent_runs"):
            agent._save_run_checkpoint(rid, req,
                [{"role": "user", "content": "receipt test-token-not-real"}], 1, 0,
                "plan test-token-not-real", "answer test-token-not-real", strict=True)
            self.assertNotIn("test-token-not-real", str(runs[rid]["checkpoint"]))

    def test_journal_is_durable_before_tool_and_cleared_with_receipt(self):
        req = agent.AgentRunRequest(goal="test", model="local")
        rid, runs = self._run_fixture(req)
        with patch.object(agent.STATE, "agent_runs", runs), \
             patch.object(agent.STATE, "save_agent_runs") as save:
            save.side_effect = OSError("disk unavailable")
            with self.assertRaises(agent.AgentInferenceInterrupted):
                agent._begin_workflow_action(rid, "write_file")
            self.assertNotIn("inflight_action", runs[rid])
            save.side_effect = None
            agent._begin_workflow_action(rid, "write_file")
            self.assertEqual(runs[rid]["inflight_action"]["tool"], "write_file")
            self.assertNotIn("args", runs[rid]["inflight_action"])
            save.side_effect = OSError("disk unavailable")
            with self.assertRaises(agent.AgentInferenceInterrupted):
                agent._save_run_checkpoint(rid, req, [], 1, 0, "plan", finish_action=True)
            self.assertIn("inflight_action", runs[rid])
            self.assertEqual(runs[rid]["checkpoint"], {})
            save.side_effect = None
            agent._save_run_checkpoint(rid, req, [{"role": "user", "content": "receipt"}],
                                       1, 0, "plan", finish_action=True)
            self.assertNotIn("inflight_action", runs[rid])
            self.assertEqual(runs[rid]["checkpoint"]["step_index"], 1)

    def test_tool_failure_after_side_effect_keeps_unknown_outcome(self):
        import tempfile
        from pathlib import Path
        req = agent.AgentRunRequest(goal="test journal", model="local", mode="single",
                                    enabled_tools=["write_file"], require_approval=True)
        rid, runs = self._run_fixture(req)
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "result.txt"
            def effect(*args):
                self.assertEqual(runs[rid]["inflight_action"]["tool"], "write_file")
                target.write_text("once")
                raise OSError("lost tool receipt")
            with patch.object(agent.STATE, "agent_runs", runs), \
                 patch.object(agent.STATE, "save_agent_runs"), \
                 patch.object(agent, "TEST_MODE", False), \
                 patch.object(agent, "_coding_profile", return_value="off"), \
                 patch.object(agent, "_agent_inference", return_value='{"tool":"write_file","args":{"path":"result.txt","content":"once"}}'), \
                 patch.object(agent, "_request_approval", return_value=(True, "")), \
                 patch.object(agent, "_workflow_tool", side_effect=effect) as tool:
                agent._run_agent_workflow(rid, req)
                tool.assert_called_once()
                self.assertEqual(target.read_text(), "once")
                self.assertEqual(runs[rid]["status"], "paused")
                self.assertEqual(runs[rid]["inflight_action"]["tool"], "write_file")
                self.assertIn("غير مؤكدة", runs[rid]["error"])

    def test_interrupted_action_survives_real_state_reload(self):
        import tempfile
        from pathlib import Path
        req = agent.AgentRunRequest(goal="test disk", model="local", mode="single")
        rid, runs = self._run_fixture(req)
        runs[rid]["checkpoint"] = {"req_snapshot": agent._req_snapshot_without_secret(req)}
        with tempfile.TemporaryDirectory() as directory, \
             patch.object(agent, "AGENT_RUNS_FILE", Path(directory) / "runs.json"), \
             patch.object(agent.STATE, "agent_runs", runs):
            agent._begin_workflow_action(rid, "write_file")
            restored = agent.RuntimeState().agent_runs[rid]
            self.assertEqual(restored["status"], "paused")
            self.assertTrue(restored["can_resume"])
            self.assertEqual(restored["inflight_action"]["tool"], "write_file")
            self.assertIn("غير مؤكدة", restored["error"])
            agent._save_run_checkpoint(rid, req, [], 1, 0, "plan", finish_action=True)
            settled = agent.RuntimeState().agent_runs[rid]
            self.assertNotIn("inflight_action", settled)
            self.assertEqual(settled["checkpoint"]["step_index"], 1)

    def test_review_resumes_without_repeating_planner_or_worker(self):
        req = agent.AgentRunRequest(goal="test plan", model="local", mode="team")
        rid, runs = self._run_fixture(req)
        with patch.object(agent.STATE, "agent_runs", runs), \
             patch.object(agent.STATE, "save_agent_runs"), \
             patch.object(agent, "TEST_MODE", False), \
             patch.object(agent, "_coding_profile", return_value="off"), \
             patch.object(agent, "_agent_inference", side_effect=["plan", "answer",
                         agent.AgentInferenceInterrupted("provider paused")]):
            agent._run_agent_workflow(rid, req)
            self.assertEqual(runs[rid]["status"], "paused")
            checkpoint = runs[rid]["checkpoint"]
            self.assertEqual(checkpoint["phase"], "review")
            self.assertEqual(checkpoint["final_answer"], "answer")
            with patch.object(agent, "_agent_inference", return_value="reviewed") as inference:
                agent._run_agent_workflow(rid, req, checkpoint)
                self.assertEqual(inference.call_count, 1)
                self.assertEqual(runs[rid]["status"], "completed")
                self.assertEqual([x["role"] for x in runs[rid]["steps"]], ["planner", "worker", "reviewer"])

    def test_rejected_edit_review_reopens_worker_phase(self):
        req = agent.AgentRunRequest(goal="test edit", model="local", mode="team")
        rid, runs = self._run_fixture(req)
        runs[rid]["steps"] = [{"tool": "write_file", "status": "ok", "output": "Wrote a.py"}]
        runs[rid]["ecc_evidence"] = {"last_check": "tool returned successfully, assess relevance"}
        checkpoint = dict(phase="review", final_answer="edited", plan_text="plan",
                          history=[{"role": "system", "content": "rules"}, {"role": "user", "content": "goal"}])
        with patch.object(agent.STATE, "agent_runs", runs), \
             patch.object(agent.STATE, "save_agent_runs"), \
             patch.object(agent, "TEST_MODE", False), \
             patch.object(agent, "_coding_profile", return_value="off"), \
             patch.object(agent, "_agent_inference", return_value='{"accepted":false,"reason":"fix required"}'):
            agent._run_agent_workflow(rid, req, checkpoint)
            self.assertEqual(runs[rid]["status"], "paused")
            self.assertEqual(runs[rid]["checkpoint"]["phase"], "worker")
            self.assertEqual(runs[rid]["checkpoint"]["final_answer"], "")
            self.assertIn("fix required", runs[rid]["checkpoint"]["history"][-1]["content"])

    def test_resume_uncertain_tool_requires_fresh_mutation_approval(self):
        req = agent.AgentRunRequest(goal="test resume", model="local", mode="single",
                                    enabled_tools=["write_file"], require_approval=False,
                                    sandbox_auto_approve=True, max_steps=1)
        rid, runs = self._run_fixture(req)
        runs[rid].update(status="paused", inflight_action={"tool": "write_file"},
                         checkpoint=dict(req_snapshot=agent._req_snapshot_without_secret(req),
                                         history=[{"role": "system", "content": "rules"},
                                                  {"role": "user", "content": "goal"}]))
        with patch.object(agent.STATE, "agent_runs", runs), \
             patch.object(agent.STATE, "save_agent_runs"), \
             patch.object(agent, "_submit_agent_workflow") as submit:
            agent.resume_agent_run(rid)
            self.assertTrue(runs[rid]["recovery_guard"])
            self.assertNotIn("inflight_action", runs[rid])
            self.assertTrue(runs[rid]["checkpoint"]["recovery_notice"])
            checkpoint = submit.call_args.args[2]
            with patch.object(agent, "TEST_MODE", False), \
                 patch.object(agent, "_coding_profile", return_value="off"), \
                 patch.object(agent, "_agent_inference", return_value='{"tool":"write_file","args":{"path":"x.py","content":"x=1"}}'), \
                 patch.object(agent, "_request_approval", return_value=(False, "not confirmed")) as request, \
                 patch.object(agent, "_workflow_tool") as tool:
                agent._run_agent_workflow(rid, req, checkpoint)
                request.assert_called_once()
                tool.assert_not_called()


if __name__ == "__main__":
    unittest.main()
