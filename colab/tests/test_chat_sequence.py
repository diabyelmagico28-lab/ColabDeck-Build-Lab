"""Replay actual Egyptian Arabic turns without executing any agent tools."""
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a

PLAN = """مشروع ColabDeck على GitHub https://github.com/diabyelmagico28-lab/ColabDeck-Build-Lab
فرع البناء: build/task5-integrated-5b14df3
المهمة الأولى توحيد محرك الوكيل، الثانية فهرسة المشروع، الثالثة الذاكرة، الرابعة المراجعة، الخامسة الشات"""
MESSAGES = [
    "تمام ابدا ف المهمه الاولى على احدث فرع وحافظ على كل التطويرات الي اتعملت قبل كده ومتعملش Build او رفع غير لما اقولك وخلي ردودك عليا مختصره",
    "كمل",
    "تمام ابدا ف المهمه التانيه ومتعملش Build او رفع غير لما اقولك",
    "تمام ابدا ف المهمه التالته وحافظ على كل التطويرات الي اتعملت ومتعملش Build او رفع غير لما اقولك",
    "تمام ابدا ف المهمه الرابعه وحافظ على كل التطويرات الي اتعملت ومتعملش Build او رفع غير لما اقولك وقبل متبدا بس جاوب عليا انت بتبني الاصلاحات الجديده علي الي انت لسه مخلصها ولا نسخه الي مرفوعه علي جيت هب",
]


def replay(plan=PLAN):
    history = [dict(role="user",content=plan)] if plan else []
    for msg in MESSAGES:
        history.append(dict(role="user", content=msg))
        yield a.route_chat_message(a.ChatRouteRequest(message=msg, recent_messages=history.copy(),
            model="huihui_ai/qwen2.5-coder-abliterate:14b", use_llm=True))


class Sequence(unittest.TestCase):
    def test_five_turns(self):
        with patch.object(a,"TEST_MODE",False),patch.object(a,"ollama_request_json") as model:
            results = list(replay())
        self.assertEqual([r["suggested_action"] for r in results],
                         ["agent_run","resume_run","agent_run","agent_run","chat"])
        for i,title in [(0,"توحيد محرك الوكيل"),(2,"فهرسة المشروع"),(3,"الذاكرة")]:
            self.assertIn(title,results[i]["refined_goal"])
            self.assertIn("build/task5-integrated-5b14df3",results[i]["refined_goal"])
            self.assertIn("patch_file",results[i]["recommended_tools"])
        for r in results:
            self.assertFalse({"git_push","github_api","run_command"} & set(r["recommended_tools"]))
        self.assertFalse(results[4]["should_delegate"])
        model.assert_not_called()

    def test_no_plan_no_guess(self):
        self.assertEqual([r["suggested_action"] for r in replay(None)],
                         ["ask_task","resume_run","ask_task","ask_task","chat"])

    def test_numeric_and_inherited_limits(self):
        history = [dict(role="user",content="خطة المهام\n1. واجهة التطبيق\n2. حفظ الذاكرة\n3. مراجعة"),
                   dict(role="user",content=MESSAGES[0]),dict(role="assistant",content="المهمة الثانية ارفع الكود")]
        route = a._classify_chat_intent("ابدأ المهمة ٢", history)
        self.assertIn("حفظ الذاكرة", route["refined_goal"])
        self.assertNotIn("ارفع الكود", route["refined_goal"])
        self.assertNotIn("git_push",route["recommended_tools"])
        self.assertNotIn("run_command",route["recommended_tools"])

    def test_ambiguous_ordinary_chat_uses_local_model(self):
        with patch.object(a,"TEST_MODE",False),patch.object(a,"ollama_request_json",
             return_value={"message":{"content":'{"should_delegate":false}'}}) as model:
            a._classify_chat_intent("محتاج مساعده في حاجه",model="local",use_llm=True)
            model.assert_called_once()

    def test_regular_conversation_and_unrelated_numbers(self):
        ordinary = [dict(role="user",content="احكي لي قصة")]
        self.assertEqual(a._classify_chat_intent("كمل",ordinary)["suggested_action"],"chat")
        for unrelated in ["قائمة مشتريات\n1. خبز\n2. لبن", "المشاكل الأربع التي تم حلها:\n1. استيراد\n2. نموذج"]:
            self.assertEqual(a._classify_chat_intent(MESSAGES[0],[dict(role="user",content=unrelated)])["suggested_action"],"ask_task")

    def test_local_only_even_when_model_requests_push(self):
        req = a.AgentRunRequest(goal=MESSAGES[0],mode="single", model="test",require_approval=False,
                                enabled_tools=["read_file","git_push","github_api","run_command"])
        run = dict(status="queued",steps=[],checkpoint={},token_budget=req.token_budget)
        with patch.object(a.STATE,"agent_runs",{"r":run}),patch.object(a.STATE,"save_agent_runs"), \
             patch.object(a,"TEST_MODE",False),patch.object(a,"_coding_profile",return_value="off"), \
             patch.object(a,"_agent_inference",side_effect=['{"tool":"git_push","args":{}}',"done"]) as model, \
             patch.object(a,"_workflow_tool") as execute,patch.object(a,"_request_approval") as approve:
            a._run_agent_workflow("r",req)
            self.assertEqual(model.call_args_list[0].kwargs["tools"],["read_file"])
            execute.assert_not_called()
            approve.assert_not_called()

