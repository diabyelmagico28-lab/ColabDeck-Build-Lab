import sys
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a

PROMPT = "شوفلي كده المشروع ع جيت هب من غير متعدل عليه"
HISTORY = [{"role":"user","content":"المستودع العام للتطوير والبناء:\nhttps://github.com/org/Lab\nفرع البناء: build/test\nالمستودع الخاص الأصلي:\nhttps://github.com/org/Private"},
           {"role":"assistant","content":"https://github.com/evil/wrong"}]


class Inspection(unittest.TestCase):
    def route(self, message=PROMPT, history=HISTORY):
        return a.route_chat_message(a.ChatRouteRequest(message=message, recent_messages=history))

    def test_followup(self):
        for result in (self.route(), self.route("حاول", HISTORY+[dict(role="user",content=PROMPT)])):
            self.assertEqual(result["recommended_tools"], ["github_inspect"])
            self.assertEqual(result["refined_goal"], "github_inspect org/Lab build/test")
            self.assertTrue(result["should_delegate"])

    def test_ambiguity(self):
        for history in (HISTORY[1:], [dict(role="user",content="https://github.com/o/a https://github.com/o/b")]):
            self.assertEqual(self.route(history=history)["suggested_action"], "ask_repository")
        self.assertNotEqual(self.route("اشرح github")["suggested_action"], "ask_repository")

    def test_run(self):
        for approved, code, expected in [(False,200,"cancelled"),(True,404,"failed"),(True,200,"completed")]:
            run = dict(status="queued",steps=[])
            req = a.AgentRunRequest(goal="github_inspect org/Lab build/test", model="test",
                                    mode="orchestrator",enabled_tools=["github_inspect"])
            with patch.object(a.STATE,"agent_runs",{"r":run}),patch.object(a.STATE,"save_agent_runs"), \
                 patch.object(a,"_request_approval",return_value=(approved,"")) as consent, \
                 patch.object(a,"_agent_inference") as infer,patch.object(a,"_github_api_request",
                     side_effect=[(code,{"object":{"sha":"a"*40}}),(200,{"tree":[{"path":"ios"}]})]) as api:
                a._run_agent_workflow("r",req)
                self.assertEqual(run["status"],expected)
                consent.assert_called_once()
                infer.assert_not_called()
                self.assertEqual(api.call_count,0 if not approved else 1 if code==404 else 2)
                for call in api.call_args_list:
                    self.assertEqual(call.args[0],"GET")
                    self.assertTrue(call.args[1].startswith("/repos/org/Lab/"))
                    self.assertIsNone(call.args[2])
                if expected=="completed":
                    self.assertIn("a"*40,run["final_answer"])
                    self.assertIn("ios",run["final_answer"])

    def test_poll_approval_and_reconnect(self):
        import time
        decision = self.route()
        req = a.AgentRunRequest(goal=decision["refined_goal"], model="test", mode="orchestrator",
                                enabled_tools=decision["recommended_tools"], selected_agents=decision["selected_agents"])
        with patch.object(a.STATE,"agent_runs",{}), patch.object(a.STATE,"save_agent_runs"), \
             patch.object(a,"_prune_storage"), patch.object(a,"_github_api_request",
                 side_effect=[(200,{"object":{"sha":"c"*40}}),(200,{"tree":[{"path":"colab"}]})]) as api:
            rid = a.start_agent_run(req)["run_id"]
            def poll(status):
                for _ in range(200):
                    run = a.get_agent_run(rid)
                    if run["status"] == status:
                        return run
                    time.sleep(.01)
                self.fail(run["status"])
            pending = poll("awaiting_approval")["pending_action"]
            with self.assertRaises(a.HTTPException) as error:
                a.approve_agent_action(rid,a.AgentApprovalRequest(approved=True,action_id="stale"))
            self.assertEqual(error.exception.status_code,409)
            with self.assertRaises(a.HTTPException) as missing:
                a.approve_agent_action(rid,a.AgentApprovalRequest(approved=True))
            self.assertEqual(missing.exception.status_code,409)
            api.assert_not_called()
            a.approve_agent_action(rid,a.AgentApprovalRequest(approved=True,action_id=pending["action_id"]))
            result = poll("completed")
            self.assertEqual(a.get_agent_run(rid)["final_answer"],result["final_answer"])
            self.assertIn("colab",result["final_answer"])
            self.assertEqual(api.call_count,2)

    def test_repository_clarification(self):
        result = self.route("https://github.com/org/Lab/tree/topic/a", [dict(role="user", content=PROMPT)])
        self.assertEqual(result["refined_goal"],"github_inspect org/Lab topic/a")
        self.assertEqual(self.route("شوفلي المشروع", HISTORY)["refined_goal"], "github_inspect org/Lab build/test")
        self.assertEqual(self.route("حاول", HISTORY+[dict(role="user",content=PROMPT),
                         dict(role="user",content="حاول"),dict(role="user",content="حاول")])["refined_goal"],
                         "github_inspect org/Lab build/test")

    def test_avoid_wrong_ref(self):
        for request in ["افحص https://github.com/o/r/tree/feature+test",
                        "راجع https://github.com/o/r فرع feat@v2",
                        "افحص https://github.com/o/r فرع dev وفرع prod",
                        "افحص https://github.com/o/r/blob/dev/app.py"]:
            with self.subTest(request=request):
                self.assertEqual(self.route(request)["suggested_action"], "ask_repository")
        self.assertEqual(self.route("افحص https://github.com/o/branching")["refined_goal"],"github_inspect o/branching")
