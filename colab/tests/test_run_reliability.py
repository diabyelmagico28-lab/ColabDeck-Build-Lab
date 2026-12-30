"""Offline reliability and cost controls: no provider or GPU calls."""
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class RunReliabilityTests(unittest.TestCase):
    def setUp(self):
        self.run = "agent_1234567890"
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "AGENT_RUNS_FILE", self.root/"runs.json"))
        self.enterContext(patch.object(a, "MEDIA_DIR", self.root))
        self.enterContext(patch.dict(a.STATE.agent_runs, {self.run: {
            "status": "running", "model": "local", "token_budget": 10000, "tokens_used": 0,
            "token_estimated_calls": 0, "checkpoint": {"req_snapshot": {"goal": "test", "model": "local"}}}}, clear=True))
        self.messages = [{"role": "user", "content": "hello"}]
        # Freeze model resource discovery: this suite never queries a real provider.
        self.enterContext(patch.object(a,"_detect_model_context",return_value=None))
        self.enterContext(patch.object(a,"_recommended_num_ctx",return_value=4096))

    def test_budget_reserves_before_network_and_reconciles_usage(self):
        def inference(model, messages, *, max_output_tokens, usage, tools=None, context_window=None):
            self.assertGreater(a.STATE.agent_runs[self.run]["tokens_used"], 0)
            self.assertLessEqual(max_output_tokens, 4096)
            self.assertTrue(a.AGENT_RUNS_FILE.is_file())
            usage["total"] = 125
            return "reply"
        with patch.object(a, "_agent_llm_call", side_effect=inference):
            self.assertEqual(a._agent_inference(self.run, "local", self.messages), "reply")
        self.assertEqual(a.STATE.agent_runs[self.run]["tokens_used"], 125)
        self.assertEqual(a.STATE.agent_runs[self.run]["token_estimated_calls"], 0)

    def test_exhausted_budget_blocks_providers(self):
        a.STATE.agent_runs[self.run]["tokens_used"] = 9999
        with patch.object(a, "_agent_llm_call") as local, patch.object(a, "_request_approval") as cloud:
            with self.assertRaises(a.AgentBudgetExceeded):
                a._agent_inference(self.run, "local", self.messages)
            local.assert_not_called()
            cloud.assert_not_called()

    def test_fallback_explicit_approval_only_and_usage(self):
        a.STATE.agent_runs[self.run]["fallback_model"] = "gemini:gemini-2.5-flash"
        def approval(run, tool, args, *, result_usage=None):
            self.assertEqual(tool, "gemini_request")
            self.assertEqual(args["model"], "gemini-2.5-flash")
            self.assertGreater(args["max_output_tokens"], 0)
            result_usage["total"] = 99
            return True, "approved reply"
        with patch.object(a, "_agent_llm_call", side_effect=urllib.error.URLError("offline")), \
             patch.object(a, "_request_approval", side_effect=approval) as cloud:
            self.assertEqual(a._agent_inference(self.run, "local", self.messages), "approved reply")
            cloud.assert_called_once()
        state = a.STATE.agent_runs[self.run]
        self.assertEqual(state["last_inference_model"], "gemini:gemini-2.5-flash")
        self.assertEqual(state["token_estimated_calls"], 1)
        self.assertGreater(state["tokens_used"], 99)

    def test_no_implicit_fallback(self):
        with patch.object(a, "_agent_llm_call", side_effect=urllib.error.URLError("offline")), \
             patch.object(a, "_request_approval") as cloud:
            with self.assertRaises(a.AgentInferenceInterrupted):
                a._agent_inference(self.run, "local", self.messages)
            cloud.assert_not_called()

    def test_request_contract_and_team(self):
        req = a.AgentRunRequest(goal="test", model="local", mode="team", require_approval=False,
                                auto_ecc_guardrails=False, token_budget=10000)
        with patch.object(a, "_submit_agent_workflow"), patch.object(a, "_prune_storage"):
            result = a.start_agent_run(req)
            self.assertEqual(result["token_budget"], 10000)
            self.assertTrue(result["checkpoint"]["req_snapshot"]["require_approval"])
        with self.assertRaises(ValueError):
            a.AgentRunRequest(goal="test", model="local", max_steps=a.agent_core.MAX_AGENT_STEPS+1)
        with self.assertRaises(ValueError):
            a.AgentRunRequest(goal="test", model="local", token_budget=0)


    def test_saved_budget_and_resume_never_reset(self):
        run = a.STATE.agent_runs[self.run]
        run.update(tokens_used=4500, token_estimated_calls=1)
        a.STATE.save_agent_runs(strict=True)
        loaded = type(a.STATE).__new__(type(a.STATE))
        loaded.agent_runs = {}
        loaded._load_agent_runs()
        recovered = loaded.agent_runs[self.run]
        self.assertEqual(recovered["status"], "paused")
        self.assertEqual(recovered["tokens_used"], 4500)
        self.assertEqual(recovered["token_estimated_calls"], 1)
        run["status"] = "paused"
        with patch.object(a, "_submit_agent_workflow") as submit:
            result = a.resume_agent_run(self.run, a.AgentResumeRequest(add_tokens=2000))
            self.assertEqual(result["token_budget"], 12000)
            self.assertEqual(result["tokens_used"], 4500)
            submit.assert_called_once()

    def test_preflight_failure_and_worker_guard(self):
        with patch.object(a.STATE, "save_agent_runs", side_effect=OSError("disk unavailable")), \
             patch.object(a, "_agent_llm_call") as local:
            with self.assertRaises(a.AgentInferenceInterrupted):
                a._agent_inference(self.run, "local", self.messages)
            local.assert_not_called()
        a.STATE.agent_runs[self.run]["status"] = "paused"
        with patch.object(a, "_ACTIVE_AGENT_WORKERS", {self.run}), patch.object(a, "_submit_agent_workflow") as submit:
            with self.assertRaises(a.HTTPException) as caught:
                a.resume_agent_run(self.run)
            self.assertEqual(caught.exception.status_code, 409)
            submit.assert_not_called()

    def test_one_gemini_claim_per_action(self):
        import threading
        run = a.STATE.agent_runs[self.run]
        run["pending_action"] = {"tool": "gemini_request", "action_id": "one"}
        with patch.dict(a.STATE.agent_events, {self.run: threading.Event()}):
            with self.assertRaises(a.HTTPException):
                a.claim_gemini_action(self.run, a.GeminiClaimRequest(action_id="stale"))
            a.claim_gemini_action(self.run, a.GeminiClaimRequest(action_id="one"))
            with self.assertRaises(a.HTTPException):
                a.claim_gemini_action(self.run, a.GeminiClaimRequest(action_id="one"))
        route = next(r for r in a.app.routes if r.path.endswith("/claim-gemini"))
        self.assertIn(a.verify_token, [dep.call for dep in route.dependant.dependencies])

    def test_workspace_identity_and_load(self):
        identity = a._workspace_identity()
        self.assertEqual(len(identity), 32)
        self.assertEqual(a._workspace_identity(), identity)
        self.assertEqual(a._active_agent_count(), 1)
        other = self.root/"other"
        other.mkdir()
        with patch.object(a, "MEDIA_DIR", other):
            self.assertNotEqual(a._workspace_identity(), identity)

    def test_provider_generation_cap_and_actual_counts(self):
        result = {"message": {"content": "ok"}, "prompt_eval_count": 200, "eval_count": 25}
        with patch.object(a, "_unload_video_if_loaded"), patch.object(a, "ollama_request_json", return_value=result) as call:
            self.assertEqual(a._agent_inference(self.run, "local", self.messages), "ok")
        self.assertEqual(call.call_args.kwargs["payload"]["options"]["num_predict"], 1024)
        self.assertEqual(call.call_args.kwargs["payload"]["options"]["num_ctx"], 4096)
        self.assertEqual(a.STATE.agent_runs[self.run]["tokens_used"], 225)

    def test_swift_wire_fields(self):
        root = Path(__file__).resolve().parents[2]/"ios"/"ColabDeck"
        client = (root/"Services"/"ColabAPIClient.swift").read_text(encoding="utf-8")
        model = (root/"Models"/"AgentModels.swift").read_text(encoding="utf-8")
        req = a.app.openapi()["components"]["schemas"]["AgentRunRequest"]["properties"]
        self.assertIn("token_budget", req)
        self.assertIn("fallback_model", req)
        for field in ("token_budget", "fallback_model", "add_tokens", "usage_tokens", "claim-gemini"):
            self.assertIn(field, client)
        for field in ("token_budget", "fallback_model", "tokens_used", "token_estimated_calls", "workspace_id"):
            self.assertIn(field, model)


    def test_truncated_local_answer_is_not_executed(self):
        response = {"message": {"content": "partial"}, "done_reason": "length",
                    "prompt_eval_count": 200, "eval_count": 4096}
        with patch.object(a, "_unload_video_if_loaded"), patch.object(a, "ollama_request_json", return_value=response):
            with self.assertRaises(a.AgentInferenceInterrupted):
                a._agent_inference(self.run, "local", self.messages)
        self.assertEqual(a.STATE.agent_runs[self.run]["tokens_used"], 4296)