SECOND = [
    "تمام ابدا ف المهمه الخامسه على النسخه الي لسه مخلصها وحافظ على كل التطويرات الي اتعملت ومتعملش Build او رفع غير لما اقولك",
    "هل في مهام تاني", "في حاجه تاني كده", "ابني وانشي الاول", "ارفع علي الحاويه العامه الموجوده بس",
]


def second_quarter(history, ids=None):
    for message in SECOND:
        history.append(dict(role="user",content=message))
        yield a.route_chat_message(a.ChatRouteRequest(message=message, recent_messages=history[-32:],
            task_run_ids=ids or [], model="huihui_ai/qwen2.5-coder-abliterate:14b", use_llm=True))


class SecondQuarter(unittest.TestCase):
    def test_sequence(self):
        history = [dict(role="user",content=t) for t in [PLAN,*MESSAGES]]
        first = list(replay())[0]
        goal = first["refined_goal"]
        runs = {"agent_0000000001":dict(goal=goal,status="completed",workspace_id="mine"),
                "agent_0000000002":dict(goal=goal,status="failed",workspace_id="other"),
                "agent_0000000003":dict(goal=goal,status="failed",workspace_id="mine")}
        with patch.object(a,"TEST_MODE",False),patch.object(a,"ollama_request_json") as model, \
             patch.object(a.STATE,"agent_runs",runs),patch.object(a,"_workspace_identity",return_value="mine"), \
             patch.object(a,"_github_api_request") as github,patch.object(a,"_submit_agent_workflow") as submit:
            results = list(second_quarter(history,list(runs)[:2]))
            self.assertEqual([r["suggested_action"] for r in results],
                ["agent_run","task_status","task_status","review_build","review_push"])
            for item in results[1:3]:
                self.assertIn("1. توحيد محرك الوكيل — مكتملة",item["reason_ar"])
                self.assertIn("5. الشات — غير مؤكدة",item["reason_ar"])
            for item in results[1:]:
                self.assertFalse(item["should_delegate"])
                self.assertFalse(item["recommended_tools"])
            for item in results[3:]:
                self.assertIn(a.agent_core.REPO,item["reason_ar"])
                self.assertIn("build/task5-integrated-5b14df3",item["reason_ar"])
            model.assert_not_called()
            github.assert_not_called()
            submit.assert_not_called()

    def test_missing_or_ambiguous_context(self):
        for history in ([],[dict(role="assistant",content=PLAN)],
                        [dict(role="user",content=PLAN+"\nhttps://github.com/o/other")]):
            results = list(second_quarter(history))
            self.assertEqual(results[-1]["suggested_action"],"ask_repository")
            self.assertFalse(results[-1]["recommended_tools"])
        self.assertEqual(a._classify_chat_intent("في حاجه تاني كده",[])["suggested_action"],"chat")

    def test_paused_and_retried_no_unearned_completion(self):
        goal = list(replay())[0]["refined_goal"]
        ids = ["agent_1234567890","agent_1234567891"]
        runs = {ids[0]:dict(goal=goal,status="completed",workspace_id="test"),
                ids[1]:dict(goal=goal,status="paused",workspace_id="test")}
        with patch.object(a.STATE,"agent_runs",runs),patch.object(a,"_workspace_identity",return_value="test"):
            result = list(second_quarter([dict(role="user",content=PLAN)],ids))[1]
            self.assertIn("1. توحيد محرك الوكيل — متوقفة مؤقتًا",result["reason_ar"])
            self.assertNotIn("مكتملة",result["reason_ar"])

    def test_no_main_private_or_changed_branch(self):
        for plan in (PLAN.replace("build/task5-integrated-5b14df3","main"),
                     PLAN.replace("ColabDeck-Build-Lab","ColabDeck"),
                     PLAN+"\nفرع البناء: other"):
            for decision in list(second_quarter([dict(role="user",content=plan)]))[3:]:
                self.assertEqual(decision["suggested_action"],"ask_repository")
                self.assertEqual(decision["recommended_tools"],[])

THIRD = [
    "انت باني بلغه ايه",
    """**اختبار تكامل شامل للمهمات الخمس مع بعض**.

- اكتشاف التعارضات بين التطويرات.
- اختبار المهام الطويلة واستعادة التنفيذ.
- مراجعة الأداء واستهلاك الذاكرة.
- التأكد من سلامة الوظائف القديمة.""",
    "البناء واقف بتاع التطبيق",
    "لا حلها هناك الاول وشغل البناء",
    "انا حليت ال 4 مشاكل دول تقريبا \nبس ف التجربه الفعليه هبعتلك الشات دلوقتي وانت قلي اي الاخبار",
]


def replay_fifteen():
    history = [dict(role="user",content=PLAN)]
    for message in MESSAGES + SECOND + THIRD:
        history.append(dict(role="user",content=message))
        yield a.route_chat_message(a.ChatRouteRequest(message=message,recent_messages=history.copy(),
            model="huihui_ai/qwen2.5-coder-abliterate:14b",use_llm=True))


class ThirdQuarter(unittest.TestCase):
    def test_full_history(self):
        with patch.object(a,"TEST_MODE",False),patch.object(a,"ollama_request_json",side_effect=OSError()), \
             patch.object(a,"_github_api_request") as api,patch.object(a,"_submit_agent_workflow") as submit:
            results = list(replay_fifteen())
            self.assertEqual([r["suggested_action"] for r in results],
                ["agent_run","resume_run","agent_run","agent_run","chat","agent_run","task_status",
                 "task_status","review_build","review_push","chat","agent_run","agent_run","agent_run","chat"])
            for item,kind in zip(results[11:14],["audit","status","repair"]):
                self.assertEqual(item["recommended_tools"],["github_inspect"])
                self.assertEqual(item["refined_goal"],f"github_ci_{kind} {a.agent_core.REPO} build/task5-integrated-5b14df3")
            api.assert_not_called()
            submit.assert_not_called()

    def test_unconfirmed_target(self):
        for message in THIRD[1:4]:
            for history in ([],[dict(role="assistant",content=PLAN)],
                            [dict(role="user",content=PLAN.replace("Build-Lab","private"))]):
                r = a._classify_chat_intent(message,history)
                self.assertEqual(r["suggested_action"],"ask_repository")
                self.assertFalse(r["recommended_tools"])

    def test_inspection(self):
        sha = "1"*40
        branch = "build/task5-integrated-5b14df3"
        for approve,stale in [(True,False),(True,True),(False,False)]:
            run = dict(status="queued",steps=[])
            req = a.AgentRunRequest(goal=f"github_ci_repair {a.agent_core.REPO} {branch}",
                model="test",mode="orchestrator",enabled_tools=["github_inspect"])
            fixtures = [(200,{"object":{"sha":sha}}),(200,{"workflow_runs":[dict(id=11,head_branch=branch,
                head_sha="2"*40 if stale else sha, status="completed",conclusion="failure")]}),
                (200,{"jobs":[dict(name="Backend",conclusion="failure",steps=[dict(name="Tests",conclusion="failure")])]})]
            with patch.object(a.STATE,"agent_runs",{"r":run}),patch.object(a.STATE,"save_agent_runs"), \
                 patch.object(a,"_request_approval",return_value=(approve,"")), \
                 patch.object(a,"_github_api_request",side_effect=fixtures) as api, \
                 patch.object(a,"_workflow_tool") as execute:
                a._run_agent_workflow("r",req)
                self.assertEqual(api.call_count,0 if not approve else 2 if stale else 3)
                execute.assert_not_called()
                for call in api.call_args_list:
                    self.assertEqual(call.args[0],"GET")
                    self.assertIsNone(call.args[2])
                if approve:
                    self.assertEqual(run["status"],"completed")
                    self.assertEqual("Tests" in run["final_answer"],not stale)
                    self.assertIn(sha,run["final_answer"])

class RemoteSnapshots(unittest.TestCase):
    def test_cursor_stale_and_reconnect(self):
        steps = [dict(id=f"{i:08x}",message="event") for i in range(100)]
        run = dict(run_id="agent_0000000001",mode="team",status="running",workspace_id="mine",steps=steps,
                   checkpoint=dict(history=["private context"]),pending_action=None)
        with patch.object(a.STATE,"agent_runs",{run["run_id"]:run}):
            def poll(cursor):
                return a.get_agent_run(run["run_id"],after_step=cursor)
            self.assertEqual(poll(None)["steps"],steps)
            delta = poll(steps[95]["id"])
            self.assertEqual(delta["steps"],steps[96:])
            self.assertEqual(delta["progress"]["operation_count"],100)
            self.assertNotIn("checkpoint",delta)
            self.assertEqual(delta["after_step"],steps[95]["id"])
            run.update(status="awaiting_approval",pending_action=dict(action_id="new"))
            self.assertEqual(poll(steps[-1]["id"])["pending_action"]["action_id"],"new")
            self.assertEqual(poll("deadbeef")["steps"],steps)
            self.assertEqual(len(run["steps"]),100)

    def test_stale_worker_not_counted(self):
        worker = dict(name="remote",gpu_name="gpu",rpc_addr="local",vram_total_gb=16,vram_free_gb=10)
        with patch.object(a,"_workers",{"a":dict(worker,seen=99),"b":dict(worker,seen=0)}), \
             patch.object(a.time,"monotonic",return_value=100),patch.object(a,"_selected",["a","b"]), \
             patch.object(a,"probe_gpu",return_value=dict(vram_total_gb=16,vram_free_gb=8)):
            status = a.cluster_status()
            self.assertEqual(status["status"],"degraded")
            self.assertEqual(status["remote_free_gb"],10)
            self.assertEqual(status["workers"][1]["heartbeat_age_seconds"],100)

class PolicyRegression(unittest.TestCase):
    def test_inherited_restrictions_survive_short_history(self):
        for options in [dict(local_only=True),dict(recent_messages=[dict(role="user",content=MESSAGES[0])])]:
            decision = a.route_chat_message(a.ChatRouteRequest(message="عدل الكود على GitHub", **options))
            self.assertEqual(decision["suggested_action"], "agent_run")
            self.assertFalse({"git_push","github_api","run_command"} & set(decision["recommended_tools"]))
            self.assertTrue(a._local_only(decision["refined_goal"]))

    def test_mixed_inspection_cannot_invoke_write(self):
        req = a.AgentRunRequest(goal=f"github_ci_audit {a.agent_core.REPO} build/check",model="test",
                                enabled_tools=["github_inspect","write_file"])
        run = dict(status="queued",steps=[])
        with patch.object(a.STATE,"agent_runs",{"r":run}),patch.object(a.STATE,"save_agent_runs"), \
             patch.object(a,"_workflow_tool") as execute,patch.object(a,"_request_approval") as consent:
            a._run_agent_workflow("r",req)
            execute.assert_not_called()
            consent.assert_not_called()
            self.assertEqual(run["status"],"failed")
